#!/usr/bin/env python3
"""Prune old or unprojected Atuin Threads (ai-session) records from the record store.

Atuin 18.28 has no retention. Threads records accumulate forever in the client
record store and on the sync server. The patch in pkgs/atuin-sparse-sync.patch is
what makes sparse host/tag idx series safe to sync afterwards; do not run this
against builds without it.

Modes:
  age          records of sessions whose last activity is before --cutoff
               (computed from the decoded threads.db sidecar; whole sessions only)
  unprojected  ai-session records not present in threads.db.messages (held under
               another key or skipped by the projection; they also break sync's
               key check and flood the daemon log)
  watermarks   advance threads.db reproject_watermark to each series' current tail
               after a prune + threads rebuild. A hole left by pruning makes the
               daemon keep the watermark below it and replay the whole series on
               every startup; run this once with the daemon stopped, after threads
               matches the store.

Targets:
  client  edits ~/.local/share/atuin/records.db (owner juan)
  server  edits /var/lib/atuin/atuin.db (run as root; pass ids with --ids-file
          or --write-ids staged from the client)

Default is a dry run. --apply deletes (after a SQLite backup unless --no-backup)
and VACUUMs. The newest record of every host/tag series is always kept because
sync diffs on MAX(idx); callers must stop the daemon/server for the window.
"""

import argparse
import datetime as dt
import os
import sqlite3
import sys
import uuid

TAG = "ai-session"
DEFAULT_THREADS = os.path.expanduser("~/.local/share/atuin/threads.db")
DEFAULT_RECORDS = os.path.expanduser("~/.local/share/atuin/records.db")
DEFAULT_SERVER = "/var/lib/atuin/atuin.db"


def cutoff_ms(date_str: str) -> int:
    day = dt.datetime.strptime(date_str, "%Y-%m-%d").replace(tzinfo=dt.timezone.utc)
    return int(day.timestamp() * 1000)


def id_to_text(value) -> str:
    if isinstance(value, str):
        return value
    return str(uuid.UUID(bytes=bytes(value)))


def projected_ids(threads_db: str) -> set:
    con = sqlite3.connect(threads_db, timeout=30)
    try:
        return {id_to_text(r[0]) for r in con.execute("SELECT id FROM messages")}
    finally:
        con.close()


def age_ids(threads_db: str, cutoff: int, skip_sessions=None):
    con = sqlite3.connect(threads_db, timeout=30)
    try:
        rows = con.execute(
            """
            SELECT s.id
            FROM sessions s
            LEFT JOIN messages m ON m.session = s.id
            GROUP BY s.id
            HAVING COALESCE(MAX(m.timestamp), s.started_at) < ?
            """,
            (cutoff,),
        ).fetchall()
        skip = set(skip_sessions or ())
        sessions = [sid for (sid,) in rows if sid not in skip]
        ids = []
        for sid in sessions:
            for r in con.execute("SELECT id FROM messages WHERE session = ?", (sid,)):
                ids.append(id_to_text(r[0]))
        return sessions, ids
    finally:
        con.close()


def max_idx_record_ids(db_path: str, tag=TAG) -> set:
    con = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=30)
    try:
        col = idcol(con)
        rows = con.execute(
            f"""SELECT s.{col}
                FROM store s
                JOIN (SELECT host, tag, MAX(idx) AS m FROM store WHERE tag = ?
                      GROUP BY host, tag) x
                  ON s.host = x.host AND s.tag = x.tag AND s.idx = x.m
                WHERE s.tag = ?""",
            (tag, tag),
        )
        return {id_to_text(r[0]) for r in rows}
    finally:
        con.close()


def sessions_for_records(threads_db: str, record_ids) -> set:
    if not record_ids:
        return set()
    con = sqlite3.connect(threads_db, timeout=30)
    try:
        sessions = set()
        for rid in record_ids:
            for (sid,) in con.execute(
                "SELECT DISTINCT session FROM messages WHERE id = ?",
                (uuid.UUID(rid).bytes,),
            ):
                sessions.add(sid)
        return sessions
    finally:
        con.close()


def idcol(con) -> str:
    cols = {r[1] for r in con.execute("PRAGMA table_info(store)")}
    return "client_id" if "client_id" in cols else "id"


def all_ids(db_path: str, tag=TAG):
    con = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=30)
    try:
        col = idcol(con)
        return [id_to_text(r[0]) for r in con.execute(f"SELECT {col} FROM store WHERE tag = ?", (tag,))]
    finally:
        con.close()


