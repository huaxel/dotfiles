#!/usr/bin/env python3
"""Exercise Pi session sync conflict handling and legacy symlink exposure."""
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import pi_sessions_lib  # noqa: E402 - resolved through the path above
SYNC = ROOT / "scripts/pi-sessions-sync.py"
LINK = ROOT / "scripts/pi-sessions-link-legacy.py"
STATUS = ROOT / "scripts/pi-sessions-status.py"
SYNC_ALL = ROOT / "scripts/pi-sessions-sync-all.py"


def write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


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
            ["python3", str(SYNC), "--local", str(self.local), "--hub", str(self.hub),
             "--host-label", "testhost", *extra],
            text=True, capture_output=True, check=False, env=env or self.env,
        )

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
        result = self.sync("--case-insensitive-local")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("pull=0 push=0", result.stdout)
        self.assertFalse((self.hub / "-projects-demo").exists())

        # Remote appends: pull into the existing local spelling.
        write(hub_file, b"same\nextra\n")
        result = self.sync("--case-insensitive-local")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(local_file.read_bytes(), b"same\nextra\n")
        self.assertFalse((self.local / "-Projects-demo").exists())

        # Local appends: push to the existing hub spelling without duplicating.
        write(local_file, b"same\nextra\nlocal\n")
        result = self.sync("--case-insensitive-local")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(hub_file.read_bytes(), b"same\nextra\nlocal\n")
        self.assertFalse((self.hub / "-projects-demo").exists())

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
        fake_ssh.chmod(0o755)
        env = dict(self.env, PATH=f"{fakebin}:{os.environ['PATH']}")
        result = subprocess.run(
            ["python3", str(SYNC), "--local", str(self.local), "--hub", f"fakehost:{self.hub}",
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
            ["python3", str(LINK), "--root", str(self.root), *extra],
            text=True, capture_output=True, check=False,
        )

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
            ["python3", str(SYNC), "--local", str(self.local), "--hub", str(self.hub),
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

    def test_stale_lock_is_broken_and_the_run_proceeds(self):
        write(self.local / "a.jsonl", b"local a\n")
        lock = self.hold_lock(age_seconds=7200)

        result = self.sync("--lock-timeout", "60")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("broke a stale hub lock", result.stderr)
        self.assertEqual((self.hub / "a.jsonl").read_bytes(), b"local a\n")
        self.assertFalse(lock.exists())

    def test_break_lock_overrides_a_live_lock(self):
        write(self.local / "a.jsonl", b"local a\n")
        self.hold_lock()

        result = self.sync("--break-lock")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.hub / "a.jsonl").read_bytes(), b"local a\n")
        self.assertFalse((self.hub / self.LOCK).exists())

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


    def test_sigterm_releases_the_hub_lock(self):
        write(self.local / "a.jsonl", b"local a\n")
        fakebin = self.base / "bin"
        fakebin.mkdir()
        slow_rsync = fakebin / "rsync"
        slow_rsync.write_text("#!/bin/sh\nsleep 30\n")
        slow_rsync.chmod(0o755)
        env = dict(self.env, PATH=f"{fakebin}:{os.environ['PATH']}")

        proc = subprocess.Popen(
            ["python3", str(SYNC), "--local", str(self.local), "--hub", str(self.hub),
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


    def test_rsync_failure_releases_the_hub_lock(self):
        write(self.local / "a.jsonl", b"local a\n")
        fakebin = self.base / "bin"
        fakebin.mkdir()
        broken_rsync = fakebin / "rsync"
        broken_rsync.write_text("#!/bin/sh\necho 'rsync: connection unexpectedly closed' >&2\nexit 12\n")
        broken_rsync.chmod(0o755)
        env = dict(self.env, PATH=f"{fakebin}:{os.environ['PATH']}")

        result = self.sync_in(env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rsync failed", result.stderr)
        self.assertFalse((self.hub / self.LOCK).exists(), "a failed transfer must not keep the lock")

    def sync_in(self, env):
        return subprocess.run(
            ["python3", str(SYNC), "--local", str(self.local), "--hub", str(self.hub),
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
        os.symlink("--projects-demo--/s.jsonl", self.root / "linked.jsonl")

    def run_status(self, *extra):
        env = dict(os.environ, PI_CODING_AGENT_SESSION_DIR=str(self.root),
                   PI_SESSION_FILE=str(self.root / "none.jsonl"))
        return subprocess.run(
            ["python3", str(STATUS), "--no-rex", "--only", "framearch", *extra],
            text=True, capture_output=True, check=False, env=env,
        )

    def test_reports_local_counts_as_json(self):
        result = self.run_status("--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        host = report["hosts"][0]
        self.assertEqual(host["host"], "framearch")
        self.assertEqual(host["files"], "2")
        self.assertEqual(host["links"], "1")
        self.assertEqual(host["broken"], "0")
        self.assertRegex(host["size"], r"^\d+[KMGT]$")
        self.assertEqual(host["pending"], "hub (canonical)")

    def test_prints_a_table_without_json(self):
        result = self.run_status()
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertTrue(lines[0].startswith("hub:"))
        self.assertIn("host", lines[1])
        row = next(line for line in lines if line.startswith("framearch"))
        self.assertIn("hub (canonical)", row)

class PiSessionFleetTests(unittest.TestCase):
    def run_fleet(self, *extra, env=None):
        return subprocess.run(
            ["python3", str(SYNC_ALL), "--hub", str(ROOT / "pi/agent/sessions"), *extra],
            text=True, capture_output=True, check=False, env=env,
        )

    def test_unknown_host_is_rejected(self):
        result = self.run_fleet("--only", "nosuchhost", "--dry-run")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unknown host", result.stderr)


    def test_missing_local_hub_is_rejected(self):
        result = subprocess.run(
            ["python3", str(SYNC_ALL), "--hub", str(ROOT / "does-not-exist"), "--dry-run"],
            text=True, capture_output=True, check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("local hub not found", result.stderr)

    def test_dry_run_describes_work_without_running_tools(self):
        # A stripped PATH proves the plan needs neither ssh nor rex.
        env = dict(os.environ, PATH="/usr/bin:/bin")
        result = self.run_fleet("--dry-run", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("would merge over ssh", result.stdout)
        self.assertIn("would stage with rex", result.stdout)
        self.assertIn("would relink legacy sessions", result.stdout)
        self.assertIn("hosts ok", result.stdout)

class LibScratchTests(unittest.TestCase):
    def test_scratch_dir_is_removed_even_when_the_probe_fails(self):
        holder = {}
        with self.assertRaises(RuntimeError):
            with pi_sessions_lib.scratch_dir("pi-test-") as path:
                holder["path"] = path
                raise RuntimeError("boom")
        self.assertFalse(holder["path"].exists())

    def test_pending_line_handles_plan_and_error_output(self):
        plan = pi_sessions_lib.pending_line(
            "Pi sessions sync: pull=2 push=0 conflicts=1 skipped_active=0\n")
        self.assertEqual(plan, "pull=2 push=0 conflicts=1")
        error = pi_sessions_lib.pending_line("done\nssh: Could not resolve hostname x\nDONE\n")
        self.assertEqual(error, "no plan: ssh: Could not resolve hostname x")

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


if __name__ == "__main__":
    unittest.main()
