#!/usr/bin/env python3
"""Exercise both guest cleanup paths with a closed PATH of command stubs."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "compact-wsl.sh"


class CleanupScope(unittest.TestCase):
    def run_cleanup(self, *args):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            home = root / "home"
            for name in (".codex/cache", ".claude/cache", ".cargo/registry", "atom-data"):
                (home / name).mkdir(parents=True)
            codex_extra = home / ".codex/extra.cache"
            codex_extra.touch()
            stubs = root / "commands"
            stubs.mkdir()
            for name in ("awk", "tail"):
                executable = shutil.which(name)
                if os.name == "nt":
                    # Git Bash's /usr/bin is stable; shims avoid privileged symlinks
                    # and keep DLL resolution in the original executable directory.
                    (stubs / name).write_text(f'#!/usr/bin/bash\nexec /usr/bin/{name} "$@"\n')
                else:
                    (stubs / name).symlink_to(executable)
            commands = {
                "id": "echo 1000", "grep": "exit 1", "df": "echo /dev/fake 1 1 1 1% /",
                "du": "echo 1K", "docker": 'echo "Server Version"',
                "pacman": "printf '%s\\n' orphan-one orphan-two",
            }
            for name in ("sudo", "rm", "npm", "pip3", "uv", "cargo", "journalctl", "nix-collect-garbage"):
                commands[name] = f'''printf '%s\\n' "{name} $*" >> "$LOG"'''
            for name, body in commands.items():
                stub = stubs / name
                bash = "/usr/bin/bash" if os.name == "nt" else shutil.which("bash")
                stub.write_text(f"#!{bash}\n{body}\n")
                stub.chmod(0o755)
            log = root / "commands.log"
            def shell_path(path):
                if os.name == "nt":
                    return subprocess.check_output(["cygpath", "-u", str(path)], text=True).strip()
                return str(path)

            result = subprocess.run(
                [shutil.which("bash"), "-s", "--", *args], input=SCRIPT.read_text(),
                text=True, capture_output=True,
                env={"PATH": shell_path(stubs), "HOME": shell_path(home), "USER": "fixture", "LOG": shell_path(log),
                     "PURGE_ATOM_DATA": "true", "ALLOW_UNSAFE_SPARSE": "true"},
            )
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
            return [line.replace(shell_path(home), "~") for line in log.read_text().splitlines()], result.stdout

    def test_windows_only_runs_existing_cleanup_scope(self):
        commands, output = self.run_cleanup("--windows-cleanup-only", "--purge-atom")
        self.assertEqual(commands, [
            "sudo pacman -Sc --noconfirm", "sudo pacman -Rns --noconfirm orphan-one orphan-two",
            "npm cache clean --force", "pip3 cache purge", "rm -rf ~/.codex/cache",
            "sudo journalctl --vacuum-time=7d", "sudo fstrim -v /",
        ])
        self.assertNotIn("VHDX compaction", output)

    def test_direct_entry_keeps_full_cleanup_scope(self):
        commands, _ = self.run_cleanup("--purge-atom")
        for command in (
            "sudo nix-collect-garbage", "uv cache prune", "rm -rf ~/.codex/cache ~/.codex/extra.cache",
            "rm -rf ~/.claude/cache", "rm -rf ~/atom-data", "sudo fstrim -v /mnt/wslg",
        ):
            self.assertIn(command, commands)


if __name__ == "__main__":
    unittest.main()
