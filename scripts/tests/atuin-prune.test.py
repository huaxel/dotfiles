#!/usr/bin/env python3
"""Fixture tests for scripts/atuin-prune.py.

All databases live in a temporary directory. The fixtures use the Atuin 18.28
columns the script reads and prove the destructive paths against store and
threads state, including the protections for series MAX(idx) records, daemon
watermark updates, and backups.
"""

import os
import sqlite3
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "atuin-prune.py"
CUTOFF = "2026-01-01"
OLD_MS = 1700000000000
NEW_MS = 1800000000000


def fail(message: str):
    raise SystemExit(f"FAIL: {message}")


def make_store(path: Path):
    con = sqlite3.connect(path)
    con.executescript(
        """
        CREATE TABLE store (
            id TEXT PRIMARY KEY,
            host TEXT NOT NULL,
            tag TEXT NOT NULL,
            idx INTEGER NOT NULL,
            timestamp INTEGER DEFAULT 0,
            data BLOB,
            cek BLOB,
            user_id TEXT,
            created_at INTEGER DEFAULT 0
        );
        """
    )
    return con


def make_threads(path: Path):
    con = sqlite3.connect(path)
    con.executescript(
        """
        CREATE TABLE sessions (id BLOB PRIMARY KEY, started_at INTEGER NOT NULL);
        CREATE TABLE messages (
            id BLOB PRIMARY KEY,
            session BLOB NOT NULL,
            timestamp INTEGER NOT NULL
        );
        CREATE TABLE reproject_watermark (
            host TEXT NOT NULL,
            tag TEXT NOT NULL,
            idx INTEGER NOT NULL,
            record_id TEXT NOT NULL
        );
        """
    )
    return con


def insert_store(con, rid, host, idx, tag="ai-session", size=100):
    con.execute(
        "INSERT INTO store (id, host, tag, idx, data) VALUES (?, ?, ?, ?, ?)",
        (rid, host, tag, idx, b"x" * size),
    )


def insert_message(con, mid, session, timestamp):
    con.execute(
        "INSERT INTO messages (id, session, timestamp) VALUES (?, ?, ?)",
        (uuid.UUID(mid).bytes, session, timestamp),
    )


def run(*args, expect=0):
    proc = subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        text=True,
        capture_output=True,
    )
    output = proc.stdout + proc.stderr
    if proc.returncode != expect:
        fail(
            f"command returned {proc.returncode}, expected {expect}: "
            f"{' '.join(args)}\n{output}"
        )
    return output


def store_ids(path: Path, tag="ai-session"):
    con = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        return {
            r[0]
            for r in con.execute("SELECT id FROM store WHERE tag = ?", (tag,))
        }
    finally:
        con.close()


def age_fixture(tmp: Path):
    records, threads = tmp / "records.db", tmp / "threads.db"
    host1, host2 = str(uuid.uuid4()), str(uuid.uuid4())
    old_session, new_session, kept_session = (uuid.uuid4().bytes for _ in range(3))
    old1, old2, new, kept = (str(uuid.uuid4()) for _ in range(4))
    history = str(uuid.uuid4())

    store = make_store(records)
    insert_store(store, old1, host1, 0)
    insert_store(store, old2, host1, 1)
    insert_store(store, new, host1, 2)
    insert_store(store, kept, host2, 0)
    insert_store(store, history, host1, 0, tag="history")
    store.commit()
    store.close()

    sidecar = make_threads(threads)
    sidecar.execute("INSERT INTO sessions VALUES (?, ?)", (old_session, OLD_MS))
    sidecar.execute("INSERT INTO sessions VALUES (?, ?)", (new_session, NEW_MS))
    sidecar.execute("INSERT INTO sessions VALUES (?, ?)", (kept_session, OLD_MS))
    insert_message(sidecar, old1, old_session, OLD_MS)
    insert_message(sidecar, old2, old_session, OLD_MS + 10)
    insert_message(sidecar, new, new_session, NEW_MS)
    insert_message(sidecar, kept, kept_session, OLD_MS + 20)
    sidecar.execute(
        "INSERT INTO reproject_watermark VALUES (?, ?, ?, ?)",
        ("sentinel", "ai-session", 0, "sentinel"),
    )
    sidecar.commit()
    sidecar.close()
    return records, threads, host1, host2, new, kept, history, old1, old2


