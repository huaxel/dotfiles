#!/usr/bin/env python3
"""Report per-host Pi session counts and the work a sync would still do.

Reads only: every remote probe runs `find`/`du`, and the pending-work column
comes from `pi-sessions-sync.py --dry-run`, which never writes. Hosts reached
over SSH use sshd; hosts that only expose a Rex server (macOS, the WSL sidecar)
are probed through `rex`, which opens a short-lived session and kills it again.
Pass --no-rex to skip those hosts and keep the report to one round trip each.

Example:
    scripts/pi-sessions-status.py
    scripts/pi-sessions-status.py --no-rex
"""
from __future__ import annotations

import argparse
import base64
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time

DEFAULT_HUB = "framearch-juan:/home/juan/dotfiles/pi/agent/sessions"
DEFAULT_REPO = Path(__file__).resolve().parents[1]
SSH_OPTIONS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
PROBE_TIMEOUT = 90
SYNC_PROBE_TIMEOUT = 240
PROBE_DEADLINE = 150

HOSTS = (
    {"name": "framearch", "kind": "local"},
    {"name": "acerpepe", "kind": "ssh", "target": "acerpepe",
     "path": "/home/juan/dotfiles/pi/agent/sessions"},
    {"name": "liedelpi", "kind": "ssh", "target": "liedelpi",
     "path": "/home/juan/dotfiles/pi/agent/sessions"},
    # macOS reaches sshd normally; when it is asleep the row simply reports
    # unreachable, and rex (-S https://mac-juan-rex.bonobo-fort.ts.net) still works.
    {"name": "mac-juan", "kind": "ssh", "target": "mac-juan",
     "path": "/Users/juanbenjumea/dotfiles/pi/agent/sessions"},
    {"name": "nixos-wsl", "kind": "rex", "target": "https://nixos-wsl-rex.bonobo-fort.ts.net",
     "path": "/home/juan/dotfiles/pi/agent/sessions"},
    # Windows has no rsync, so it contributes sessions but cannot run a merge.
    {"name": "bf-win", "kind": "rex-win", "target": "https://bf-win-rex.bonobo-fort.ts.net"},
)

PROBE = """p={path}
echo "files=$(find "$p" -type f ! -type l 2>/dev/null | wc -l)"
echo "links=$(find "$p" -maxdepth 1 -type l 2>/dev/null | wc -l)"
echo "broken=$(find "$p" -maxdepth 1 -type l ! -exec test -e {{}} \\; -print 2>/dev/null | wc -l)"
echo "kbytes=$(du -sk "$p" 2>/dev/null | cut -f1)"
echo DONE
"""


def human_size(counts: dict) -> str:
    try:
        value = int(counts.get("kbytes", ""))
    except ValueError:
        return "-"
    for unit in ("K", "M", "G", "T"):
        if value < 1024 or unit == "T":
            return f"{value:.0f}{unit}" if unit == "K" else f"{value:.0f}{unit}"
        value /= 1024
    return "-"


def parse_hub(value: str) -> tuple[bool, str, str]:
    if ":" in value and not value.startswith("/") and not value.startswith("."):
        host, path = value.split(":", 1)
        return True, host, path
    return False, "", os.path.expanduser(value)


def read_counts(text: str) -> dict:
    counts = {}
    for line in text.splitlines():
        key, _, value = line.partition("=")
        key = key.strip()
        if key in {"files", "links", "broken", "kbytes"}:
            counts[key] = value.strip()
    return counts


def ssh_text(target: str, script: str, timeout: int) -> str:
    completed = subprocess.run(
        ["ssh", *SSH_OPTIONS, target, "bash -s"],
        input=script, text=True, capture_output=True, check=False, timeout=timeout,
    )
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise SystemExit(f"probe of {target} failed: {detail}")
    return completed.stdout


def ssh_python(target: str, script_path: Path, args: list[str], timeout: int) -> str:
    completed = subprocess.run(
        ["ssh", *SSH_OPTIONS, target, "python3", "-", *args],
        input=script_path.read_text(), text=True, capture_output=True, check=False,
        timeout=timeout,
    )
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise SystemExit(f"dry-run on {target} failed: {detail}")
    return completed.stdout


def rex(*args: str, timeout: int = 60) -> str:
    completed = subprocess.run(["rex", *args], text=True, capture_output=True, check=False,
                               timeout=timeout)
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise SystemExit(f"rex {' '.join(args[:2])} failed: {detail.splitlines()[0] if detail else ''}")
    return completed.stdout


