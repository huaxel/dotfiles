#!/usr/bin/env python3
"""Summarize top-level flake input changes between two flake.lock snapshots.

Prints one line per changed input with its old/new revision and date, plus a
GitHub compare link when both sides point at the same GitHub repository.
"""

from __future__ import annotations

import datetime as dt
import json
import sys
from pathlib import Path


def top_level_inputs(lock: dict) -> dict[str, dict]:
    nodes = lock.get("nodes", {})
    root = nodes.get("root", {})
    inputs: dict[str, dict] = {}
    for name, ref in root.get("inputs", {}).items():
        if not isinstance(ref, str):
            continue
        locked = nodes.get(ref, {}).get("locked")
        if isinstance(locked, dict):
            inputs[name] = locked
    return inputs


def identity(locked: dict) -> str:
    parts = [str(locked[key]) for key in ("rev", "narHash", "url") if locked.get(key)]
    return "\n".join(parts) if parts else json.dumps(locked, sort_keys=True)


def short_id(locked: dict) -> str:
    rev = locked.get("rev")
    if rev:
        return str(rev)[:12]
    nar_hash = locked.get("narHash")
    if nar_hash:
        return str(nar_hash)[:12]
    url = str(locked.get("url", ""))
    return url.rsplit("/", 1)[-1] or "?"


def stamp(locked: dict) -> str:
    ts = locked.get("lastModified")
    if not isinstance(ts, (int, float)):
        return ""
    day = dt.datetime.fromtimestamp(ts, dt.timezone.utc).strftime("%Y-%m-%d")
    return f" ({day})"


def compare_url(old: dict, new: dict) -> str | None:
    if old.get("type") != "github" or new.get("type") != "github":
        return None
    for key in ("owner", "repo"):
        if not old.get(key) or old.get(key) != new.get(key):
            return None
    if not old.get("rev") or not new.get("rev"):
        return None
    owner, repo = new["owner"], new["repo"]
    return f"https://github.com/{owner}/{repo}/compare/{old['rev']}...{new['rev']}"


def render(before: dict, after: dict) -> str:
    old_inputs = top_level_inputs(before)
    new_inputs = top_level_inputs(after)
    changes = []
    for name in sorted(set(old_inputs) | set(new_inputs)):
        old = old_inputs.get(name)
        new = new_inputs.get(name)
        if old is None or new is None or identity(old) != identity(new):
            changes.append((name, old, new))

    if not changes:
        return "  no flake inputs changed\n"

    width = max(len(name) for name, _, _ in changes)
    lines = []
    for name, old, new in changes:
        if old is None:
            lines.append(f"  + {name:<{width}} {short_id(new)}{stamp(new)}")
        elif new is None:
            lines.append(f"  - {name:<{width}} {short_id(old)}{stamp(old)}")
        else:
            lines.append(
                f"    {name:<{width}} {short_id(old)}{stamp(old)} → "
                f"{short_id(new)}{stamp(new)}"
            )
            url = compare_url(old, new)
            if url:
                lines.append(f"      {url}")
    return "\n".join(lines) + "\n"


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(f"usage: {argv[0]} BEFORE_LOCK AFTER_LOCK", file=sys.stderr)
        return 2
    before = json.loads(Path(argv[1]).read_text(encoding="utf-8"))
    after = json.loads(Path(argv[2]).read_text(encoding="utf-8"))
    print(render(before, after), end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
