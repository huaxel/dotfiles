#!/usr/bin/env python3
"""Exercise Pi session sync conflict handling and legacy symlink exposure."""
import importlib.util
import json
import os
from pathlib import Path
import shlex
import shutil
import stat
import socket
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import pi_sessions_lib  # noqa: E402 - resolved through the path above
SYNC = ROOT / "scripts/pi-sessions-sync.py"
LINK = ROOT / "scripts/pi-sessions-link-legacy.py"
STATUS = ROOT / "scripts/pi-sessions-status.py"
LINEAGE = ROOT / "scripts/pi-sessions-lineage.py"
SYNC_ALL = ROOT / "scripts/pi-sessions-sync-all.py"

# Transfers shell out to rsync, and the link steps create symlinks; Windows
# grants neither by default. Probe once and skip only the cases that need them.
HAVE_RSYNC = shutil.which("rsync") is not None


def symlinks_supported() -> bool:
    with tempfile.TemporaryDirectory() as folder:
        target = Path(folder, "target.jsonl")
        target.write_text("{}\n")
        try:
            os.symlink(target, Path(folder, "link.jsonl"))
        except (OSError, NotImplementedError):
            return False
    return True


HAVE_SYMLINKS = symlinks_supported()
needs_rsync = unittest.skipUnless(HAVE_RSYNC, "rsync is required for session transfers")
needs_symlinks = unittest.skipUnless(HAVE_SYMLINKS, "creating symlinks is not permitted on this host")


# Sync decides "same file" from (size, mtime) before hashing, which is only
# sound when two writes do not share a timestamp tick. Filesystems with a
# coarse tick (4 ms under WSL, 1-2 s on FAT) stamp back-to-back fixture writes
# alike, so a diverged equal-size pair would be mistaken for one propagated
# file. Stamp every fixture write with its own increasing mtime instead of
# trusting the filesystem to tell the writes apart.
_write_stamp = time.time()


def write(path: Path, data: bytes) -> None:
    global _write_stamp
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    _write_stamp += 1.0
    os.utime(path, (_write_stamp, _write_stamp))


