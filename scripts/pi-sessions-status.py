#!/usr/bin/env python3
"""Report per-host Pi session counts and the work a sync would still do.

Reads only: every remote probe runs `find`/`du`, and the pending-work column
comes from `pi-sessions-sync.py --dry-run`, which never writes. Hosts reached
over SSH use sshd; hosts that only expose a Rex server (the WSL sidecar,
Windows) are probed through `rex`, which opens a short-lived session and kills
it again. Pass --no-rex to skip those hosts and keep the report to one round
trip each.

Example:
    scripts/pi-sessions-status.py
    scripts/pi-sessions-status.py --no-rex
    scripts/pi-sessions-status.py --audit
    scripts/pi-sessions-status.py --verify-uuids
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

from pi_sessions_lib import (DEFAULT_SETTLE_SECONDS, HOSTS, audit_tree, counts_for, hub_is_local,
                             human_size, local_manifest, needed_from_remote, parse_hub,
                             pending_line, rex_manifest, rex_probe, session_uuids, settling_files,
                             ssh_python, uuids_for)

DEFAULT_HUB = "framearch-juan:/home/juan/dotfiles/pi/agent/sessions"
DEFAULT_REPO = Path(__file__).resolve().parents[1]
SYNC_PROBE_TIMEOUT = 240


def uuid_coverage(hub_path: str, args) -> tuple[list[dict], int]:
    """Compare each host's session ids against the hub's.

    The invariant is one-directional: the hub must hold every id a replica
    holds, or a session exists somewhere and not in the canonical archive. A
    replica that has not caught up yet is normal and only reported. Hosts that
    cannot be reached are skipped rather than failed, so a sleeping laptop does
    not make the check red.
    """
    hub_ids = session_uuids(local_manifest(Path(hub_path)))
    rows = []
    incomplete = 0
    for host in HOSTS:
        name = host["name"]
        if args.only and name not in args.only:
            continue
        if host["kind"] in {"rex", "rex-win"} and args.no_rex:
            continue
        row = {"host": name}
        try:
            ids = uuids_for(host, hub_path)
        except (SystemExit, subprocess.TimeoutExpired, OSError) as exc:
            row["unverified"] = str(exc).splitlines()[0] if str(exc) else "timeout"
            rows.append(row)
            continue
        except Exception as exc:  # noqa: BLE001 - one host must not sink the report
            row["unverified"] = f"{type(exc).__name__}: {exc}"
            rows.append(row)
            continue
        missing = ids - hub_ids
        row.update({"ids": len(ids), "hub_lacks": len(missing), "host_lacks": len(hub_ids - ids),
                    "missing": sorted(missing)[:5]})
        if missing:
            incomplete += 1
        rows.append(row)
    return rows, (1 if incomplete else 0)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--hub", default=DEFAULT_HUB, help=f"canonical sessions (default: {DEFAULT_HUB})")
    parser.add_argument("--sync-script", default=str(DEFAULT_REPO / "scripts/pi-sessions-sync.py"),
                        help="sync script used for the pending-work column")
    parser.add_argument("--no-rex", action="store_true", help="skip hosts that need a Rex probe")
    parser.add_argument("--only", action="append", default=[], metavar="HOST",
                        help="report only these hosts (repeatable)")
    parser.add_argument("--settle-seconds", type=int, default=DEFAULT_SETTLE_SECONDS, metavar="N",
                        help="count files written in the last N seconds as settling rather than "
                             f"pending (default: {DEFAULT_SETTLE_SECONDS})")
    parser.add_argument("--audit", action="store_true",
                        help="also break the hub down by content type and report duplicate content")
    parser.add_argument("--verify-uuids", action="store_true",
                        help="also compare session ids per host against the hub; exits 1 when a "
                             "host holds a session id the hub lacks")
    parser.add_argument("--json", action="store_true", help="print the report as JSON")
    args = parser.parse_args(argv)

    sync_script = Path(args.sync_script)
    if not sync_script.is_file():
        raise SystemExit(f"sync script not found: {sync_script}")
    hub_is_remote, hub_host, hub_path = parse_hub(args.hub)
    # A tree at the hub's path exists on every Linux replica, so existence is not
    # identity: reporting the local tree as canonical from another machine would
    # label the wrong machine's counts "hub".
    hub_here = hub_is_local(hub_is_remote, hub_host, hub_path)
    if hub_is_remote and not hub_here and Path(hub_path).is_dir():
        print(f"note: {hub_path} exists here but this machine is not {hub_host}; "
              f"the hub is treated as remote", file=sys.stderr)
    if args.only:
        unknown = sorted(set(args.only) - {host["name"] for host in HOSTS})
        if unknown:
            raise SystemExit(f"unknown host(s): {', '.join(unknown)}")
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
            if kind == "rex" and hub_here:
                # This host can only be reached through Rex, so ask it for a
                # manifest and work out the backlog here instead of expecting the
                # host to reach the hub over ssh, which it may not be able to do.
                remote_manifest = rex_manifest(host["target"], host["path"], name)
                hub_manifest = local_manifest(Path(hub_path))
                to_fetch = needed_from_remote(hub_manifest, remote_manifest, args.settle_seconds)
                to_send = needed_from_remote(remote_manifest, hub_manifest, args.settle_seconds)
                quiet = len(settling_files(remote_manifest, args.settle_seconds)) + len(
                    settling_files(hub_manifest, args.settle_seconds))
                row["pending"] = f"fetch={len(to_fetch)} send={len(to_send)}"
                if quiet:
                    row["pending"] += f" settling={quiet}"
                counts = counts_for("rex", host["path"], host["target"])
            elif kind == "rex":
                counts, text = rex_probe(host, args.hub, sync_script)
                row["pending"] = pending_line(text)
            elif kind == "rex-win":
                counts = counts_for("rex-win", "", host["target"])
                row["pending"] = "contributor only (no rsync)"
            elif kind == "ssh":
                counts = counts_for("ssh", host["path"], host["target"])
                dry = ssh_python(host["target"], sync_script,
                                 ["--local", host["path"], "--hub", args.hub, "--host-label", name,
                                  "--dry-run"], SYNC_PROBE_TIMEOUT)
                row["pending"] = pending_line(dry)
            else:
                path = os.environ.get("PI_CODING_AGENT_SESSION_DIR",
                                      os.path.expanduser("~/dotfiles/pi/agent/sessions"))
                counts = counts_for("local", path)
                row["pending"] = "hub (canonical)" if hub_here else "local tree (not the hub)"
            row.update({k: v for k, v in counts.items() if k != "kbytes"})
            row["size"] = human_size(counts)
        except (SystemExit, subprocess.TimeoutExpired) as exc:
            row["pending"] = "unreachable"
            row["error"] = str(exc).splitlines()[0] if str(exc) else "timeout"
        except Exception as exc:  # noqa: BLE001 - a status report must not crash on one host
            row["pending"] = "error"
            row["error"] = f"{type(exc).__name__}: {exc}"
        rows.append(row)

    audit = None
    if args.audit:
        if not hub_here:
            print("audit needs the hub on this machine", file=sys.stderr)
            return 1
        audit = audit_tree(Path(hub_path))

    coverage = None
    coverage_status = 0
    if args.verify_uuids:
        if not hub_here:
            print("id coverage needs the hub on this machine", file=sys.stderr)
            return 1
        coverage, coverage_status = uuid_coverage(hub_path, args)

    if args.json:
        payload = {"hub": args.hub, "hosts": rows}
        if audit is not None:
            payload["audit"] = audit
        if coverage is not None:
            payload["uuid_coverage"] = coverage
        print(json.dumps(payload, indent=2))
        return coverage_status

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
    if audit is not None:
        print()
        print(f"audit: {audit['root']}")
        print(f"  {audit['bytes'] / 1e9:.2f} GB over {audit['files']} files"
              " (sync-visible; machine-local sidecars excluded)")
        for name, values in audit["buckets"].items():
            print(f"  {name:<20} {values['files']:>6} files  {values['bytes'] / 1e9:>6.2f} GB")
        written = audit["written"]
        print(f"  written last 7 days       {written['last 7 days'] / 1e9:>6.2f} GB")
        print(f"  written 8 to 30 days ago  {written['last 30 days'] / 1e9:>6.2f} GB")
        print(f"  written over 30 days ago  {written['older'] / 1e9:>6.2f} GB")
        print(f"  churn rate                {written['last 7 days'] / 1e9:>6.2f} GB/week")
        if audit["broken"]:
            print(f"  damaged sessions      {len(audit['broken'])} file(s) without a readable "
                  f"header, e.g. {audit['broken'][0]}")
        groups = audit["duplicate_groups"]
        print(f"  duplicate content    {len(groups)} group(s), "
              f"{audit['duplicate_bytes'] / 1e6:.1f} MB reclaimable")
        if audit["stale_lock"]:
            print(f"  stale lock           {audit['stale_lock']} file(s)")
        for item in audit["largest"]:
            print(f"  largest              {item['bytes'] / 1e6:>7.1f} MB  {item['path']}")
    if coverage is not None:
        print()
        print("session id coverage (the hub must hold every id a replica holds)")
        for row in coverage:
            if "unverified" in row:
                print(f"  {row['host']:<12} unverified: {row['unverified']}")
                continue
            mark = "  HUB MISSING SESSIONS" if row["hub_lacks"] else ""
            print(f"  {row['host']:<12} {row['ids']:>5} ids  hub lacks {row['hub_lacks']:<3} "
                  f"host lacks {row['host_lacks']:<3}{mark}")
            for uuid in row["missing"]:
                print(f"                 hub lacks {uuid}")
    return coverage_status


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
