#!/usr/bin/env python3
"""Checks for the flake input summary used by `just nix-update`."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "flake-lock-diff.py"


def make_lock(inputs: dict[str, dict]) -> dict:
    nodes = {"root": {"inputs": {name: f"node-{name}" for name in inputs}}}
    for name, locked in inputs.items():
        nodes[f"node-{name}"] = {"locked": locked}
    return {"version": 7, "root": "root", "nodes": nodes}


def run(before: dict[str, dict], after: dict[str, dict]) -> str:
    with tempfile.TemporaryDirectory() as temp_dir:
        old_path = Path(temp_dir) / "before.lock"
        new_path = Path(temp_dir) / "after.lock"
        old_path.write_text(json.dumps(make_lock(before)), encoding="utf-8")
        new_path.write_text(json.dumps(make_lock(after)), encoding="utf-8")
        result = subprocess.run(
            [sys.executable, str(SCRIPT), str(old_path), str(new_path)],
            capture_output=True,
            text=True,
            check=False,
        )
        assert result.returncode == 0, result.stderr
        return result.stdout


def github(rev: str, day: int) -> dict:
    return {
        "type": "github",
        "owner": "NixOS",
        "repo": "nixpkgs",
        "rev": rev,
        "lastModified": day,
    }


def main() -> None:
    old_rev = "a" * 40
    new_rev = "b" * 40
    old = github(old_rev, 1767225600)  # 2026-01-01 UTC
    new = github(new_rev, 1767312000)  # 2026-01-02 UTC

    output = run({"nixpkgs": old}, {"nixpkgs": new})
    assert "aaaaaaaaaaaa (2026-01-01) → bbbbbbbbbbbb (2026-01-02)" in output, output
    assert (
        f"https://github.com/NixOS/nixpkgs/compare/{old_rev}...{new_rev}" in output
    ), output

    assert run({"nixpkgs": old}, {"nixpkgs": old}) == "  no flake inputs changed\n"

    added = run(
        {"nixpkgs": old},
        {
            "nixpkgs": old,
            "rex": {"type": "tarball", "narHash": "sha256-" + "c" * 43},
        },
    )
    assert "+ rex" in added and "sha256-ccccc" in added, added

    removed = run(
        {
            "nixpkgs": old,
            "rex": {"type": "tarball", "narHash": "sha256-" + "c" * 43},
        },
        {"nixpkgs": old},
    )
    assert "- rex" in removed and "sha256-ccccc" in removed, removed

    print("Flake lock diff checks passed")


if __name__ == "__main__":
    main()