@needs_rsync
class PiSessionSyncTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.local = self.base / "local"
        self.hub = self.base / "hub"
        self.local.mkdir()
        self.hub.mkdir()
        self.env = {k: v for k, v in os.environ.items() if k != "PI_SESSION_FILE"}

    def sync(self, *extra, env=None):
        return subprocess.run(
            [sys.executable, str(SYNC), "--local", str(self.local), "--hub", str(self.hub),
             "--host-label", "testhost", *extra],
            text=True, capture_output=True, check=False, env=env or self.env,
        )

    @needs_symlinks
    def test_union_transfer_excludes_sidecars_and_symlinks(self):
        write(self.local / "a.jsonl", b"local a\n")
        write(self.local / "nested/b.jsonl", b"local b\n")
        write(self.local / "a.jsonl.shepherdr-abc.json", b"{}\n")
        write(self.hub / "c.jsonl", b"hub c\n")
        write(self.hub / ".last-cleanup", b"stamp\n")
        os.symlink("a.jsonl", self.local / "link.jsonl")

        result = self.sync("--jobs", "2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.hub / "a.jsonl").read_bytes(), b"local a\n")
        self.assertEqual((self.hub / "nested/b.jsonl").read_bytes(), b"local b\n")
        self.assertEqual((self.local / "c.jsonl").read_bytes(), b"hub c\n")
        self.assertFalse((self.hub / "a.jsonl.shepherdr-abc.json").exists())
        self.assertFalse((self.local / ".last-cleanup").exists())
        self.assertFalse((self.hub / "link.jsonl").exists())

        again = self.sync()
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("pull=0 push=0 conflicts=0", again.stdout)

    def test_append_only_extension_wins_in_either_direction(self):
        write(self.hub / "s.jsonl", b"base\n")
        write(self.local / "s.jsonl", b"base\nextra\n")
        result = self.sync()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.hub / "s.jsonl").read_bytes(), b"base\nextra\n")
        self.assertIn("push=1", result.stdout)

        write(self.hub / "s.jsonl", b"base\nextra\nmore\n")
        result = self.sync()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.local / "s.jsonl").read_bytes(), b"base\nextra\nmore\n")
        self.assertIn("pull=1", result.stdout)

    def test_divergent_session_preserves_local_copy_on_both_sides(self):
        write(self.local / "s.jsonl", b"line-a\n")
        write(self.hub / "s.jsonl", b"line-b\n")
        result = self.sync()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.local / "s.jsonl").read_bytes(), b"line-b\n")
        self.assertEqual((self.local / "s.jsonl.conflict-testhost").read_bytes(), b"line-a\n")
        self.assertEqual((self.hub / "s.jsonl").read_bytes(), b"line-b\n")
        self.assertEqual((self.hub / "s.jsonl.conflict-testhost").read_bytes(), b"line-a\n")

        # Re-running with the same conflict is stable and preserves both files.
        again = self.sync()
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertEqual((self.hub / "s.jsonl.conflict-testhost").read_bytes(), b"line-a\n")
        self.assertEqual((self.local / "s.jsonl").read_bytes(), b"line-b\n")

    def test_append_divergence_is_a_conflict_not_an_overwrite(self):
        write(self.local / "s.jsonl", b"base\nlocal\n")
        write(self.hub / "s.jsonl", b"base\nhub\n")
        result = self.sync()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.hub / "s.jsonl").read_bytes(), b"base\nhub\n")
        self.assertEqual((self.hub / "s.jsonl.conflict-testhost").read_bytes(), b"base\nlocal\n")
        self.assertEqual((self.local / "s.jsonl").read_bytes(), b"base\nhub\n")


    def test_push_only_sends_up_without_pulling_the_archive_down(self):
        write(self.local / "mine.jsonl", b"mine\n")
        write(self.hub / "theirs.jsonl", b"theirs\n")

        result = self.sync("--push-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.hub / "mine.jsonl").read_bytes(), b"mine\n")
        self.assertFalse((self.local / "theirs.jsonl").exists())
        self.assertIn("holding 1 hub file(s) back", result.stdout)

    def test_push_only_still_restores_the_hub_copy_of_a_conflict(self):
        write(self.local / "s.jsonl", b"line-a\n")
        write(self.hub / "s.jsonl", b"line-b\n")

        result = self.sync("--push-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        # The diverged copy is preserved on both sides and the hub version is
        # restored locally, so the path is never left missing.
        self.assertEqual((self.local / "s.jsonl").read_bytes(), b"line-b\n")
        self.assertEqual((self.local / "s.jsonl.conflict-testhost").read_bytes(), b"line-a\n")
        self.assertEqual((self.hub / "s.jsonl.conflict-testhost").read_bytes(), b"line-a\n")

    def test_dry_run_changes_nothing(self):
        write(self.hub / "c.jsonl", b"hub c\n")
        result = self.sync("--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.local / "c.jsonl").exists())
        self.assertIn("pull=1", result.stdout)

    def test_active_session_is_never_synced(self):
        write(self.hub / "active.jsonl", b"base\n")
        write(self.local / "active.jsonl", b"base\nhost\n")
        env = dict(self.env, PI_SESSION_FILE=str(self.local / "active.jsonl"))
        result = self.sync(env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.hub / "active.jsonl").read_bytes(), b"base\n")
        self.assertIn("skipped_active=1", result.stdout)

    def test_case_insensitive_local_pairs_case_variant_paths(self):
        local_file = self.local / "-projects-demo" / "s.jsonl"
        hub_file = self.hub / "-Projects-demo" / "s.jsonl"
        write(local_file, b"same\n")
        write(hub_file, b"same\n")
        def spellings(root: Path, name: str) -> list[str]:
            # A case-insensitive filesystem resolves any spelling to one entry,
            # so listing the directory is the only honest way to see a second.
            return sorted(entry.name for entry in root.iterdir()
                          if entry.name.casefold() == name.casefold())

        result = self.sync("--case-insensitive-local")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("pull=0 push=0", result.stdout)
        self.assertEqual(spellings(self.hub, "-projects-demo"), ["-Projects-demo"])

        # Remote appends: pull into the existing local spelling.
        write(hub_file, b"same\nextra\n")
        result = self.sync("--case-insensitive-local")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(local_file.read_bytes(), b"same\nextra\n")
        self.assertEqual(spellings(self.local, "-projects-demo"), ["-projects-demo"])

        # Local appends: push to the existing hub spelling without duplicating.
        write(local_file, b"same\nextra\nlocal\n")
        result = self.sync("--case-insensitive-local")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(hub_file.read_bytes(), b"same\nextra\nlocal\n")
        self.assertEqual(spellings(self.hub, "-projects-demo"), ["-Projects-demo"])

        again = self.sync("--case-insensitive-local", "--dry-run")
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("pull=0 push=0", again.stdout)

    def test_remote_hub_protocol_through_fake_ssh(self):
        write(self.local / "a.jsonl", b"base\nlocal\n")
        write(self.hub / "b.jsonl", b"remote b\n")
        fakebin = self.base / "bin"
        fakebin.mkdir()
        fake_ssh = fakebin / "ssh"
        fake_ssh.write_text(
            "#!/usr/bin/env python3\n"
            "import os, sys\n"
            "args = sys.argv[1:]\n"
            "i = 0\n"
            "while i < len(args):\n"
            "    a = args[i]\n"
            "    if a in ('-o', '-p', '-i', '-l', '-F'):\n"
            "        i += 2\n"
            "        continue\n"
            "    if a.startswith('-'):\n"
            "        i += 1\n"
            "        continue\n"
            "    break\n"
            "cmd = args[i + 1:]\n"
            "if not cmd:\n"
            "    sys.exit(2)\n"
            "os.execvp(cmd[0], cmd)\n"
        )
        env = dict(self.env, PI_SESSIONS_SSH=shlex.join([sys.executable, str(fake_ssh)]))
        result = subprocess.run(
            [sys.executable, str(SYNC), "--local", str(self.local), "--hub", f"fakehost:{self.hub}",
             "--host-label", "testhost"],
            text=True, capture_output=True, check=False, env=env,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.hub / "a.jsonl").read_bytes(), b"base\nlocal\n")
        self.assertEqual((self.local / "b.jsonl").read_bytes(), b"remote b\n")


class PiSessionLegacyLinkTests(unittest.TestCase):
    NAME = "2026-07-13T14-53-12-186Z_019f5bf7-c47a-79b5-a514-41d159b76c84.jsonl"

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def run_link(self, *extra):
        return subprocess.run(
            [sys.executable, str(LINK), "--root", str(self.root), *extra],
            text=True, capture_output=True, check=False,
        )

    @needs_symlinks
    def test_links_legacy_sessions_idempotently(self):
        legacy = self.root / "--home-juan-projects-demo--"
        write(legacy / self.NAME, b'{"type":"session","version":3,"id":"019f5bf7-c47a-79b5-a514-41d159b76c84"}\n')
        write(legacy / "session.jsonl", b'{"type":"session"}\n')
        write(legacy / "notes.md", b"not a session\n")
        write(self.root / "already.jsonl", b"real\n")

        dry = self.run_link()
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertFalse((self.root / self.NAME).exists())
        self.assertIn("would link=1", dry.stdout)

        applied = self.run_link("--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        link = self.root / self.NAME
        self.assertTrue(link.is_symlink())
        self.assertEqual(os.readlink(link), f"--home-juan-projects-demo--/{self.NAME}")
        self.assertTrue(link.resolve().is_file())
        self.assertFalse((self.root / "session.jsonl").exists())
        self.assertFalse((self.root / "notes.md").exists())
        self.assertEqual((self.root / "already.jsonl").read_bytes(), b"real\n")

        again = self.run_link("--apply")
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("linked=0 already_linked=1", again.stdout)

    @needs_symlinks
    def test_colliding_basenames_link_under_their_header_ids(self):
        # Real case from the merged tree: two different sessions share a filename.
        canonical_id = "019f5bf7-c47a-79b5-a514-41d159b76c84"
        other_id = "019f5d2c-48a5-7bd8-ae24-2fb3c2cd7321"
        nested = self.root / "-projects-demo" / self.NAME
        named = self.root / "--home-juan-projects-demo--" / self.NAME
        write(nested, b'{"type":"session","version":3,"id":"' + other_id.encode() + b'"}\n')
        write(named, b'{"type":"session","version":3,"id":"' + canonical_id.encode() + b'"}\n')

        applied = self.run_link("--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        # The file whose name carries its own header id keeps the flat name.
        primary = self.root / self.NAME
        self.assertTrue(primary.is_symlink())
        self.assertEqual(os.readlink(primary), f"--home-juan-projects-demo--/{self.NAME}")
        # The other session stays reachable under a name built from its own id.
        alternate = self.root / f"2026-07-13T14-53-12-186Z_{other_id}.jsonl"
        self.assertTrue(alternate.is_symlink())
        self.assertEqual(os.readlink(alternate), f"-projects-demo/{self.NAME}")
        self.assertTrue(alternate.resolve().is_file())
        self.assertIn(f"collisions_relinked=1", applied.stdout)

        again = self.run_link("--apply")
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("linked=0 already_linked=2", again.stdout)

    @needs_symlinks
    def test_same_header_id_duplicate_gets_one_link(self):
        session_id = "019f5bf7-c47a-79b5-a514-41d159b76c84"
        body = b'{"type":"session","version":3,"id":"' + session_id.encode() + b'"}\n'
        write(self.root / "-projects-demo" / self.NAME, body)
        write(self.root / "--home-juan-projects-demo--" / self.NAME, body)

        applied = self.run_link("--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertIn("duplicates_skipped=1", applied.stdout)
        self.assertIn("collisions_relinked=0", applied.stdout)
        links = [path for path in self.root.iterdir() if path.is_symlink()]
        self.assertEqual(len(links), 1)

    def test_does_not_overwrite_existing_flat_session(self):
        write(self.root / self.NAME, b"flat\n")
        write(self.root / "-legacy" / self.NAME, b'{"type":"session","version":3,"id":"z"}\n')
        result = self.run_link("--apply")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.root / self.NAME).is_symlink())
        self.assertEqual((self.root / self.NAME).read_bytes(), b"flat\n")
        self.assertIn("existing=1", result.stdout)

class PiSessionLockTests(unittest.TestCase):
    LOCK = ".pi-sessions-sync.lock"

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.local = self.base / "local"
        self.hub = self.base / "hub"
        self.local.mkdir()
        self.hub.mkdir()
        self.env = {k: v for k, v in os.environ.items() if k != "PI_SESSION_FILE"}

    def sync(self, *extra):
        return subprocess.run(
            [sys.executable, str(SYNC), "--local", str(self.local), "--hub", str(self.hub),
             "--host-label", "testhost", *extra],
            text=True, capture_output=True, check=False, env=self.env,
        )

    def hold_lock(self, *, age_seconds=0):
        lock = self.hub / self.LOCK
        lock.write_text("pid=1 host=otherhost started=2026-01-01T00:00:00Z\n")
        if age_seconds:
            stamp = time.time() - age_seconds
            os.utime(lock, (stamp, stamp))
        return lock

    def test_live_lock_blocks_a_real_run(self):
        write(self.local / "a.jsonl", b"local a\n")
        self.hold_lock()

        result = self.sync()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("hub lock is held", result.stderr)
        self.assertIn("otherhost", result.stderr)
        self.assertFalse((self.hub / "a.jsonl").exists())

    @needs_rsync
    def test_stale_lock_is_broken_and_the_run_proceeds(self):
        write(self.local / "a.jsonl", b"local a\n")
        lock = self.hold_lock(age_seconds=7200)

        result = self.sync("--lock-timeout", "60")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("broke a stale hub lock", result.stderr)
        self.assertEqual((self.hub / "a.jsonl").read_bytes(), b"local a\n")
        self.assertFalse(lock.exists())

    @needs_rsync
    def test_break_lock_overrides_a_live_lock(self):
        write(self.local / "a.jsonl", b"local a\n")
        self.hold_lock()

        result = self.sync("--break-lock")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.hub / "a.jsonl").read_bytes(), b"local a\n")
        self.assertFalse((self.hub / self.LOCK).exists())

    @needs_rsync
    def test_lock_is_released_and_never_transferred(self):
        write(self.local / "a.jsonl", b"local a\n")
        result = self.sync()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.hub / self.LOCK).exists())
        self.assertFalse((self.local / self.LOCK).exists())

        again = self.sync()
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("pull=0 push=0", again.stdout)
        self.assertFalse((self.local / self.LOCK).exists())


    @needs_rsync
    def test_sigterm_releases_the_hub_lock(self):
        write(self.local / "a.jsonl", b"local a\n")
        fakebin = self.base / "bin"
        fakebin.mkdir()
        slow_rsync = fakebin / "rsync"
        slow_rsync.write_text("#!/bin/sh\nsleep 30\n")
        slow_rsync.chmod(0o755)
        env = dict(self.env, PATH=f"{fakebin}{os.pathsep}{os.environ['PATH']}")

        proc = subprocess.Popen(
            [sys.executable, str(SYNC), "--local", str(self.local), "--hub", str(self.hub),
             "--host-label", "testhost"],
            text=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env,
        )
        self.addCleanup(proc.kill)
        lock = self.hub / self.LOCK
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline and not lock.exists():
            time.sleep(0.05)
        self.assertTrue(lock.exists(), "the run should hold the lock before transferring")

        proc.terminate()
        proc.wait(timeout=20)
        self.assertNotEqual(proc.returncode, 0)
        self.assertFalse(lock.exists(), "SIGTERM must release the hub lock")


    @needs_rsync
    def test_rsync_failure_releases_the_hub_lock(self):
        write(self.local / "a.jsonl", b"local a\n")
        fakebin = self.base / "bin"
        fakebin.mkdir()
        broken_rsync = fakebin / "rsync"
        broken_rsync.write_text("#!/bin/sh\necho 'rsync: connection unexpectedly closed' >&2\nexit 12\n")
        broken_rsync.chmod(0o755)
        env = dict(self.env, PATH=f"{fakebin}{os.pathsep}{os.environ['PATH']}")

        result = self.sync_in(env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rsync failed", result.stderr)
        self.assertFalse((self.hub / self.LOCK).exists(), "a failed transfer must not keep the lock")

    def sync_in(self, env):
        return subprocess.run(
            [sys.executable, str(SYNC), "--local", str(self.local), "--hub", str(self.hub),
             "--host-label", "testhost"],
            text=True, capture_output=True, check=False, env=env,
        )

    def test_dry_run_reports_a_held_lock_without_writing(self):
        write(self.local / "a.jsonl", b"local a\n")
        lock = self.hold_lock()

        result = self.sync("--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("hub lock held", result.stderr)
        self.assertFalse((self.hub / "a.jsonl").exists())
        self.assertTrue(lock.exists())

class PiSessionStatusTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "sessions"
        write(self.root / f"2026-01-01T00-00-00-000Z_{'a' * 8}.jsonl", b'{"type":"session"}\n')
        write(self.root / "--projects-demo--" / "s.jsonl", b'{"type":"session"}\n')
        if not HAVE_SYMLINKS:
            self.skipTest("creating symlinks is not permitted on this host")
        os.symlink("--projects-demo--/s.jsonl", self.root / "linked.jsonl")

    def run_status(self, *extra):
        env = dict(os.environ, PI_CODING_AGENT_SESSION_DIR=str(self.root),
                   PI_SESSION_FILE=str(self.root / "none.jsonl"))
        args = [sys.executable, str(STATUS), "--no-rex", "--only", "fram"]
        if "--hub" not in extra:
            args += ["--hub", str(self.root)]
        return subprocess.run(
            [*args, *extra],
            text=True, capture_output=True, check=False, env=env,
        )

    def test_reports_local_counts_as_json(self):
        result = self.run_status("--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        host = report["hosts"][0]
        self.assertEqual(host["host"], "fram")
        self.assertEqual(host["files"], "2")
        self.assertEqual(host["links"], "1")
        self.assertEqual(host["broken"], "0")
        self.assertRegex(host["size"], r"^\d+[KMGT]$")
        self.assertEqual(host["pending"], "hub (canonical)")

    def test_a_foreign_hub_label_does_not_call_the_local_tree_the_hub(self):
        # Every Linux replica has a tree at the hub's path, so a report run from
        # another machine must not label its own counts canonical.
        foreign = self.root.parent / "hubtree"
        foreign.mkdir(exist_ok=True)
        result = self.run_status("--json", "--hub", f"some-other-host:{foreign}")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["hosts"][0]["pending"],
                         "local tree (not the hub)")
        self.assertIn("is not some-other-host", result.stderr)
        # The same tree spelled without a host is the hub, as it is here.
        local = self.run_status("--json", "--hub", str(foreign))
        self.assertEqual(json.loads(local.stdout)["hosts"][0]["pending"], "hub (canonical)")

    def test_prints_a_table_without_json(self):
        result = self.run_status()
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertTrue(lines[0].startswith("hub:"))
        self.assertIn("host", lines[1])
        row = next(line for line in lines if line.startswith("fram"))
        self.assertIn("hub (canonical)", row)

class ParseHubTests(unittest.TestCase):
    """A colon separates host from path only when it is not a Windows drive."""

    def modules(self):
        spec = importlib.util.spec_from_file_location("pi_sessions_sync_parse", SYNC)
        sync = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sync)
        return (sync, pi_sessions_lib)

    def test_windows_drive_paths_are_local_hubs(self):
        for module in self.modules():
            for value in (r"C:\Users\juan\hub", "C:/Users/juan/hub"):
                self.assertEqual(module.parse_hub(value), (False, "", value), f"{module.__name__}: {value}")

    def test_posix_and_remote_specs_keep_their_meaning(self):
        for module in self.modules():
            self.assertEqual(module.parse_hub("/home/juan/hub"), (False, "", "/home/juan/hub"))
            self.assertEqual(module.parse_hub("~/hub"), (False, "", os.path.expanduser("~/hub")))
            self.assertEqual(module.parse_hub("fram:/home/juan/hub"),
                             (True, "fram", "/home/juan/hub"))


class PiSessionFleetTests(unittest.TestCase):
    def setUp(self):
        # The fleet runner exits early when its hub is missing, so these fixtures
        # need a hub of their own. Pointing at the real `pi/agent/sessions` made
        # them pass only on a machine that runs Pi and fail in a clean checkout —
        # which is exactly what a CI checkout is (found 2027-01-01).
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.hub = Path(self.temp.name, "hub")
        self.hub.mkdir()

    def run_fleet(self, *extra, env=None):
        return subprocess.run(
            [sys.executable, str(SYNC_ALL), "--hub", str(self.hub), *extra],
            text=True, capture_output=True, check=False, env=env,
        )

    def test_unknown_host_is_rejected(self):
        result = self.run_fleet("--only", "nosuchhost", "--dry-run")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unknown host", result.stderr)


    def test_missing_local_hub_is_rejected(self):
        result = subprocess.run(
            [sys.executable, str(SYNC_ALL), "--hub", str(ROOT / "does-not-exist"), "--dry-run"],
            text=True, capture_output=True, check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("local hub not found", result.stderr)

    def test_a_foreign_hub_label_says_what_it_skips(self):
        # Silence here is indistinguishable from a clean run in which the hub was
        # never relinked and no replica was ever pushed back.
        result = self.run_fleet("--hub", "some-other-host:/nonexistent/pi/sessions",
                                "--only", "bf-win", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("is not some-other-host", result.stderr)
        self.assertIn("skipped", result.stderr)

    def test_dry_run_describes_work_without_running_tools(self):
        # A stripped PATH proves the plan needs neither ssh nor rex.
        env = dict(os.environ, PATH="/usr/bin:/bin")
        result = self.run_fleet("--dry-run", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("would merge over ssh", result.stdout)
        self.assertIn("would stage with rex", result.stdout)
        self.assertIn("would relink legacy sessions", result.stdout)
        self.assertIn("hosts ok", result.stdout)

@needs_rsync
class StagedMergeTests(unittest.TestCase):
    """Exercise the staged path with Rex stubbed, since it is the destructive one."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.hub = self.base / "hub"
        self.remote = self.base / "remote"
        self.hub.mkdir()
        self.remote.mkdir()
        import importlib.util
        spec = importlib.util.spec_from_file_location("pi_sessions_sync_all_staged", SYNC_ALL)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)
        self.pushed = []
        self.fetched = []
        # Retrofit the fetched files onto the real filesystem, which is what
        # rex cp does on a real host.
        self.module.rex_manifest = lambda url, path, name: dict(self.manifest)
        self.module.rex_copy_files = self.fake_copy
        self.module.rex_push_files = self.fake_push
        self.module.rex_lineage = lambda host, script: "linked 0 path(s), 0 already present"

    def fake_copy(self, url, remote_root, rels, dest_root, name, deadline_seconds=300):
        for rel in rels:
            self.fetched.append(rel)
            target = dest_root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes((self.remote / rel).read_bytes())
        return len(rels)

    def fake_push(self, url, remote_root, rels, hub_root, name):
        self.pushed.extend(rels)
        return len(rels)

    def merge(self, push_back=True):
        host = {"name": "fake-rex", "kind": "rex", "target": "https://fake", "path": str(self.remote)}
        with mock.patch.dict(os.environ, {"PATH": f"{self.base}{os.pathsep}{os.environ['PATH']}"}):
            return self.module.merge_staged(host, str(self.hub), True, str(self.hub), 1,
                                            SYNC, LINK, LINEAGE, push_back, False, False, 0)

    def test_fetches_what_the_hub_lacks_and_never_truncates_the_replica(self):
        name = "2026-01-02T00-00-00-000Z_01a0e97b-301d-76da-8285-7929e713dacb.jsonl"
        diverged = "2026-01-01T00-00-00-000Z_01a0e97a-301d-76da-8285-7929e713dacb.jsonl"
        body = b'{"type":"session","version":3,"id":"01a0e97b-301d-76da-8285-7929e713dacb"}\n'
        write(self.remote / name, body)
        # Genuinely diverged: the replica holds more bytes that are not a prefix of
        # the hub's copy, so the merge keeps the hub canonical and preserves the
        # replica's content beside it. The replica's own file must then be left as
        # it is: rex cp cannot merge, so pushing the shorter copy would lose it.
        write(self.remote / diverged, b"y" * 200)
        write(self.hub / diverged, b"x" * 150)
        # The replica copy is older than the hub's, which is the state that used to
        # select it for overwrite.
        self.manifest = {name: (len(body), 1.0), diverged: (200, time.time() - 100)}

        summary = self.merge()

        self.assertIn(name, self.fetched)
        self.assertIn(diverged, self.fetched)
        # The replica's diverged bytes survive as a conflict copy on the hub.
        conflicts = sorted(p.name for p in self.hub.iterdir() if ".conflict-" in p.name)
        self.assertEqual(len(conflicts), 1)
        self.assertEqual((self.hub / conflicts[0]).read_bytes(), b"y" * 200)
        # And the replica keeps its own 200 bytes: not rewritten with 150.
        self.assertNotIn(diverged, self.pushed)
        self.assertIn("diverged", summary)
        self.assertIn("lineage", summary)

    def test_failed_push_back_never_copies_the_hub_over_the_replica(self):
        name = "2026-01-02T00-00-00-000Z_01a0e97b-301d-76da-8285-7929e713dacb.jsonl"
        write(self.remote / name, b"replica bytes that hold more")
        write(self.hub / name, b"short")

        def fail_manifest(*_args, **_kwargs):
            raise SystemExit("rex server version mismatch")

        calls = []
        self.module.rex_manifest = fail_manifest
        self.module.rex = lambda *args, **kwargs: calls.append(args)
        host = {"name": "fake-rex", "kind": "rex", "target": "https://fake",
                "path": str(self.remote)}

        summary = self.module.push_back_to(host, str(self.hub), 0)

        self.assertEqual(calls, [])
        self.assertEqual((self.remote / name).read_bytes(), b"replica bytes that hold more")
        self.assertIn("untouched", summary)

    def test_push_back_is_skipped_unless_asked_for(self):
        name = "2026-01-02T00-00-00-000Z_01a0e97b-301d-76da-8285-7929e713dacb.jsonl"
        body = b'{"type":"session","version":3,"id":"01a0e97b-301d-76da-8285-7929e713dacb"}\n'
        write(self.remote / name, body)
        self.manifest = {name: (len(body), 1.0)}

        self.merge(push_back=False)

        self.assertEqual(self.pushed, [])


class LockStealTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.lock = Path(self.temp.name) / ".pi-sessions-sync.lock"
        import importlib.util
        spec = importlib.util.spec_from_file_location("pi_sessions_sync", SYNC)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)

    def age_lock(self, seconds: int) -> None:
        stamp = time.time() - seconds
        os.utime(self.lock, (stamp, stamp))

    def test_a_stale_lock_is_stolen_by_the_first_caller_only(self):
        self.lock.write_text("pid=1", encoding="utf-8")
        self.age_lock(120)
        first = self.module.local_lock_acquire(self.lock, "pid=2", 60, False)
        self.assertTrue(first["acquired"])
        self.assertTrue(first["stale"])
        # The winner's lock is fresh, so any run that read the old age a moment
        # earlier backs off instead of merging alongside it.
        second = self.module.local_lock_acquire(self.lock, "pid=3", 60, False)
        self.assertFalse(second["acquired"])
        self.assertEqual(self.lock.read_text(encoding="utf-8"), "pid=2")

    def test_a_steal_leaves_no_sidecar_behind(self):
        self.lock.write_text("pid=1", encoding="utf-8")
        self.age_lock(120)
        self.assertTrue(self.module.steal_lock(self.lock, "pid=2", 60))
        self.assertEqual(sorted(p.name for p in self.lock.parent.iterdir()),
                         [".pi-sessions-sync.lock"])

    def test_two_processes_cannot_both_steal_the_same_lock(self):
        # Reverting steal_lock to a plain write_text makes both racers report
        # success, which is the concurrency bug it exists to stop.
        code = (
            "import importlib.util, sys\n"
            "spec = importlib.util.spec_from_file_location('s', sys.argv[1])\n"
            "module = importlib.util.module_from_spec(spec)\n"
            "spec.loader.exec_module(module)\n"
            "from pathlib import Path\n"
            "result = module.local_lock_acquire(Path(sys.argv[2]), 'pid=' + sys.argv[3], 60, False)\n"
            "print(result['acquired'])\n"
        )
        for _ in range(8):
            self.lock.write_text("pid=1", encoding="utf-8")
            self.age_lock(120)
            procs = [subprocess.Popen([sys.executable, "-c", code, str(SYNC), str(self.lock), str(n)],
                                      stdout=subprocess.PIPE, text=True) for n in (2, 3)]
            outcomes = sorted(p.communicate()[0].strip() for p in procs)
            self.assertEqual(outcomes, ["False", "True"])

    def test_steal_backs_off_when_another_run_already_moved_the_lock(self):
        self.assertFalse(self.module.steal_lock(self.lock, "pid=2", 60))
        self.assertFalse(self.lock.exists())

    def test_restore_does_not_clobber_a_lock_a_third_run_created_meanwhile(self):
        self.lock.write_text("pid=1", encoding="utf-8")
        real_rename = os.rename

        def racing_rename(src, dst):
            real_rename(src, dst)
            self.lock.write_text("pid=third", encoding="utf-8")

        with mock.patch.object(self.module.os, "rename", side_effect=racing_rename):
            self.assertFalse(self.module.steal_lock(self.lock, "pid=2", 60))
        self.assertEqual(self.lock.read_text(encoding="utf-8"), "pid=third")
        self.assertEqual(sorted(p.name for p in self.lock.parent.iterdir()),
                         [".pi-sessions-sync.lock"])

    def test_heartbeat_refreshes_a_held_lock_until_stopped(self):
        state = {"held": True, "stop_heartbeat": None}
        calls = []

        def dispatch(op, force):
            calls.append((op, force))
            return {"refreshed": True}

        stopper = self.module.start_lock_heartbeat(dispatch, state, 3, interval=0.05)
        self.assertIsNotNone(stopper)
        deadline = time.time() + 2
        while not calls and time.time() < deadline:
            time.sleep(0.02)
        stopper.set()
        self.assertEqual(calls[0], ("refresh", False))
        self.assertIs(state["stop_heartbeat"], stopper)

    def test_refresh_touches_only_its_own_lock(self):
        self.lock.write_text("pid=1 host=hub", encoding="utf-8")
        self.age_lock(120)
        self.assertTrue(self.module.local_lock_refresh(self.lock, "pid=1")["refreshed"])
        self.assertLess(time.time() - self.lock.stat().st_mtime, 10)
        self.age_lock(120)
        result = self.module.local_lock_refresh(self.lock, "pid=2")
        self.assertFalse(result["refreshed"])
        self.assertGreater(time.time() - self.lock.stat().st_mtime, 60)
        self.lock.unlink()
        self.assertFalse(self.module.local_lock_refresh(self.lock, "pid=1")["refreshed"])
        self.assertFalse(self.lock.exists())


class FleetDriverTests(unittest.TestCase):
    """merge_ssh runs three scripts on the host; prove the third one cannot break it."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        base = Path(self.temp.name)
        self.hub = base / "hub"
        self.remote = base / "remote"
        self.hub.mkdir()
        self.remote.mkdir()
        self.bin = base / "bin"
        self.bin.mkdir()
        shim = self.bin / "ssh"
        shim.write_text(
            "#!/usr/bin/env python3\n"
            "import os, subprocess, sys\n"
            "args = sys.argv[1:]\n"
            "i = 0\n"
            "while i < len(args):\n"
            "    a = args[i]\n"
            "    if a in ('-o', '-p', '-i', '-l', '-F'):\n"
            "        i += 2\n"
            "        continue\n"
            "    if a.startswith('-'):\n"
            "        i += 1\n"
            "        continue\n"
            "    break\n"
            "cmd = args[i + 1:]\n"
            "data = sys.stdin.buffer.read()\n"
            "# Only the lineage script prints this line; the link script mentions\n"
            "# parentSession in its docstring, so matching that word would fail the wrong step.\n"
            "if b'that do not resolve' in data and os.environ.get('FAIL_LINEAGE') == '1':\n"
            "    sys.stderr.write('ssh: connection reset by peer\\n')\n"
            "    sys.exit(255)\n"
            "done = subprocess.run(cmd, input=data, capture_output=True)\n"
            "sys.stdout.buffer.write(done.stdout)\n"
            "sys.stderr.buffer.write(done.stderr)\n"
            "sys.exit(done.returncode)\n"
        )
        shim.chmod(0o755)
        import importlib.util
        spec = importlib.util.spec_from_file_location("pi_sessions_sync_all_mod", SYNC_ALL)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)

    def merge(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("pi_sessions_sync_all", SYNC_ALL)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        host = {"name": "fakehost", "kind": "ssh", "target": "fakehost", "path": str(self.remote)}
        shim = shlex.join([sys.executable, str(self.bin / "ssh")])
        with mock.patch.dict(os.environ, {"PI_SESSIONS_SSH": shim}):
            return module.merge_ssh(host, str(self.hub), 1, SYNC, LINK, LINEAGE, False)

    def test_every_ssh_pass_gets_the_merge_budget(self):
        # Asserting the default would still pass if merge_ssh forgot to pass it,
        # which is exactly the 150 s bug: observe the call instead.
        seen = []

        def fake_ssh(target, script, args, timeout=None):
            seen.append((script.name, timeout))
            if script.name.startswith("pi-sessions-sync"):
                return "Pi sessions sync: pull=0 push=0 conflicts=0 skipped_active=0\n"
            return "linked 0 path(s), 0 already present\n"

        self.module.ssh_python = fake_ssh
        host = {"name": "fakehost", "kind": "ssh", "target": "fakehost", "path": str(self.remote)}
        self.module.merge_ssh(host, str(self.hub), 1, SYNC, LINK, LINEAGE, False)
        self.assertEqual([name for name, _ in seen],
                         ["pi-sessions-sync.py", "pi-sessions-link-legacy.py",
                          "pi-sessions-lineage.py"])
        self.assertEqual({timeout for _, timeout in seen}, {self.module.MERGE_TIMEOUT})

    def test_a_merge_is_given_hours_not_the_probe_budget(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("pi_sessions_sync_all_budget", SYNC_ALL)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertEqual(module.MERGE_TIMEOUT, 3600)
        self.assertEqual(module.merge_ssh.__defaults__[-1], module.MERGE_TIMEOUT)

    @needs_rsync
    def test_merge_reports_what_the_lineage_pass_did(self):
        write(self.remote / "2026-01-02T00-00-00-000Z_01a0e97b-301d-76da-8285-7929e713dacb.jsonl",
              b'{"type":"session","version":3,"id":"01a0e97b-301d-76da-8285-7929e713dacb"}\n')
        summary = self.merge()
        self.assertIn("Pi sessions sync", summary)
        self.assertIn("Legacy Pi sessions", summary)
        self.assertIn("lineage ", summary)

    @needs_rsync
    def test_lineage_failure_is_reported_and_does_not_fail_the_merge(self):
        write(self.remote / "2026-01-02T00-00-00-000Z_01a0e97b-301d-76da-8285-7929e713dacb.jsonl",
              b'{"type":"session","version":3,"id":"01a0e97b-301d-76da-8285-7929e713dacb"}\n')
        with mock.patch.dict(os.environ, {"FAIL_LINEAGE": "1"}):
            summary = self.merge()
        self.assertIn("Pi sessions sync", summary)
        self.assertIn("lineage unavailable", summary)
        # The session still reached the hub: a broken parent link is not a sync error.
        self.assertTrue((self.hub / "2026-01-02T00-00-00-000Z_01a0e97b-301d-76da-8285-7929e713dacb.jsonl").is_file())


class LibScratchTests(unittest.TestCase):
    def test_scratch_dir_is_removed_even_when_the_probe_fails(self):
        holder = {}
        with self.assertRaises(RuntimeError):
            with pi_sessions_lib.scratch_dir("pi-test-") as path:
                holder["path"] = path
                raise RuntimeError("boom")
        self.assertFalse(holder["path"].exists())

    def test_lineage_summary_reports_the_outcome_line(self):
        applied = ("lineage: 10 sessions, 3 parent reference(s) that do not resolve\n"
                   "  fixable here     3 reference(s) to 2 parent path(s)\n"
                   "linked 2 path(s), 1 already present\n")
        self.assertEqual(pi_sessions_lib.lineage_summary(applied),
                         "linked 2 path(s), 1 already present")
        dry = "lineage: 10 sessions, 0 parent reference(s) that do not resolve\n"
        self.assertEqual(pi_sessions_lib.lineage_summary(dry), "no lineage output")

    def test_pending_line_handles_plan_and_error_output(self):
        plan = pi_sessions_lib.pending_line(
            "Pi sessions sync: pull=2 push=0 conflicts=1 skipped_active=0\n")
        self.assertEqual(plan, "pull=2 push=0 conflicts=1")
        error = pi_sessions_lib.pending_line("done\nssh: Could not resolve hostname x\nDONE\n")
        self.assertEqual(error, "no plan: ssh: Could not resolve hostname x")

class LineageRepairTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.root = self.base / "sessions"
        self.home = self.base / "home"
        self.root.mkdir()
        self.home.mkdir()
        self.lineage = ROOT / "scripts/pi-sessions-lineage.py"

    def session(self, path: Path, session_id: str, parent: str | None = None) -> None:
        header = {"type": "session", "version": 3, "id": session_id}
        if parent is not None:
            header["parentSession"] = parent
        write(path, (json.dumps(header) + "\n").encode())

    def run_lineage(self, *extra):
        return subprocess.run(
            [sys.executable, str(self.lineage), "--root", str(self.root),
             "--home", str(self.home), "--json", *extra],
            capture_output=True, text=True, check=True,
        )

    @needs_symlinks
    def test_links_a_missing_parent_that_exists_elsewhere_in_the_tree(self):
        uuid = "01a0e97b-301d-76da-8285-7929e713dacb"
        name = f"2026-01-02T00-00-00-000Z_{uuid}.jsonl"
        self.session(self.root / name, uuid)
        moved = self.home / ".pi" / "agent" / "sessions" / "--demo--" / name
        child = self.root / "--demo--" / "2026-01-03T00-00-00-000Z_01a0e97c-301d-76da-8285-7929e713dacb.jsonl"
        self.session(child, "01a0e97c-301d-76da-8285-7929e713dacb", str(moved))

        plan = json.loads(self.run_lineage().stdout)
        self.assertEqual(len(plan["resolvable"]), 1)
        self.assertFalse(moved.exists())

        applied = json.loads(self.run_lineage("--apply").stdout)
        self.assertEqual(len(applied["resolvable"]), 1)
        self.assertTrue(moved.is_symlink())
        self.assertEqual(Path(os.path.realpath(moved)), Path(os.path.realpath(self.root / name)))

        again = json.loads(self.run_lineage("--apply").stdout)
        self.assertEqual(len(again["resolvable"]), 0)

    def test_refuses_when_the_name_matches_a_session_with_another_id(self):
        # Two different sessions can share a legacy filename; linking the wrong
        # one would silently mis-parent the tree, so it is reported instead.
        wanted_id = "01a0e97b-301d-76da-8285-7929e713dacb"
        other_id = "01a0e97b-301d-76da-8285-7929e713dacc"
        name = f"2026-01-02T00-00-00-000Z_{wanted_id}.jsonl"
        self.session(self.root / "--kept--" / name, other_id)
        moved = self.home / "old" / name
        child = self.root / "--demo--" / "2026-01-03T00-00-00-000Z_01a0e97c-301d-76da-8285-7929e713dacb.jsonl"
        self.session(child, "01a0e97c-301d-76da-8285-7929e713dacb", str(moved))

        plan = json.loads(self.run_lineage("--apply").stdout)
        self.assertEqual(plan["resolvable"], {})
        self.assertEqual([entry["path"] for entry in plan["ambiguous"]], [str(moved)])
        self.assertFalse(moved.exists())

    def test_never_creates_a_path_outside_the_given_home(self):
        uuid = "01a0e97b-301d-76da-8285-7929e713dacb"
        name = f"2026-01-02T00-00-00-000Z_{uuid}.jsonl"
        self.session(self.root / name, uuid)
        foreign = self.base / "elsewhere" / name
        child = self.root / "2026-01-03T00-00-00-000Z_01a0e97c-301d-76da-8285-7929e713dacb.jsonl"
        self.session(child, "01a0e97c-301d-76da-8285-7929e713dacb", str(foreign))

        plan = json.loads(self.run_lineage("--apply").stdout)
        self.assertEqual(plan["resolvable"], {})
        self.assertEqual([entry["path"] for entry in plan["unreachable"]], [str(foreign)])
        self.assertFalse(foreign.exists())

    @needs_symlinks
    def test_repairs_a_link_that_dangles_instead_of_calling_it_present(self):
        uuid = "01a0e97b-301d-76da-8285-7929e713dacb"
        name = f"2026-01-02T00-00-00-000Z_{uuid}.jsonl"
        self.session(self.root / name, uuid)
        moved = self.home / "old" / name
        moved.parent.mkdir(parents=True)
        os.symlink(self.home / "gone" / name, moved)          # dangling
        child = self.root / "2026-01-03T00-00-00-000Z_01a0e97c-301d-76da-8285-7929e713dacb.jsonl"
        self.session(child, "01a0e97c-301d-76da-8285-7929e713dacb", str(moved))

        applied = json.loads(self.run_lineage("--apply").stdout)
        self.assertEqual(len(applied["resolvable"]), 1)
        self.assertEqual(applied["applied"], [[str(moved), "linked"]])
        self.assertEqual(Path(os.path.realpath(moved)), Path(os.path.realpath(self.root / name)))

    def test_a_parent_of_dotdot_cannot_escape_the_home(self):
        uuid = "01a0e97b-301d-76da-8285-7929e713dacb"
        name = f"2026-01-02T00-00-00-000Z_{uuid}.jsonl"
        self.session(self.root / name, uuid)
        outside = self.home / ".." / "escape" / name
        child = self.root / "2026-01-03T00-00-00-000Z_01a0e97c-301d-76da-8285-7929e713dacb.jsonl"
        self.session(child, "01a0e97c-301d-76da-8285-7929e713dacb", str(outside))

        plan = json.loads(self.run_lineage("--apply").stdout)
        self.assertEqual(plan["resolvable"], {})
        self.assertEqual([entry["path"] for entry in plan["unreachable"]], [str(outside)])
        self.assertFalse((self.home / ".." / "escape").exists())

    def test_reports_a_parent_this_tree_does_not_hold(self):
        child = self.root / "2026-01-03T00-00-00-000Z_01a0e97c-301d-76da-8285-7929e713dacb.jsonl"
        gone = self.home / "old" / "2026-01-01T00-00-00-000Z_01a0e97a-301d-76da-8285-7929e713dacb.jsonl"
        self.session(child, "01a0e97c-301d-76da-8285-7929e713dacb", str(gone))

        plan = json.loads(self.run_lineage("--apply").stdout)
        self.assertEqual(plan["resolvable"], {})
        self.assertEqual([entry["path"] for entry in plan["absent"]], [str(gone)])


class LibManifestTests(unittest.TestCase):
    def test_needed_from_remote_skips_sidecars_and_unchanged_files(self):
        hub = {"a.jsonl": (10, 100.0), "b.jsonl": (20, 100.0)}
        remote = {"a.jsonl": (10, 100.0), "b.jsonl": (25, 110.0), "c.jsonl": (3, 50.0),
                  "e.jsonl.shepherdr-abc.json": (9, 50.0), ".last-cleanup": (4, 50.0)}
        self.assertEqual(pi_sessions_lib.needed_from_remote(hub, remote), ["b.jsonl", "c.jsonl"])

    def test_needed_from_remote_fetches_a_shorter_but_newer_host_copy(self):
        # A diverged branch is shorter *and* written later; it only becomes a
        # conflict copy if it reaches the merge.
        hub = {"diverged.jsonl": (30, 900.0)}
        remote = {"diverged.jsonl": (10, 950.0)}
        self.assertEqual(pi_sessions_lib.needed_from_remote(hub, remote), ["diverged.jsonl"])

    def test_needed_from_remote_skips_a_stale_shorter_copy(self):
        # The replica's older prefix of a session the hub already has: fetching it
        # would drag the whole backlog over for nothing.
        hub = {"behind.jsonl": (300, 900.0)}
        remote = {"behind.jsonl": (100, 800.0)}
        self.assertEqual(pi_sessions_lib.needed_from_remote(hub, remote), [])


    def test_audit_tree_separates_content_and_finds_real_duplicates(self):
        root = Path(self._tempdir()) / "audit"
        uuid = "01a2956b-7244-718e-8a75-36b4e9e30b70"
        flat = f"2026-01-01T00-00-00-000Z_{uuid}.jsonl"
        write(root / flat, b"x" * 100)
        write(root / "--demo--" / f"2026-01-02T00-00-00-000Z_{uuid}.jsonl", b"y" * 40)
        write(root / "--demo--" / "artifacts" / "run" / "context" / "note.md", b"z" * 5)
        write(root / f"{flat}.conflict-other", b"x" * 100)          # byte-identical
        write(root / f"{flat}.shepherdr-abc.json", b"{}")            # machine-local
        write(root / ".pi-sessions-sync.lock", b"pid=1")             # stale lock
        write(root / ".hidden" / "ignored.jsonl", b"q" * 7)          # never synced

        audit = pi_sessions_lib.audit_tree(root)
        self.assertEqual(audit["stale_lock"], 1)
        self.assertEqual(audit["files"], 4)                          # flat, legacy, artifact, conflict
        self.assertEqual(audit["buckets"]["flat sessions"]["files"], 1)
        self.assertEqual(audit["buckets"]["legacy cwd dirs"]["bytes"], 40)
        self.assertEqual(audit["buckets"]["subagent artifacts"]["bytes"], 5)
        self.assertEqual(audit["buckets"]["conflict copies"]["files"], 1)
        # The conflict copy carries the same bytes as the flat session, so it is
        # the one thing in this tree that could be reclaimed.
        self.assertEqual(audit["duplicate_bytes"], 100)
        self.assertEqual(len(audit["duplicate_groups"]), 1)
        self.assertEqual(len(audit["largest"][0]["path"]), len(flat))
        # Modification time buckets measure churn, so a file touched now is
        # recent whatever its age as a session.
        self.assertEqual(sum(audit["written"].values()), audit["bytes"])
        self.assertEqual(audit["written"]["last 7 days"], audit["bytes"])
        old_file = root / "--demo--" / "artifacts" / "run" / "context" / "note.md"
        os.utime(old_file, (time.time() - 40 * 86400,) * 2)
        settled = pi_sessions_lib.audit_tree(root)
        self.assertEqual(settled["written"]["older"], 5)
        self.assertEqual(settled["written"]["last 7 days"], audit["bytes"] - 5)

        # A crash can leave a right-sized file of NULs; nothing else in the
        # toolchain notices, so the audit has to.
        write(root / "2026-01-04T00-00-00-000Z_01a0e97d-301d-76da-8285-7929e713dacb.jsonl",
              b"\x00" * 64)
        damaged = pi_sessions_lib.audit_tree(root)
        # The fixture's own two .jsonl files are not session documents either, so
        # all three are reported; what matters is that the NUL file is one of them.
        self.assertIn("2026-01-04T00-00-00-000Z_01a0e97d-301d-76da-8285-7929e713dacb.jsonl",
                      damaged["broken"])
        self.assertEqual(len(damaged["broken"]), 3)

    def test_settle_seconds_holds_back_a_file_still_being_written(self):
        # A session another Pi process is appending to is a moving target: a
        # staged copy would send its full size and send it again next run.
        hub = {"live.jsonl": (500, 1000.0), "done.jsonl": (40, 900.0)}
        remote = {"live.jsonl": (700, 1990.0), "done.jsonl": (40, 900.0),
                  "fresh-on-host.jsonl": (10, 1985.0)}
        self.assertEqual(
            pi_sessions_lib.needed_from_remote(hub, remote, settle=120, now=2000.0),
            [],
        )
        # Once it has been quiet for longer than the window it is fair game.
        self.assertEqual(
            sorted(pi_sessions_lib.needed_from_remote(hub, remote, settle=120, now=2200.0)),
            ["fresh-on-host.jsonl", "live.jsonl"],
        )

    def test_settle_seconds_zero_keeps_the_old_behaviour(self):
        hub = {"live.jsonl": (500, 1000.0)}
        remote = {"live.jsonl": (700, 1990.0)}
        self.assertEqual(
            pi_sessions_lib.needed_from_remote(hub, remote, settle=0, now=2000.0),
            ["live.jsonl"],
        )

    def test_settling_files_reports_what_each_direction_waits_on(self):
        manifest = {"live.jsonl": (10, 1990.0), "done.jsonl": (10, 100.0),
                    "live.jsonl.shepherdr-abc.json": (2, 1995.0)}
        self.assertEqual(
            pi_sessions_lib.settling_files(manifest, settle=120, now=2000.0),
            ["live.jsonl"],
        )
        self.assertEqual(pi_sessions_lib.settling_files(manifest, settle=0, now=2000.0), [])

    def test_reverse_diff_selects_what_the_replica_lacks(self):
        # push_back reuses the same rule with the roles swapped: the replica is
        # the "hub" argument, so only files it lacks or holds an older copy of
        # come back.
        replica = {"shared.jsonl": (100, 900.0), "ahead.jsonl": (120, 950.0)}
        hub = {"shared.jsonl": (100, 900.0), "ahead.jsonl": (120, 950.0),
               "new-on-hub.jsonl": (40, 100.0), "hub-continued.jsonl": (300, 950.0)}
        self.assertEqual(
            sorted(pi_sessions_lib.needed_from_remote(replica, hub)),
            ["hub-continued.jsonl", "new-on-hub.jsonl"],
        )

    def test_push_candidates_refuses_to_truncate_a_diverged_replica(self):
        # The reviewer's vector: the replica holds 200 bytes, the hub 150 and a
        # newer mtime. Rewriting it would lose the 50 bytes only the replica has,
        # and rex cp has no conflict handling to fall back on.
        replica = {"diverged.jsonl": (200, 100.0)}
        hub = {"diverged.jsonl": (150, 200.0)}
        needed, diverged = pi_sessions_lib.push_candidates(replica, hub, 0)
        self.assertEqual(needed, [])
        self.assertEqual(diverged, ["diverged.jsonl"])

    def test_push_candidates_still_sends_what_the_replica_lacks(self):
        replica = {"shared.jsonl": (100, 900.0), "behind.jsonl": (80, 100.0)}
        hub = {"shared.jsonl": (100, 900.0), "behind.jsonl": (300, 900.0),
               "new.jsonl": (40, 100.0)}
        # A verified prefix is safe to replace; the file the replica lacks needs
        # no verification at all.
        needed, diverged = pi_sessions_lib.push_candidates(
            replica, hub, 0, verify=lambda rel: rel == "behind.jsonl")
        self.assertEqual(sorted(needed), ["behind.jsonl", "new.jsonl"])
        self.assertEqual(diverged, [])

    def test_push_candidates_holds_back_a_shorter_diverged_copy(self):
        # The fetch rule skips a shorter copy that is older, so no conflict copy
        # exists anywhere: replacing it would be the only place those bytes lived.
        replica = {"shorter.jsonl": (100, 100.0)}
        hub = {"shorter.jsonl": (150, 200.0)}
        needed, diverged = pi_sessions_lib.push_candidates(
            replica, hub, 0, verify=lambda rel: False)
        self.assertEqual(needed, [])
        self.assertEqual(diverged, ["shorter.jsonl"])

    def test_push_candidates_without_verification_never_overwrites(self):
        replica = {"shorter.jsonl": (99, 100.0)}
        hub = {"shorter.jsonl": (150, 200.0)}
        needed, diverged = pi_sessions_lib.push_candidates(replica, hub, 0)
        self.assertEqual(needed, [])
        self.assertEqual(diverged, ["shorter.jsonl"])

    def test_equal_size_divergence_is_neither_pushed_nor_claimed(self):
        # A manifest cannot tell two same-length files apart, and the sync never
        # overwrites on that basis, so nothing is lost; it is simply not reported.
        replica = {"same-size.jsonl": (100, 100.0)}
        hub = {"same-size.jsonl": (100, 200.0)}
        needed, diverged = pi_sessions_lib.push_candidates(replica, hub, 0)
        self.assertEqual((needed, diverged), ([], []))

    def test_hub_locality_is_identity_not_existence(self):
        base = Path(self._tempdir()) / "hubtree"
        base.mkdir(parents=True)
        # A same-named tree on a different machine must not count as the hub, and
        # this machine's own label must, whatever the host happens to be called.
        self.assertFalse(pi_sessions_lib.hub_is_local(True, "some-other-host", str(base)))
        self.assertTrue(pi_sessions_lib.hub_is_local(True, socket.gethostname(), str(base)))
        self.assertTrue(pi_sessions_lib.hub_is_local(False, "whatever", str(base)))
        self.assertFalse(pi_sessions_lib.hub_is_local(False, "whatever", str(base / "missing")))
        with mock.patch.dict(os.environ, {"PI_SESSIONS_HUB_HERE": "1"}):
            self.assertTrue(pi_sessions_lib.hub_is_local(True, "fram", str(base)))

    @needs_symlinks
    def test_local_manifest_matches_what_the_sync_would_send(self):
        root = Path(self._tempdir()) / "sessions"
        write(root / "one.jsonl", b"x" * 10)
        write(root / "--projects-demo--" / "two.jsonl", b"y" * 20)
        write(root / "one.jsonl.shepherdr-abc.json", b"{}")
        write(root / ".pi-sessions-sync.lock", b"pid=1")
        write(root / ".hidden" / "ignored.jsonl", b"z")
        write(root / ".conflicts" / "kept.jsonl", b"w")
        os.symlink("one.jsonl", root / "link.jsonl")

        manifest = pi_sessions_lib.local_manifest(root)
        self.assertEqual(manifest["one.jsonl"][0], 10)
        self.assertEqual(manifest["--projects-demo--/two.jsonl"][0], 20)
        self.assertEqual(manifest[".conflicts/kept.jsonl"][0], 1)
        self.assertNotIn("one.jsonl.shepherdr-abc.json", manifest)
        self.assertNotIn(".pi-sessions-sync.lock", manifest)
        self.assertNotIn(".hidden/ignored.jsonl", manifest)
        self.assertNotIn("link.jsonl", manifest)

    def _tempdir(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        return temp.name


class SessionIdCoverageTests(unittest.TestCase):
    """The hub must hold every session id a replica holds.

    Content legitimately differs between hosts, so id coverage is the one
    completeness statement that holds without trusting the merge rules. These
    tests pin the direction of the invariant: a replica that has not caught up
    is normal, a replica holding something the hub lacks is not.
    """

    STAMP = "2026-01-01T00-00-00-000Z"
    ONE = "01a2956b-1111-4aaa-8bbb-111111111111"
    TWO = "01a2956b-2222-4ccc-9ddd-222222222222"

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.hub = Path(temp.name) / "hub"
        write(self.hub / "--demo--" / f"{self.STAMP}_{self.ONE}.jsonl", b'{"type":"session"}\n')
        spec = importlib.util.spec_from_file_location("pi_sessions_status_under_test", STATUS)
        self.status = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.status)

    def coverage(self, ids_by_host, reachable=None):
        hosts = [{"name": name, "kind": "local"} for name in ids_by_host]

        def fake_uuids(host, hub_path):
            if reachable is not None and host["name"] not in reachable:
                raise SystemExit(f"probe of {host['name']} failed")
            return set(ids_by_host[host["name"]])

        args = types.SimpleNamespace(only=[], no_rex=True)
        with mock.patch.object(self.status, "HOSTS", hosts), \
                mock.patch.object(self.status, "uuids_for", fake_uuids):
            rows, code = self.status.uuid_coverage(str(self.hub), args)
        return {row["host"]: row for row in rows}, code

    def test_a_replica_that_has_not_caught_up_is_not_a_failure(self):
        write(self.hub / "--demo--" / f"{self.STAMP}_{self.TWO}.jsonl", b'{"type":"session"}\n')
        rows, code = self.coverage({"hub": {self.ONE, self.TWO}, "laptop": {self.ONE}})
        self.assertEqual(code, 0)
        self.assertEqual(rows["laptop"]["host_lacks"], 1)
        self.assertEqual(rows["laptop"]["hub_lacks"], 0)

    def test_a_replica_id_the_hub_lacks_fails_the_check(self):
        rows, code = self.coverage({"hub": {self.ONE}, "laptop": {self.ONE, self.TWO}})
        self.assertEqual(code, 1)
        self.assertEqual(rows["laptop"]["hub_lacks"], 1)
        self.assertEqual(rows["laptop"]["missing"], [self.TWO])

    def test_an_unreachable_host_is_unverified_not_failed(self):
        rows, code = self.coverage({"hub": {self.ONE}, "asleep": set()}, reachable={"hub"})
        self.assertEqual(code, 0)
        self.assertIn("unverified", rows["asleep"])
        self.assertEqual(rows["hub"]["ids"], 1)

    def test_ids_come_from_session_filenames_only(self):
        ids = pi_sessions_lib.session_uuids([
            f"--p--/{self.STAMP}_{self.ONE}.jsonl",
            f"--p--/{self.STAMP}_{self.ONE}.jsonl.shepherdr-abc123.json",
            f"artifacts/{self.TWO}/context/notes.md",
            f"--p--/artifacts/{self.TWO}/session.jsonl",
        ])
        self.assertEqual(ids, {self.ONE})


if __name__ == "__main__":
    unittest.main()
