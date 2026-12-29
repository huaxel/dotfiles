#!/usr/bin/env python3
"""Pick the best matching System Settings pane URL from explore-settings.zsh.

explore-settings.zsh emits Alfred JSON with trailing commas; strip them, score
valid panes by query tokens, and print the winning x-apple.systempreferences
URL on stdout (empty when nothing matches).
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path


def pane_arg(item: dict) -> str:
    arg = str(item.get("arg", ""))
    if arg.startswith("x-apple.systempreferences:"):
        return arg
    mods = item.get("mods") or {}
    cmd_arg = str((mods.get("cmd") or {}).get("arg", ""))
    return cmd_arg if cmd_arg.startswith("x-apple.systempreferences:") else ""


def load_items(helper: Path) -> list[dict]:
    env = dict(os.environ, gridCols="8")
    raw = subprocess.run(
        ["/bin/zsh", "--no-rcs", str(helper)],
        capture_output=True,
        text=True,
        env=env,
        timeout=10,
        check=False,
    ).stdout
    raw = re.sub(r",\s*([}\]])", r"\1", raw)
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return []
    return [item for item in data.get("items", []) if item.get("valid", True) and pane_arg(item)]


def score(item: dict, tokens: list[str], query: str) -> int:
    title = str(item.get("title", "")).lower()
    subtitle = str(item.get("subtitle", "")).lower()
    match = str(item.get("match", "")).lower()
    haystack = f"{title} {match} {subtitle}"
    if not all(tok in haystack for tok in tokens):
        return 0
    points = sum(4 for tok in tokens if tok in title) + (0 if " " in title else 1)
    if query == title:
        points += 100
    elif title.startswith(query):
        points += 20
    if "system settings" in query and title:
        points += 1
    return points


def main() -> int:
    query = " ".join(sys.argv[1:]).strip().lower()
    if not query:
        return 0
    tokens = [tok for tok in re.split(r"\s+", query) if tok and tok != "and"]
    helper = Path(__file__).resolve().parent / "explore-settings.zsh"
    ranked = []
    for item in load_items(helper):
        points = score(item, tokens, query)
        if points > 0:
            ranked.append((points, len(str(item.get("title", ""))), pane_arg(item)))
    if ranked:
        ranked.sort(reverse=True)
        print(ranked[0][2])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