def rex_session(url: str, label: str, command: str) -> str:
    created = rex("-S", url, "new", label, "--shell=none", "--json", "--", "bash", "-lc", command,
                  timeout=90)
    return json.loads(created)["session_id"]


def rex_kill(url: str, session_id: str) -> None:
    subprocess.run(["rex", "-S", url, "kill", session_id], text=True, capture_output=True,
                   check=False, timeout=60)


def rex_probe(url: str, label: str, path: str, hub: str, sync_script: Path, name: str) -> tuple[dict, str]:
    remote_report = f"/tmp/pi-sessions-status-{name}.txt"
    remote_script = f"/tmp/pi-sessions-sync-status-{name}.py"
    quoted_report = shlex.quote(remote_report)
    quoted_path = shlex.quote(path)
    local_copy = Path(tempfile.mkdtemp(prefix="pi-status-")) / "report.txt"
    command = (
        f"p={quoted_path}; "
        f"cp /dev/null {quoted_report}; "
        f"echo files=$(find \"$p\" -type f ! -type l 2>/dev/null | wc -l) >> {quoted_report}; "
        f"echo links=$(find \"$p\" -maxdepth 1 -type l 2>/dev/null | wc -l) >> {quoted_report}; "
        f"echo broken=$(find \"$p\" -maxdepth 1 -type l ! -exec test -e {{}} \\; -print 2>/dev/null | wc -l) >> {quoted_report}; "
        f"echo kbytes=$(du -sk \"$p\" 2>/dev/null | cut -f1) >> {quoted_report}; "
        f"python3 {remote_script} --local {quoted_path} --hub {shlex.quote(hub)} "
        f"--host-label {name} --dry-run >> {quoted_report} 2>&1; echo DONE >> {quoted_report}"
    )
    rex("-S", url, "cp", str(sync_script), f":{remote_script}", timeout=60)
    session_id = rex_session(url, label, command)
    text = ""
    try:
        deadline = time.monotonic() + PROBE_DEADLINE
        while time.monotonic() < deadline:
            time.sleep(2)
            try:
                rex("-S", url, "cp", f":{remote_report}", str(local_copy), timeout=60)
            except SystemExit:
                continue
            text = local_copy.read_text(errors="replace")
            if "DONE" in text.splitlines():
                break
    finally:
        rex_kill(url, session_id)
    return read_counts(text), text


WINDOWS_PROBE = r"""
$ErrorActionPreference = 'SilentlyContinue'
$p = Join-Path $env:USERPROFILE 'dotfiles'
$p = Join-Path $p 'pi'
$p = Join-Path $p 'agent'
$p = Join-Path $p 'sessions'
$files = @(Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue)
$bytes = 0
if ($files.Count -gt 0) { $bytes = ($files | Measure-Object -Property Length -Sum).Sum }
$out = Join-Path $env:USERPROFILE 'pi-sessions-status.txt'
$lines = @()
$lines += "files=$($files.Count)"
$lines += "links=0"
$lines += "broken=0"
$lines += "kbytes=$([int]($bytes / 1kb))"
$lines += "DONE"
$lines -join "`r`n" | Set-Content -LiteralPath $out -Encoding ASCII
"""


def rex_win_probe(url: str, label: str, name: str) -> tuple[dict, str]:
    encoded = base64.b64encode(WINDOWS_PROBE.encode("utf-16le")).decode()
    command = f"powershell.exe -NoProfile -NonInteractive -EncodedCommand {encoded}"
    local_copy = Path(tempfile.mkdtemp(prefix="pi-status-")) / "report.txt"
    session_id = rex_session(url, label, command)
    text = ""
    try:
        deadline = time.monotonic() + PROBE_DEADLINE
        while time.monotonic() < deadline:
            time.sleep(2)
            try:
                rex("-S", url, "cp", ":pi-sessions-status.txt", str(local_copy), timeout=60)
            except SystemExit:
                continue
            text = local_copy.read_text(errors="replace")
            if "DONE" in text.splitlines():
                break
    finally:
        rex_kill(url, session_id)
    return read_counts(text), text