def unprojected_ids(db_path: str, threads_db: str):
    projected = projected_ids(threads_db)
    return [i for i in all_ids(db_path) if i not in projected]


def scan_store(con, ids_set, tag=TAG):
    id_column = idcol(con)
    matched, total, bytes_, max_idx = [], 0, 0, {}
    for rowid, rid, host, t, idx, size in con.execute(
        f"SELECT rowid, {id_column}, host, tag, idx, LENGTH(data) FROM store WHERE tag = ?",
        (tag,),
    ):
        total += 1
        rid_text = id_to_text(rid)
        key = (id_to_text(host), t)
        if key not in max_idx or idx > max_idx[key][0]:
            max_idx[key] = (idx, rid_text)
        if rid_text in ids_set:
            matched.append(rowid)
            bytes_ += size or 0
    return matched, total, bytes_, max_idx


def backup_db(src: str, dst: str):
    s = sqlite3.connect(src, timeout=30)
    d = sqlite3.connect(dst, timeout=30)
    try:
        s.backup(d)
    finally:
        d.close()
        s.close()


def daemon_pid_alive(records_db: str) -> bool:
    pidfile = os.path.join(os.path.dirname(records_db), "atuin-daemon.pid")
    try:
        with open(pidfile) as fh:
            pid = int(fh.read().strip())
        os.kill(pid, 0)
        return True
    except (OSError, ValueError):
        return False


def reset_watermarks(records_db: str, threads_db: str, apply: bool, tag=TAG):
    r = sqlite3.connect(f"file:{records_db}?mode=ro", uri=True, timeout=30)
    t = sqlite3.connect(threads_db, timeout=30)
    try:
        rows = []
        for host, tname, idx, rid in r.execute(
            """SELECT s.host, s.tag, s.idx, s.id
               FROM store s
               JOIN (SELECT host, tag, MAX(idx) AS m FROM store WHERE tag = ?
                     GROUP BY host, tag) x
                 ON s.host = x.host AND s.tag = x.tag AND s.idx = x.m
               WHERE s.tag = ?""",
            (tag, tag),
        ):
            rid_text = id_to_text(rid)
            host_text = id_to_text(host)
            try:
                mid = uuid.UUID(rid_text).bytes
            except ValueError:
                raise SystemExit(f"refusing: tail record id is not a UUID: {rid_text}")
            n = t.execute("SELECT COUNT(*) FROM messages WHERE id = ?", (mid,)).fetchone()[0]
            if n != 1:
                raise SystemExit(
                    f"refusing: tail record {rid_text} ({host_text}/{tname} idx {idx}) "
                    f"is in messages {n} times; rebuild threads first"
                )
            rows.append((host_text, tname, idx, rid_text))
        if not rows:
            raise SystemExit("no ai-session series found")
        for host, tname, idx, rid in rows:
            print(f"series tail {host}/{tname} idx {idx} record {rid}: projected")
        if not apply:
            print("dry run: watermarks unchanged (pass --apply with the daemon stopped)")
            return
        if daemon_pid_alive(records_db):
            raise SystemExit("refusing: atuin daemon is running; stop it before resetting watermarks")
        with t:
            t.execute("DELETE FROM reproject_watermark")
            t.executemany(
                "INSERT INTO reproject_watermark (host, tag, idx, record_id) VALUES (?, ?, ?, ?)",
                rows,
            )
        print(f"watermarks reset: {len(rows)} series")
    finally:
        t.close()
        r.close()


