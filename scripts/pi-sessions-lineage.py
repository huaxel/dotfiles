#!/usr/bin/env python3
"""Make stored parentSession paths resolve again, without editing any session.

Pi joins the /resume tree by comparing absolute paths: a session names its
parent in the header, and the tree only nests it when that exact path is one of
the listed sessions. A session written before the tree moved to
~/dotfiles/pi/agent/sessions therefore names a path under ~/.pi/agent/sessions
that no longer holds the file, so it shows up as a root instead of a child.

This script finds those broken references and, where the parent file is present
somewhere in the tree, recreates the missing path as a symlink to it. Session
files are never modified: the header keeps the path it was written with, and the
fix is a link that `rm` undoes.

Only paths inside the home directory are created. A session written on macOS
names /Users/... and one written on Windows names a drive path; creating those
on Linux would need write access to / and would be a lie about the host, so they
are reported as unreachable instead. A parent that no longer exists anywhere is
reported as absent.

Dry-run by default; pass --apply to create links.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import sys

SESSION_ID = re.compile(r"([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jsonl$")


def parent_of(path: Path) -> str | None:
    """The parentSession recorded in a session header, if any."""
    try:
        with path.open("rb") as handle:
            first = handle.readline(1 << 16)
        header = json.loads(first)
    except (OSError, ValueError):
        return None
    parent = header.get("parentSession")
    return parent if isinstance(parent, str) and parent else None


def header_id(path: Path) -> str | None:
    try:
        with path.open("rb") as handle:
            return json.loads(handle.readline(1 << 16)).get("id")
    except (OSError, ValueError):
        return None


def tree_sessions(root: Path) -> list[Path]:
    found = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = sorted(name for name in dirnames if not name.startswith("."))
        for name in sorted(filenames):
            if not name.endswith(".jsonl"):
                continue
            path = Path(dirpath) / name
            if path.is_file() and not path.is_symlink():
                found.append(path)
    return found


def plan(root: Path, home: Path) -> dict:
    """Classify every parent reference in the tree."""
    sessions = tree_sessions(root)
    by_name: dict[str, list[Path]] = {}
    for path in sessions:
        by_name.setdefault(path.name, []).append(path)

    resolvable: dict[str, Path] = {}
    unreachable: dict[str, int] = {}
    absent: dict[str, int] = {}
    ambiguous: dict[str, int] = {}
    for path in sessions:
        parent = parent_of(path)
        if parent is None or parent in resolvable or parent in unreachable \
                or parent in absent or parent in ambiguous:
            continue
        if os.path.exists(parent):
            continue
        candidates = by_name.get(os.path.basename(parent), [])
        if not candidates:
            absent[parent] = absent.get(parent, 0) + 1
            continue
        # Path.is_relative_to is lexical, so "$HOME/../../tmp/x" would pass it
        # while the kernel resolves it outside the home. Compare resolved paths.
        if not Path(parent).resolve(strict=False).is_relative_to(home):
            unreachable[parent] = unreachable.get(parent, 0) + 1
            continue
        # A filename can name two different sessions when a cwd was renamed or a
        # session was copied, so the link is only made when the header id agrees
        # with the id in the filename the parent path names.
        match = SESSION_ID.search(parent)
        wanted = match.group(1) if match else None
        exact = candidates if wanted is None else [c for c in candidates
                                                   if header_id(c) == wanted]
        if len(exact) != 1:
            ambiguous[parent] = ambiguous.get(parent, 0) + 1
            continue
        resolvable[parent] = exact[0]
    return {
        "root": str(root),
        "home": str(home),
        "sessions": len(sessions),
        "resolvable": resolvable,
        "unreachable": sorted(unreachable),
        "absent": sorted(absent),
        "ambiguous": sorted(ambiguous),
    }


def count_references(root: Path, wanted: set[str]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for path in tree_sessions(root):
        parent = parent_of(path)
        if parent in wanted:
            counts[parent] = counts.get(parent, 0) + 1
    return counts


def link(parent: str, target: Path) -> str:
    """Create the missing absolute path as a relative symlink to the file."""
    destination = Path(parent)
    if destination.is_symlink() and not destination.exists():
        # A link left pointing at a file that has since moved is the same defect
        # the run is here to repair; keeping it would report success forever.
        destination.unlink()
    if destination.exists() or destination.is_symlink():
        return "kept"
    destination.parent.mkdir(parents=True, exist_ok=True)
    # Resolve the destination's parent before computing a relative link: on macOS
    # /var is a symlink to /private/var, so mixing a resolved target with an
    # unresolved destination makes the link climb through /private twice.
    os.symlink(os.path.relpath(target, destination.parent.resolve()), destination)
    return "linked"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    default_root = os.environ.get("PI_CODING_AGENT_SESSION_DIR",
                                  os.path.expanduser("~/dotfiles/pi/agent/sessions"))
    parser.add_argument("--root", default=default_root, help=f"session tree (default: {default_root})")
    parser.add_argument("--home", default=os.path.expanduser("~"),
                        help="only create links below this directory (default: $HOME)")
    parser.add_argument("--apply", action="store_true", help="create the links instead of listing them")
    parser.add_argument("--json", action="store_true", help="print the plan as JSON")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    home = Path(args.home).resolve()
    if not root.is_dir():
        raise SystemExit(f"session tree not found: {root}")

    result = plan(root, home)
    references = count_references(root, set(result["resolvable"]) | set(result["unreachable"])
                                  | set(result["absent"]) | set(result["ambiguous"]))

    changes = []
    if args.apply:
        for parent, target in sorted(result["resolvable"].items()):
            changes.append((parent, link(parent, target)))

    if args.json:
        payload = {
            "root": result["root"],
            "sessions": result["sessions"],
            "resolvable": {p: {"target": str(t), "references": references.get(p, 0)}
                           for p, t in sorted(result["resolvable"].items())},
            "unreachable": [{"path": p, "references": references.get(p, 0)}
                            for p in result["unreachable"]],
            "absent": [{"path": p, "references": references.get(p, 0)} for p in result["absent"]],
            "ambiguous": [{"path": p, "references": references.get(p, 0)}
                          for p in result["ambiguous"]],
            "applied": changes,
        }
        print(json.dumps(payload, indent=2))
        return 0

    total_references = sum(references.values())
    fixable = sum(references.get(p, 0) for p in result["resolvable"])
    print(f"lineage: {result['sessions']} sessions, {total_references} parent reference(s) that do not resolve")
    print(f"  fixable here  {fixable:5} reference(s) to {len(result['resolvable'])} parent path(s)")
    if result["unreachable"]:
        other = sum(references.get(p, 0) for p in result["unreachable"])
        print(f"  unreachable   {other:5} reference(s) to {len(result['unreachable'])} path(s) "
              f"outside {home} (another OS's home)")
    if result["absent"]:
        gone = sum(references.get(p, 0) for p in result["absent"])
        print(f"  absent        {gone:5} reference(s) to {len(result['absent'])} parent file(s) "
              f"this tree does not hold")
    if result["ambiguous"]:
        unsure = sum(references.get(p, 0) for p in result["ambiguous"])
        print(f"  ambiguous     {unsure:5} reference(s) to {len(result['ambiguous'])} path(s) "
              f"whose name matches more than one session")

    if not args.apply:
        for parent in sorted(result["resolvable"])[:10]:
            print(f"    would link {parent}")
        if len(result["resolvable"]) > 10:
            print(f"    ... and {len(result['resolvable']) - 10} more")
        print("dry run: pass --apply to create the links")
        return 0

    created = sum(1 for _, outcome in changes if outcome == "linked")
    kept = sum(1 for _, outcome in changes if outcome == "kept")
    print(f"linked {created} path(s), {kept} already present")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
