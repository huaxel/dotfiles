#!/usr/bin/env python3
"""Exercise Pi session sync conflict handling and legacy symlink exposure."""
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SYNC = ROOT / "scripts/pi-sessions-sync.py"
LINK = ROOT / "scripts/pi-sessions-link-legacy.py"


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


if __name__ == "__main__":
    unittest.main()
