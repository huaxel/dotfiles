#!/usr/bin/env python3
"""Expose legacy per-cwd Pi sessions in a flat session directory with symlinks.

Pi 1.10 with PI_CODING_AGENT_SESSION_DIR lists only direct children of that
directory, while older sessions live under --<cwd>--/<timestamp>_<uuid>.jsonl.
This script creates relative symlinks in the flat root so those sessions appear
in /resume again. Originals stay in place, parentSession paths keep working,
and nothing is moved or deleted.

Two legacy sessions can share a filename while being different sessions (their
header ids differ, which happened when a cwd was renamed or a session was
copied). The flat name can only point at one of them, so the one whose filename
carries its own header id keeps the name and the others are linked under
<timestamp>_<header-id>.jsonl. Only candidates with the same header id are true
duplicates and are reported without a second link.

Dry-run by default; pass --apply to create links.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import sys

SESSION_NAME = re.compile(
    r"^20\d{2}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}(?:-\d{3})?Z_[0-9A-Za-z-]+\.jsonl$"
)
TIMESTAMP_PREFIX = re.compile(r"^(20\d{2}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}(?:-\d{3})?Z)")


def looks_like_session(path: Path) -> bool:
    try:
        with path.open("rb") as handle:
            head = handle.read(256)
    except OSError:
        return False
    return head.startswith(b'{"type":"session"')


def session_id(path: Path) -> str:
    try:
        with path.open("rb") as handle:
            header = json.loads(handle.readline(65536))
    except (OSError, ValueError):
        return ""
    if not isinstance(header, dict):
        return ""
    value = header.get("id")
    return value if isinstance(value, str) else ""


def alternate_name(path: Path, header_id: str) -> str:
    """Name a colliding legacy session after its own header id."""
    match = TIMESTAMP_PREFIX.match(path.name)
    prefix = match.group(1) if match else path.stem
    return f"{prefix}_{header_id}.jsonl"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--root",
        default=os.environ.get("PI_CODING_AGENT_SESSION_DIR", "~/dotfiles/pi/agent/sessions"),
        help="flat session directory (default: PI_CODING_AGENT_SESSION_DIR or ~/dotfiles/pi/agent/sessions)",
    )
    parser.add_argument("--apply", action="store_true", help="create symlinks (default: report only)")
    args = parser.parse_args(argv)

    root = Path(os.path.expanduser(args.root)).resolve()
    if not root.is_dir():
        raise SystemExit(f"session directory not found: {root}")

    candidates: dict[str, list[Path]] = {}
    for entry in sorted(root.iterdir(), key=lambda item: item.name):
        if not entry.is_dir() or entry.is_symlink() or entry.name.startswith("."):
            continue
        try:
            children = sorted(entry.iterdir(), key=lambda item: item.name)
        except OSError:
            continue
        for child in children:
            if child.is_symlink() or not child.is_file():
                continue
            if not SESSION_NAME.match(child.name):
                continue
            if not looks_like_session(child):
                continue
            candidates.setdefault(child.name, []).append(child)

    counts = {"linked": 0, "already": 0, "existing": 0, "renamed": 0, "duplicate": 0}

    def ensure_link(name: str, source: Path) -> None:
        link_path = root / name
        relative_target = os.path.join(source.parent.name, source.name)
        if link_path.is_symlink():
            current = os.readlink(link_path)
            if current == relative_target:
                counts["already"] += 1
                return
            print(f"existing symlink elsewhere, skipped: {name} -> {current}")
            counts["existing"] += 1
            return
        if link_path.exists():
            counts["existing"] += 1
            return
        if args.apply:
            os.symlink(relative_target, link_path)
        counts["linked"] += 1

    for name, paths in sorted(candidates.items()):
        if len(paths) == 1:
            ensure_link(name, paths[0])
            continue
        identified = [(path, session_id(path)) for path in paths]
        canonical = [path for path, header_id in identified if header_id and header_id in path.name]
        primary = canonical[0] if canonical else paths[0]
        ensure_link(name, primary)
        for path, header_id in identified:
            if path == primary:
                continue
            if not header_id:
                print(f"collision without a header id, skipped: {path.relative_to(root)}")
                counts["duplicate"] += 1
                continue
            if header_id in primary.name:
                print(f"duplicate of {primary.relative_to(root)}, skipped: {path.relative_to(root)}")
                counts["duplicate"] += 1
                continue
            renamed = alternate_name(path, header_id)
            print(f"collision, linked as {renamed}: {path.relative_to(root)}")
            ensure_link(renamed, path)
            counts["renamed"] += 1

    action = "linked" if args.apply else "would link"
    print(
        f"Legacy Pi sessions: {action}={counts['linked']} already_linked={counts['already']} "
        f"existing={counts['existing']} collisions_relinked={counts['renamed']} "
        f"duplicates_skipped={counts['duplicate']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