def apply_delete(db_path: str, ids, stamp: str, tag=TAG, backup=True, vacuum=True):
    ids_set = set() if ids is None else set(ids)
    if backup:
        bak = f"{db_path}.pre-prune-{stamp}"
        if os.path.exists(bak):
            raise SystemExit(f"backup already exists: {bak}")
        backup_db(db_path, bak)
        print(f"backup: {bak}")
    con = sqlite3.connect(db_path, timeout=60)
    try:
        con.execute("PRAGMA journal_mode=WAL")
        matched, total, bytes_, max_idx = scan_store(con, ids_set, tag)
        bad = [k for k, v in max_idx.items() if v[1] in ids_set]
        if bad:
            raise SystemExit(f"refusing: prune set contains max-idx records: {bad[:3]}")
        if not matched:
            print(f"nothing matched in {db_path}")
            return
        con.execute("BEGIN IMMEDIATE")
        deleted = 0
        for i in range(0, len(matched), 4000):
            part = matched[i : i + 4000]
            q = "DELETE FROM store WHERE rowid IN (%s)" % ",".join("?" * len(part))
            deleted += con.execute(q, part).rowcount
        con.commit()
        con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        after = con.execute("SELECT COUNT(*) FROM store WHERE tag = ?", (tag,)).fetchone()[0]
        print(f"deleted {deleted} rows ({bytes_ / 1048576:.1f} MiB payload); store[{tag}] {total} -> {after}")

        # MAX(idx) must not move, or a stale client re-uploads the pruned prefix.
        max_after = {}
        col = idcol(con)
        for host, t, idx, rid in con.execute(
            f"SELECT host, tag, MAX(idx), {col} FROM store WHERE tag = ? GROUP BY host, tag", (tag,)
        ):
            max_after[(id_to_text(host), t)] = (idx, id_to_text(rid))
        for key, (idx, rid) in max_idx.items():
            if key not in max_after or max_after[key][0] != idx:
                raise SystemExit(f"refusing: MAX(idx) changed for {key}; restore {db_path}.pre-prune-*")
        if vacuum:
            print("vacuuming; this rewrites the database and can take minutes...", flush=True)
            con.execute("VACUUM")
            con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        check = con.execute("PRAGMA integrity_check").fetchone()[0]
        if check != "ok":
            raise SystemExit(f"integrity_check failed: {check}")
    finally:
        con.close()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--mode", choices=["age", "unprojected", "watermarks"], required=True)
    ap.add_argument("--target", choices=["client", "server"], default="client")
    ap.add_argument("--cutoff", help="UTC date YYYY-MM-DD (mode age)")
    ap.add_argument("--threads-db", default=DEFAULT_THREADS)
    ap.add_argument("--records-db", default=DEFAULT_RECORDS)
    ap.add_argument("--server-db", default=DEFAULT_SERVER)
    ap.add_argument("--ids-file", help="read ids from this file instead of computing (server target)")
    ap.add_argument("--write-ids", help="write computed ids to this file and exit")
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--no-backup", action="store_true")
    ap.add_argument("--no-vacuum", action="store_true")
    ap.add_argument("--stamp", default=dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ"))
    args = ap.parse_args(argv)

    db = args.records_db if args.target == "client" else args.server_db
    if args.mode == "watermarks":
        if args.target != "client":
            raise SystemExit("watermarks mode is client-only (threads.db lives on clients)")
        reset_watermarks(args.records_db, args.threads_db, args.apply)
        return 0

    if args.mode == "age":
        if not args.cutoff:
            raise SystemExit("--cutoff is required for --mode age")
        cut = cutoff_ms(args.cutoff)
    else:
        cut = 0

    if args.ids_file:
        with open(args.ids_file) as fh:
            ids = [line.strip() for line in fh if line.strip()]
        print(f"ids from {args.ids_file}: {len(ids)}")
    elif args.mode == "age":
        sessions, ids = age_ids(args.threads_db, cut)
        max_ids = max_idx_record_ids(db) & set(ids)
        keep = sessions_for_records(args.threads_db, max_ids) & set(sessions)
        if keep:
            sessions, ids = age_ids(args.threads_db, cut, skip_sessions=keep)
            print(
                f"keeping {len(keep)} session(s) that own a series MAX(idx) record; "
                f"pruning {len(sessions)} sessions"
            )
        print(f"cutoff {args.cutoff} UTC: {len(sessions)} sessions, {len(ids)} messages")
    else:
        if args.target == "server":
            raise SystemExit("--target server needs --ids-file for --mode unprojected")
        ids = unprojected_ids(args.records_db, args.threads_db)
        print(f"unprojected records: {len(ids)}")

    if args.write_ids:
        with open(args.write_ids, "w") as fh:
            fh.write("\n".join(ids) + "\n")
        print(f"wrote {len(ids)} ids to {args.write_ids}")
        return 0

    if args.target == "server" and not os.access(db, os.W_OK):
        raise SystemExit(f"cannot write {db}; run the server target as root")

    print(f"target {db} ({args.mode})")
    if not args.apply:
        con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=30)
        try:
            matched, total, bytes_, max_idx = scan_store(con, set(ids))
            bad = [k for k, v in max_idx.items() if v[1] in set(ids)]
            print(f"store[{TAG}] {total} records -> would prune {len(matched)} ({bytes_ / 1048576:.1f} MiB)")
            if bad:
                raise SystemExit(f"refusing: prune set contains max-idx records: {bad[:3]}")
        finally:
            con.close()
        print("dry run: nothing deleted (pass --apply)")
        return 0

    apply_delete(db, ids, args.stamp, backup=not args.no_backup, vacuum=not args.no_vacuum)
    return 0


if __name__ == "__main__":
    sys.exit(main())