def test_age_and_watermarks():
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        records, threads, host1, host2, new, kept, history, old1, old2 = age_fixture(tmp)

        out = run(
            "--mode", "age", "--cutoff", CUTOFF,
            "--records-db", str(records), "--threads-db", str(threads),
        )
        if "keeping 1 session(s)" not in out or "pruning 1 sessions" not in out:
            fail(f"age dry run did not protect the MAX(idx) session:\n{out}")
        if "would prune 2" not in out:
            fail(f"age dry run expected 2 messages to prune:\n{out}")
        if old1 not in store_ids(records) or old2 not in store_ids(records):
            fail("dry run deleted records")

        out = run(
            "--mode", "age", "--cutoff", CUTOFF,
            "--records-db", str(records), "--threads-db", str(threads),
            "--apply", "--no-vacuum", "--stamp", "age-test",
        )
        backup = Path(str(records) + ".pre-prune-age-test")
        if not backup.exists():
            fail("age apply did not create a backup")
        remaining = store_ids(records)
        if old1 in remaining or old2 in remaining:
            fail("age apply left pruned records behind")
        if not {new, kept} <= remaining:
            fail("age apply removed a recent or MAX(idx) ai-session record")
        if store_ids(records, "history") != {history}:
            fail("age apply touched history records")

        tail_ids = tmp / "tail-ids.txt"
        tail_ids.write_text(new + "\n")
        out = run(
            "--mode", "age", "--cutoff", CUTOFF,
            "--records-db", str(records), "--threads-db", str(threads),
            "--ids-file", str(tail_ids), "--apply", "--no-backup", "--no-vacuum",
            expect=1,
        )
        if "contains max-idx records" not in out:
            fail(f"MAX(idx) refusal did not explain itself:\n{out}")
        if new not in store_ids(records):
            fail("MAX(idx) refusal still deleted the tail record")

        pidfile = tmp / "atuin-daemon.pid"
        pidfile.write_text(str(os.getpid()))
        out = run(
            "--mode", "watermarks",
            "--records-db", str(records), "--threads-db", str(threads),
            "--apply", expect=1,
        )
        if "daemon is running" not in out:
            fail(f"daemon guard did not refuse:\n{out}")
        con = sqlite3.connect(threads)
        if con.execute("SELECT COUNT(*) FROM reproject_watermark").fetchone()[0] != 1:
            fail("daemon guard changed watermarks")
        con.close()
        pidfile.unlink()

        out = run(
            "--mode", "watermarks",
            "--records-db", str(records), "--threads-db", str(threads),
        )
        if "dry run" not in out:
            fail(f"watermark dry run missing notice:\n{out}")

        run(
            "--mode", "watermarks",
            "--records-db", str(records), "--threads-db", str(threads),
            "--apply",
        )
        con = sqlite3.connect(threads)
        rows = set(con.execute("SELECT host, tag, idx, record_id FROM reproject_watermark"))
        con.close()
        expected = {
            (host1, "ai-session", 2, new),
            (host2, "ai-session", 0, kept),
        }
        if rows != expected:
            fail(f"watermarks were {rows}, expected {expected}")

        out = run(
            "--mode", "unprojected", "--target", "server",
            "--server-db", str(records), "--threads-db", str(threads),
            expect=1,
        )
        if "--ids-file" not in out:
            fail(f"server unprojected without ids did not refuse:\n{out}")


def test_unprojected():
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        records, threads = tmp / "records.db", tmp / "threads.db"
        host = str(uuid.uuid4())
        session = uuid.uuid4().bytes
        first, orphan, tail, history = (str(uuid.uuid4()) for _ in range(4))

        store = make_store(records)
        insert_store(store, first, host, 0)
        insert_store(store, orphan, host, 1)
        insert_store(store, tail, host, 2)
        insert_store(store, history, host, 0, tag="history")
        store.commit()
        store.close()

        sidecar = make_threads(threads)
        sidecar.execute("INSERT INTO sessions VALUES (?, ?)", (session, NEW_MS))
        insert_message(sidecar, first, session, NEW_MS)
        insert_message(sidecar, tail, session, NEW_MS + 1)
        sidecar.commit()
        sidecar.close()

        out = run(
            "--mode", "unprojected",
            "--records-db", str(records), "--threads-db", str(threads),
        )
        if "unprojected records: 1" not in out or "would prune 1" not in out:
            fail(f"unprojected dry run wrong:\n{out}")

        run(
            "--mode", "unprojected",
            "--records-db", str(records), "--threads-db", str(threads),
            "--apply", "--no-vacuum", "--stamp", "unprojected-test",
        )
        if not Path(str(records) + ".pre-prune-unprojected-test").exists():
            fail("unprojected apply did not create a backup")
        remaining = store_ids(records)
        if orphan in remaining:
            fail("unprojected apply kept the orphan")
        if not {first, tail} <= remaining:
            fail("unprojected apply removed a projected record")
        if store_ids(records, "history") != {history}:
            fail("unprojected apply touched history records")

        ids = tmp / "ids.txt"
        ids.write_text(orphan + "\n")
        # Deleting an already-absent id is a harmless server-side no-op.
        out = run(
            "--mode", "unprojected", "--target", "server",
            "--server-db", str(records), "--ids-file", str(ids),
            "--apply", "--no-backup", "--no-vacuum",
        )
        if "nothing matched" not in out:
            fail(f"server apply without matching ids did not report no-op:\n{out}")


if __name__ == "__main__":
    test_age_and_watermarks()
    test_unprojected()
    print("atuin-prune fixture tests passed")
