#!/usr/bin/env python3
"""Turn `nix store diff-closures` output into a package-manager-like summary."""

from __future__ import annotations

import re
import sys

ANSI = re.compile(r"\x1b\[[0-9;]*m")


def classify(line: str) -> tuple[str, str] | None:
    line = ANSI.sub("", line).strip()
    if not line or ":" not in line:
        return None
    name, rest = line.split(":", 1)
    name = name.strip()
    rest = rest.strip()
    if not name or not rest:
        return None
    if "→" in rest:
        left, right = (part.strip() for part in rest.split("→", 1))
        if left == "∅":
            return "added", line
        if right == "∅" or right.startswith("∅,"):
            return "removed", line
        return "version", line
    return "size", line


def main() -> int:
    sections: dict[str, list[str]] = {
        "version": [],
        "added": [],
        "removed": [],
        "size": [],
    }
    for line in sys.stdin:
        entry = classify(line)
        if entry is not None:
            section, text = entry
            sections[section].append(text)

    total = sum(len(lines) for lines in sections.values())
    if total == 0:
        print("  No package version or closure-size changes.")
        return 0

    titles = {
        "version": "Version changes",
        "added": "Added",
        "removed": "Removed",
        "size": "Size-only changes (dependencies changed, same package version)",
    }
    for key in ("version", "added", "removed", "size"):
        lines = sections[key]
        if not lines:
            continue
        print(f"  {titles[key]} ({len(lines)}):")
        for line in lines:
            print(f"    {line}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
