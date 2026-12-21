#!/usr/bin/env python3
import hashlib
import io
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import skill_bundle as bundle


class SkillBundleTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.archive = self.root / "catalog.tar.gz"
        self.stage = self.root / "stage"

    def test_round_trip_matches_git_blobs_and_modes(self):
        self.require_local_pin()
        digest = bundle.pack(ROOT, bundle.CATALOG_COMMIT, self.archive)
        self.assertEqual(digest, bundle.pack(ROOT, bundle.CATALOG_COMMIT, self.root / "second.tar.gz"))
        bundle.restore(self.archive, digest, self.stage)
        listing = subprocess.check_output(
            ["git", "ls-tree", "-rz", bundle.CATALOG_COMMIT, "--", *bundle.CATALOGS], cwd=ROOT,
        )
        expected = {}
        for entry in listing.split(b"\0")[:-1]:
            info, name = entry.split(b"\t", 1)
            decoded_name = name.decode()
            if bundle.is_local_override(decoded_name):
                continue
            mode, kind, oid = info.split()
            self.assertEqual(kind, b"blob")
            algorithm = {40: "sha1", 64: "sha256"}[len(oid)]
            expected[decoded_name] = (mode, algorithm, oid.decode())
        files = {p.relative_to(self.stage).as_posix(): p for p in self.stage.rglob("*") if p.is_file()}
        self.assertEqual(set(files), set(expected))
        for name, path in files.items():
            mode, algorithm, oid = expected[name]
            data = path.read_bytes()
            result = hashlib.new(algorithm, f"blob {len(data)}\0".encode() + data)
            self.assertEqual(result.hexdigest(), oid, name)
            if os.name != "nt":
                self.assertEqual(path.stat().st_mode & 0o777, int(mode, 8) & 0o777, name)

    def clone_without_catalogs(self):
        checkout = self.root / "dotfiles"
        subprocess.run(["git", "clone", "--quiet", "--shared", "--no-checkout", str(ROOT), str(checkout)], check=True)
        (checkout / "skills").mkdir()
        return checkout

    def test_hydrate_fresh_clone_without_touching_index_or_local_skills(self):
        self.require_local_pin()
        checkout = self.clone_without_catalogs()
        local = checkout / "skills/local/SKILL.md"
        local.parent.mkdir()
        local.write_text("user-local override")
        bundle.hydrate(checkout)
        self.assertEqual(local.read_text(), "user-local override")
        self.assertTrue((checkout / "skills/modern-web-guidance/SKILL.md").is_file())
        self.assertTrue(list((checkout / "skills/synced").rglob("SKILL.md")))
        self.assertEqual(subprocess.check_output(["git", "ls-files", "--", "skills"], cwd=checkout), b"")

    def require_local_pin(self):
        result = subprocess.run(
            ["git", "cat-file", "-e", f"{bundle.CATALOG_COMMIT}^{{commit}}"],
            cwd=ROOT, capture_output=True,
        )
        if result.returncode:
            if subprocess.check_output(["git", "rev-parse", "--is-shallow-repository"], cwd=ROOT).strip() == b"true":
                self.skipTest("pinned snapshot requires full Git history")
            self.fail(f"pinned skill snapshot not found: {bundle.CATALOG_COMMIT}")

    @unittest.skipIf(os.name == "nt", "Unix discovery links")
    def test_unix_bootstrap_reconnects_upgrade_links_and_installs_fresh_links(self):
        self.require_local_pin()
        checkout = self.clone_without_catalogs()
        script = checkout / "scripts/skill_bundle.py"
        script.parent.mkdir()
        shutil.copyfile(ROOT / "scripts/skill_bundle.py", script)
        # Execute only the production skill-install step, not system provisioning.
        bootstrap = (ROOT / "bootstrap.sh").read_text()
        # Locate the step by its title: the ordinal shifts whenever bootstrap gains or retires a step.
        opening = re.search(r'step "[^"]*Link each catalog skill[^"]*"\n', bootstrap)
        self.assertIsNotNone(opening, "bootstrap.sh has no catalog-skill step")
        phase = bootstrap[opening.end():].split("# Keep npm credentials", 1)[0]

        def install(home):
            subprocess.run(
                ["bash", "-c", 'step() { :; }; info() { :; }; warn() { :; }; critical() { echo "$*" >&2; };\n' + phase],
                env={**os.environ, "SCRIPT_DIR": str(checkout), "HOME": str(home)}, check=True,
            )

        home = self.root / "home"
        shared = home / ".agents/skills"
        shared.mkdir(parents=True)
        (shared / "synced").symlink_to(checkout / "skills/synced", target_is_directory=True)
        override = shared / "modern-web-guidance"
        override.mkdir()
        (override / "SKILL.md").write_text("private guidance")
        self.assertFalse((shared / "synced").exists())
        install(home)
        self.assertTrue(list((shared / "synced").rglob("SKILL.md")))
        self.assertEqual((shared / "synced").readlink(), checkout / "skills/synced")
        self.assertEqual((override / "SKILL.md").read_text(), "private guidance")
        fresh = self.root / "fresh"
        install(fresh)
        self.assertTrue((fresh / ".agents/skills/modern-web-guidance/SKILL.md").is_file())
        self.assertTrue(list((fresh / ".agents/skills/synced").rglob("SKILL.md")))

    @unittest.skipUnless(os.name == "nt", "native Windows sync")
    def test_windows_sync_fresh_install_and_upgrade(self):
        self.require_local_pin()
        checkout = self.clone_without_catalogs()
        sync = checkout / "scripts/sync-agent-state.ps1"
        sync.parent.mkdir()
        shutil.copyfile(ROOT / "scripts/sync-agent-state.ps1", sync)
        shutil.copyfile(ROOT / "scripts/skill_bundle.py", sync.parent / "skill_bundle.py")
        home = self.root / "home"
        shared = home / ".agents/skills"
        agent = self.root / "agent"
        powershell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"

        def sync_catalog():
            subprocess.run(
                [str(powershell), "-NoProfile", "-NonInteractive", "-File", str(sync), "-HomeDir", str(home)],
                env={**os.environ, "PI_CODING_AGENT_DIR": str(agent)}, check=True,
            )

        def contents(root):
            return {file.relative_to(root).as_posix(): file.read_bytes() for file in root.rglob("*") if file.is_file()}

        digest = bundle.pack(ROOT, bundle.CATALOG_COMMIT, self.archive)
        bundle.restore(self.archive, digest, self.stage)
        expected = contents(self.stage / "skills")
        sync_catalog()
        self.assertEqual(contents(checkout / "skills"), expected)
        self.assertEqual(contents(shared), expected)
        # A stale managed copy is refreshed, but an independent user skill and
        # an extra user file inside the synced vendor tree are not pruned.
        (shared / "modern-web-guidance/SKILL.md").write_text("stale managed copy")
        overrides = {"my-local-skill/SKILL.md": b"local skill", "synced/user-note.md": b"keep me"}
        for name, data in overrides.items():
            path = shared / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        sync_catalog()
        self.assertEqual(contents(shared), expected | overrides)

    def test_hydrate_fills_partial_upgrade_and_keeps_untracked_files(self):
        self.require_local_pin()
        checkout = self.clone_without_catalogs()
        marker = checkout / "skills/synced/local.md"
        marker.parent.mkdir()
        marker.write_text("keep me")
        bundle.hydrate(checkout)
        self.assertEqual(marker.read_text(), "keep me")
        self.assertTrue(list((checkout / "skills/synced").rglob("SKILL.md")))
        self.assertTrue((checkout / "skills/modern-web-guidance/SKILL.md").is_file())
        bundle.hydrate(checkout)  # Identical installed files are a no-op.

    def test_hydrate_refuses_conflicting_files_before_writing_either_catalog(self):
        self.require_local_pin()
        checkout = self.clone_without_catalogs()
        existing = checkout / "skills/modern-web-guidance"
        existing.mkdir()
        marker = existing / "SKILL.md"
        marker.write_text("local content")
        with self.assertRaisesRegex(FileExistsError, "differs from the pinned catalog"):
            bundle.hydrate(checkout)
        self.assertEqual(list(existing.iterdir()), [marker])
        self.assertEqual(marker.read_text(), "local content")
        self.assertFalse((checkout / "skills/synced").exists())

    def test_wrong_digest_does_not_create_destination(self):
        self.archive.write_bytes(b"not the pinned bundle")
        with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
            bundle.restore(self.archive, "0" * 64, self.stage)
        self.assertFalse(self.stage.exists())

    def test_existing_destination_is_untouched(self):
        self.require_local_pin()
        digest = bundle.pack(ROOT, bundle.CATALOG_COMMIT, self.archive)
        self.stage.mkdir()
        marker = self.stage / "my-skill"
        marker.write_text("keep me")
        with self.assertRaises(FileExistsError):
            bundle.restore(self.archive, digest, self.stage)
        self.assertEqual(list(self.stage.iterdir()), [marker])
        self.assertEqual(marker.read_text(), "keep me")

    def test_unexpected_archive_entries_are_rejected_before_staging(self):
        modern, synced = bundle.CATALOGS
        base = [
            ("skills", tarfile.DIRTYPE), (modern, tarfile.DIRTYPE),
            (f"{modern}/SKILL.md", tarfile.REGTYPE), (synced, tarfile.DIRTYPE),
            (f"{synced}/vendor", tarfile.DIRTYPE),
            (f"{synced}/vendor/SKILL.md", tarfile.REGTYPE),
        ]
        for name, kind in (
            ("skills/local/SKILL.md", tarfile.REGTYPE),
            (f"{modern}/../escape", tarfile.REGTYPE),
            (f"{modern}/..\\escape", tarfile.REGTYPE),
            (f"{modern}/NUL.py", tarfile.REGTYPE),
            (f"{modern}/skill.md", tarfile.REGTYPE),
            (f"{modern}/missing/file", tarfile.REGTYPE),
            (f"{modern}/link", tarfile.SYMTYPE),
        ):
            with self.subTest(name=name):
                data = io.BytesIO()
                with tarfile.open(fileobj=data, mode="w:gz") as archive:
                    for entry, entry_type in [*base, (name, kind)]:
                        info = tarfile.TarInfo(entry)
                        info.type = entry_type
                        archive.addfile(info)
                self.archive.write_bytes(data.getvalue())
                digest = hashlib.sha256(data.getvalue()).hexdigest()
                with self.assertRaises(ValueError):
                    bundle.restore(self.archive, digest, self.stage)
                self.assertFalse(self.stage.exists())


if __name__ == "__main__":
    unittest.main()
