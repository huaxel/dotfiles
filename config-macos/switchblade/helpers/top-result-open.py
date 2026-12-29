#!/usr/bin/env python3
"""Run an existing Alfred Local Search script and print its top valid path.

The Alfred script filters return `{"items": [...]}`; Switchblade Script
Commands cannot render that list, so this picks the first valid item's `arg`
(a file path) for the caller to open.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys


def main() -> int:
    if len(sys.argv) < 3:
        return 1
    script = sys.argv[1]
    query = " ".join(sys.argv[2:]).strip()
    if not query:
        return 1
    try:
        proc = subprocess.run(
            [sys.executable, script, query],
            capture_output=True,
            text=True,
            timeout=45,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return 1
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return 1
    for item in data.get("items", []):
        arg = str(item.get("arg", ""))
        if item.get("valid", True) and arg and os.path.exists(arg):
            print(arg)
            return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