def pending_line(text: str) -> str:
    for line in text.splitlines():
        if line.startswith("Pi sessions sync:"):
            parts = line.split(":", 1)[1].split()
            wanted = [part for part in parts if part.startswith(("pull=", "push=", "conflicts="))]
            return " ".join(wanted)
    for line in reversed(text.splitlines()):
        if line.strip() and line.strip() != "DONE":
            return f"no plan: {line.strip()[:70]}"
    return "no plan"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--hub", default=DEFAULT_HUB, help=f"canonical sessions (default: {DEFAULT_HUB})")
    parser.add_argument("--sync-script", default=str(DEFAULT_REPO / "scripts/pi-sessions-sync.py"),
                        help="sync script used for the pending-work column")
    parser.add_argument("--no-rex", action="store_true", help="skip hosts that need a Rex probe")
    parser.add_argument("--only", action="append", default=[], metavar="HOST",
                        help="report only these hosts (repeatable)")
    parser.add_argument("--json", action="store_true", help="print the report as JSON")
    args = parser.parse_args(argv)

    sync_script = Path(args.sync_script)
    if not sync_script.is_file():
        raise SystemExit(f"sync script not found: {sync_script}")
    _, hub_host, hub_path = parse_hub(args.hub)
    rows = []

    for host in HOSTS:
        name = host["name"]
        if args.only and name not in args.only:
            continue
        kind = host["kind"]
        if kind in {"rex", "rex-win"} and args.no_rex:
            continue
        row = {"host": name, "transport": kind}
        try:
            if kind == "local":
                path = os.environ.get("PI_CODING_AGENT_SESSION_DIR",
                                      os.path.expanduser("~/dotfiles/pi/agent/sessions"))
                text = ssh_text_local(path)
                counts = read_counts(text)
                row.update({k: v for k, v in counts.items() if k != "kbytes"})
                row["size"] = human_size(counts)
                row["pending"] = "hub (canonical)"
            elif kind == "ssh":
                counts = read_counts(ssh_text(host["target"],
                                              PROBE.format(path=shlex.quote(host["path"])),
                                              PROBE_TIMEOUT))
                row.update({k: v for k, v in counts.items() if k != "kbytes"})
                row["size"] = human_size(counts)
                dry = ssh_python(host["target"], sync_script,
                                 ["--local", host["path"], "--hub", args.hub, "--host-label", name,
                                  "--dry-run"], SYNC_PROBE_TIMEOUT)
                row["pending"] = pending_line(dry)
            elif kind == "rex-win":
                counts, _ = rex_win_probe(host["target"], f"pi-status-{name}-{os.getpid()}", name)
                row.update({k: v for k, v in counts.items() if k != "kbytes"})
                row["size"] = human_size(counts)
                row["pending"] = "contributor only (no rsync)"
            else:
                counts, text = rex_probe(host["target"], f"pi-status-{name}-{os.getpid()}",
                                         host["path"], args.hub, sync_script, name)
                row.update({k: v for k, v in counts.items() if k != "kbytes"})
                row["size"] = human_size(counts)
                row["pending"] = pending_line(text)
        except (SystemExit, subprocess.TimeoutExpired) as exc:
            row["pending"] = "unreachable"
            row["error"] = str(exc).splitlines()[0] if str(exc) else "timeout"
        except Exception as exc:  # noqa: BLE001 - a status report must not crash on one host
            row["pending"] = "error"
            row["error"] = f"{type(exc).__name__}: {exc}"
        rows.append(row)

    if args.json:
        print(json.dumps({"hub": args.hub, "hosts": rows}, indent=2))
        return 0

    print(f"hub: {args.hub}")
    print(f"{'host':<12} {'files':>6} {'links':>6} {'broken':>6} {'size':>6}  pending")
    for row in rows:
        note = row.get("pending", "")
        if row.get("error"):
            note = f"{note} ({row['error']})"
        print(
            f"{row['host']:<12} {row.get('files', '-'):>6} {row.get('links', '-'):>6} "
            f"{row.get('broken', '-'):>6} {row.get('size', '-'):>6}  {note}"
        )
    if not rows:
        print("no hosts selected")
    return 0


def ssh_text_local(path: str) -> str:
    script = PROBE.format(path=shlex.quote(path))
    completed = subprocess.run(["bash", "-s"], input=script, text=True, capture_output=True,
                               check=False, timeout=PROBE_TIMEOUT)
    if completed.returncode != 0:
        raise SystemExit(f"local probe failed: {completed.stderr.strip()}")
    return completed.stdout


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
