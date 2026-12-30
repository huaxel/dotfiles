#!/usr/bin/env python3
"""Refresh one fleet ciphertext from its deployed file. Never stage or commit it."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile


SOURCES = {
    "environment.d": ".config/environment.d/99-environment.conf",
    "llama-webui-config.json": ".config/llama.cpp/webui-config.json",
    "pi-quota-sessions.json": "dotfiles/pi/agent/quota-sessions.json",
}


def assignments(data):
    names, active = set(), {}
    for line in data.splitlines():
        match = re.fullmatch(rb"(?:(#)\s*)?([A-Za-z_][A-Za-z_0-9]*)=(.*)", line.lstrip())
        if match:
            comment, key, value = match.groups()
            key = key.decode("ascii")
            names.add(key)
            if not comment:
                active[key] = value
    return names, active


def check_env_change(old, new, allow_drop):
    before, active = assignments(old)
    after, live = assignments(new)
    removed = before - after
    disabled = (active.keys() - live.keys()) & after
    for label, keys in (
        ("removed", removed), ("commented", disabled), ("added", after - before),
        ("re-enabled", (live.keys() - active.keys()) & before),
        ("changed", {k for k in active.keys() & live.keys() if active[k] != live[k]}),
    ):
        if keys:
            print(f"{label}: {', '.join(sorted(keys))}")
    if (removed or disabled) and not allow_drop:
        raise SystemExit("Refusing fleet key removal or deactivation. Use --allow-key-drop if intentional.")


def source_path(name: str) -> Path:
    if name == "pi-quota-sessions.json":
        agent_dir = os.environ.get("PI_CODING_AGENT_DIR", "").strip()
        if agent_dir:
            return Path(agent_dir) / "quota-sessions.json"
    return home() / SOURCES[name]


def home() -> Path:
    """Resolve the home directory the way the shell does.

    Path.home() ignores $HOME on Windows (it reads USERPROFILE first), so a
    caller that relocates home for a fixture or a service account would still
    read the real profile. $HOME is authoritative wherever it is set.
    """
    return Path(os.environ["HOME"]) if os.environ.get("HOME") else Path.home()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", choices=SOURCES)
    parser.add_argument("--allow-key-drop", action="store_true", help="allow removing or disabling environment.d keys")
    args = parser.parse_args()
    os.chdir(Path(__file__).resolve().parents[1])
    dest = Path("secrets", args.name + ".enc")
    if dest.is_symlink() or not dest.is_file():
        raise SystemExit(f"Expected an existing regular ciphertext: {dest}")
    # Match check-secrets on hosts where SOPS doesn't discover this path.
    key_file = home() / ".config/sops/age/keys.txt"
    if key_file.is_file():
        os.environ.setdefault("SOPS_AGE_KEY_FILE", str(key_file))
    original = dest.read_bytes()
    old = subprocess.check_output(["sops", "--decrypt", "--input-type", "binary", str(dest)])
    new = source_path(args.name).read_bytes()
    if old == new:
        print(f"Unchanged: {dest}")
        return

    def require_clean_target():
        if (dest.read_bytes() != original or
                subprocess.check_output(["git", "status", "--porcelain", "--", str(dest)])):
            raise SystemExit(f"Refusing to overwrite pending edits to {dest}")

    require_clean_target()
    if args.name == "environment.d":
        check_env_change(old, new, args.allow_key_drop)
    # Encrypt exactly the bytes compared, without putting plaintext in the repo.
    encrypted = subprocess.check_output([
        "sops", "--config", ".sops.yaml", "encrypt", "--input-type", "binary", "--output-type", "binary",
        "--filename-override", dest.as_posix(),
    ], input=new)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        pending = Path(tmp, dest.name)
        pending.write_bytes(encrypted)
        require_clean_target()
        os.replace(pending, dest)
    print(f"Updated {dest} (not staged).")


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError) as exc:
        raise SystemExit(str(exc)) from None
