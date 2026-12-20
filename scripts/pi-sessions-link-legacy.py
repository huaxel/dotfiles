#!/usr/bin/env python3
"""Expose legacy per-cwd Pi sessions in a flat session directory with symlinks.

Pi 1.10 with PI_CODING_AGENT_SESSION_DIR lists only direct children of that
directory, while older sessions live under --<cwd>--/<timestamp>_<uuid>.jsonl.
This script creates relative symlinks in the flat root so those sessions appear
in /resume again. Originals stay in place, parentSession paths keep working,
and nothing is moved or deleted. Colliding basenames are reported and skipped.

Dry-run by default; pass --apply to create links.
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import sys

SESSION_NAME = re.compile(
    r"^20\d{2}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}(?:-\d{3})?Z_[0-9A-Za-z-]+\.jsonl$"
)


def looks_like_session(path: Path) -> bool:
    try:
        with path.open("rb") as handle:
            head = handle.read(256)
    except OSError:
        return False
    return head.startswith(b'{"type":"session"')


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

    linked = already = existing = collisions = 0
    for name, paths in sorted(candidates.items()):
        if len(paths) > 1:
            collisions += 1
            print(f"collision, skipped: {name} -> {', '.join(str(path.relative_to(root)) for path in paths)}")
            continue
        source = paths[0]
        link_path = root / name
        relative_target = os.path.join(source.parent.name, source.name)
        if link_path.is_symlink():
            current = os.readlink(link_path)
            if current == relative_target:
                already += 1
                continue
            print(f"existing symlink elsewhere, skipped: {name} -> {current}")
            existing += 1
            continue
        if link_path.exists():
            existing += 1
            continue
        if args.apply:
            os.symlink(relative_target, link_path)
        linked += 1

    action = "linked" if args.apply else "would link"
    print(
        f"Legacy Pi sessions: {action}={linked} already_linked={already} "
        f"existing={existing} collisions={collisions}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
