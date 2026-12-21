#!/usr/bin/env python3
"""Merge every machine's Pi sessions into the hub, then relink the hub.

One command for the whole fleet:

  * hosts with sshd run the sync themselves (pull and push, hub lock respected)
    and then relink their own legacy sessions;
  * hosts that only expose a Rex server are staged: their tree is copied here,
    merged into the hub, and optionally pushed back with --push-back;
  * Windows contributes its sessions and is never pushed back, because it has
    no rsync.

A failing host does not stop the others; the run reports every host and exits
non-zero if any of them failed.

Example:
    scripts/pi-sessions-sync-all.py --dry-run
    scripts/pi-sessions-sync-all.py --jobs 4
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

from pi_sessions_lib import (DEFAULT_SETTLE_SECONDS, HOSTS, MERGE_TIMEOUT, hub_is_local,
                             scratch_dir,
                             lineage_summary, local_manifest, needed_from_remote, parse_hub,
                             push_candidates, rex, rex_copy_files, rex_lineage, rex_manifest,
                             rex_push_files, settling_files, ssh_python)

DEFAULT_HUB = "framearch-juan:/home/juan/dotfiles/pi/agent/sessions"
DEFAULT_REPO = Path(__file__).resolve().parents[1]


def describe(host: dict, push_back: bool, full_stage: bool) -> str:
    kind = host["kind"]
    if kind == "ssh":
        return "merge over ssh, then relink locally"
    if kind == "rex":
        how = "stage the whole tree" if full_stage else "fetch only the sessions the hub lacks"
        tail = ", then send it the sessions it lacks" if push_back else ""
        return f"{how} through rex, merge into the hub{tail}"
    if kind == "rex-win":
        return "stage with rex, merge into the hub (no push back: no rsync)"
    return "no work: this is the hub"


def merge_ssh(host: dict, hub: str, jobs: int, sync_script: Path, link_script: Path,
              lineage_script: Path, dry_run: bool, timeout: int = MERGE_TIMEOUT) -> str:
    args = ["--local", host["path"], "--hub", hub, "--host-label", host["name"], "--jobs", str(jobs)]
    if dry_run:
        args.append("--dry-run")
    # A first merge of a multi-GB replica runs for minutes, far longer than the
    # 150 s probe budget: timing out here kills rsync mid-transfer and reports
    # a healthy host as failed.
    output = ssh_python(host["target"], sync_script, args, timeout)
    summary = output.splitlines()[0] if output.strip() else "no output"
    if not dry_run:
        linked = ssh_python(host["target"], link_script, ["--root", host["path"], "--apply"],
                            timeout)
        summary += "; " + (linked.strip().splitlines()[-1] if linked.strip() else "link: no output")
        summary += "; lineage " + repair_lineage(host, lineage_script, timeout)
    return summary


def repair_lineage(host: dict, lineage_script: Path, timeout: int = MERGE_TIMEOUT) -> str:
    """Make stored parentSession paths resolve on the host that just merged."""
    try:
        if host["kind"] == "rex":
            return rex_lineage(host, lineage_script)
        output = ssh_python(host["target"], lineage_script,
                            ["--root", host["path"], "--apply"], timeout)
        return lineage_summary(output)
    except (SystemExit, subprocess.TimeoutExpired, OSError) as exc:
        detail = str(exc).splitlines()[0] if str(exc) else "failed"
        return f"unavailable ({detail})"


def stage_tree(host: dict, staged_root: Path, full_stage: bool, hub_here: bool,
               hub_path: str, settle: int) -> str:
    """Bring a Rex host's sessions here, preferring only what the hub lacks."""
    if host["kind"] == "rex" and not full_stage and hub_here:
        try:
            remote_manifest = rex_manifest(host["target"], host["path"], host["name"])
            hub_manifest = local_manifest(Path(hub_path))
            needed = needed_from_remote(hub_manifest, remote_manifest, settle)
            quiet = len(settling_files(remote_manifest, settle))
            if not needed:
                note = f"already up to date ({len(remote_manifest)} files checked)"
                return f"{note[:-1]}, {quiet} still being written)" if quiet else note
            copied = rex_copy_files(host["target"], host["path"], needed, staged_root, host["name"])
            unchanged = len(remote_manifest) - len(needed) - quiet
            note = f"fetched {copied} new or changed file(s) of {len(remote_manifest)} "
            note += f"({unchanged} unchanged or stale"
            note += f", {quiet} still being written)" if quiet else ")"
            return note
        except SystemExit as exc:
            print(f"  manifest diff unavailable ({str(exc).splitlines()[0]}); staging the whole tree",
                  file=sys.stderr)

    remote = host["path"] if host["kind"] == "rex" else "dotfiles/pi/agent/sessions"
    rex("-S", host["target"], "cp", "-r", f":{remote}", str(staged_root.parent), timeout=1800)
    staged = staged_root.parent / "sessions"
    if staged != staged_root and staged.is_dir() and not any(staged_root.iterdir()):
        shutil.rmtree(staged_root, ignore_errors=True)
        staged.rename(staged_root)
    return "staged the whole tree"


def replica_is_prefix(host: dict, hub_path: str, rel: str) -> bool:
    """Whether the replica's copy of `rel` is a prefix of, or equal to, the hub's.

    Overwriting a session that exists on the replica needs proof that the replica
    holds nothing extra, and the only proof is its bytes. One file is copied down
    per candidate, and any failure counts as "do not touch it".
    """
    hub_file = Path(hub_path) / rel
    if not hub_file.is_file():
        return False
    try:
        with scratch_dir("pi-prefix-") as scratch:
            copied = rex_copy_files(host["target"], host["path"], [rel], scratch,
                                    host["name"], deadline_seconds=300)
            if not copied:
                return False
            replica_file = scratch / rel
            if not replica_file.is_file():
                return False
            if replica_file.stat().st_size > hub_file.stat().st_size:
                return False
            with replica_file.open("rb") as mine, hub_file.open("rb") as theirs:
                while True:
                    chunk = mine.read(1 << 20)
                    if not chunk:
                        return True
                    if theirs.read(len(chunk)) != chunk:
                        return False
    except (SystemExit, OSError, subprocess.TimeoutExpired):
        return False


def push_back_to(host: dict, hub_path: str, settle: int) -> str:
    """Send the replica the sessions it lacks, without rewriting what it has."""
    try:
        remote_manifest = rex_manifest(host["target"], host["path"], host["name"])
        hub_manifest = local_manifest(Path(hub_path))
        needed, diverged = push_candidates(remote_manifest, hub_manifest, settle,
                                           verify=lambda rel: replica_is_prefix(
                                               host, hub_path, rel))
        quiet = len(settling_files(hub_manifest, settle))
        if diverged:
            shown = ", ".join(Path(rel).name for rel in diverged[:3])
            print(f"  {host['name']}: {len(diverged)} replica session(s) hold more than the hub "
                  f"and were left alone ({shown})", file=sys.stderr)
        if not needed:
            note = f"replica already holds all {len(remote_manifest)} files"
            if diverged:
                note += f", {len(diverged)} diverged"
            return f"{note} ({quiet} still being written)" if quiet else note
        pushed = rex_push_files(host["target"], host["path"], needed, Path(hub_path), host["name"])
        note = f"pushed {pushed} file(s) to the replica"
        if diverged:
            note += f", {len(diverged)} diverged and left alone"
        return f"{note} ({quiet} still being written)" if quiet else note
    except SystemExit as exc:
        print(f"  incremental push-back unavailable ({str(exc).splitlines()[0]}); copying the tree",
              file=sys.stderr)
        rex("-S", host["target"], "cp", "-r", hub_path, f":{Path(host['path']).parent}",
            timeout=3600)
        return "hub tree copied wholesale"


def merge_staged(host: dict, hub: str, hub_here: bool, hub_path: str, jobs: int,
                 sync_script: Path, link_script: Path, lineage_script: Path, push_back: bool,
                 dry_run: bool, full_stage: bool, settle: int,
                 timeout: int = MERGE_TIMEOUT) -> str:
    if dry_run:
        return "would " + describe(host, push_back, full_stage)

    staging = Path(tempfile.mkdtemp(prefix=f"pi-sync-{host['name']}-"))
    try:
        staged_root = staging / "sessions"
        staged_root.mkdir()
        note = stage_tree(host, staged_root, full_stage, hub_here, hub_path, settle)
        if note.startswith("already up to date"):
            summary = note
        else:
            # Push-only: a staged copy is thrown away, so pulling the archive into
            # it would copy gigabytes for nothing.
            args = ["--local", str(staged_root), "--hub", hub, "--host-label", host["name"],
                    "--push-only", "--jobs", str(jobs)]
            completed = subprocess.run([sys.executable, str(sync_script), *args], text=True,
                                       capture_output=True, check=False)
            if completed.returncode != 0:
                detail = completed.stderr.strip() or completed.stdout.strip()
                raise SystemExit(f"merge from staging failed: {detail.splitlines()[0]}")
            lines = [line for line in completed.stdout.splitlines() if line.strip()]
            merged = lines[0] if lines else "no output"
            holding = next((line.strip() for line in lines if "push-only" in line), "")
            if holding:
                merged += f"; {holding}"
            summary = f"{note}; {merged}"

            if hub_here and link_script.is_file():
                linked = subprocess.run([sys.executable, str(link_script), "--root", hub_path,
                                         "--apply"], text=True, capture_output=True, check=False)
                if linked.returncode == 0 and linked.stdout.strip():
                    summary += "; " + linked.stdout.strip().splitlines()[-1]
            elif not hub_here:
                summary += "; relink the hub on its own host"

        # A replica can be behind even when it had nothing new to send.
        if push_back and host["kind"] == "rex" and hub_here:
            summary += "; " + push_back_to(host, hub_path, settle)
        if host["kind"] == "rex":
            summary += "; lineage " + repair_lineage(host, lineage_script, timeout)
        return summary
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--hub", default=DEFAULT_HUB,
                        help=f"HOST:/path or local path for canonical sessions (default: {DEFAULT_HUB})")
    parser.add_argument("--jobs", type=int, default=4, help="parallel rsync transfers per host (default: 4)")
    parser.add_argument("--only", action="append", default=[], metavar="HOST",
                        help="sync only these hosts (repeatable)")
    parser.add_argument("--push-back", action="store_true",
                        help="copy the hub tree back to Rex hosts after merging (heavy)")
    parser.add_argument("--no-rex", action="store_true", help="skip hosts that need a Rex transfer")
    parser.add_argument("--full-stage", action="store_true",
                        help="copy a Rex host's whole tree instead of only the files the hub lacks")
    parser.add_argument("--settle-seconds", type=int, default=DEFAULT_SETTLE_SECONDS, metavar="N",
                        help="leave Rex transfers of files written in the last N seconds to the next "
                             f"run (default: {DEFAULT_SETTLE_SECONDS}; 0 sends them anyway)")
    parser.add_argument("--timeout", type=int, default=MERGE_TIMEOUT, metavar="SECONDS",
                        help=f"how long one host's merge may take (default: {MERGE_TIMEOUT})")
    parser.add_argument("--dry-run", action="store_true", help="describe the work without doing it")
    args = parser.parse_args(argv)
    if args.jobs < 1 or args.jobs > 16:
        raise SystemExit("--jobs must be between 1 and 16")
    if args.settle_seconds < 0:
        raise SystemExit("--settle-seconds cannot be negative")
    if args.timeout < 60:
        raise SystemExit("--timeout must be at least 60 seconds")

    repo = DEFAULT_REPO
    sync_script = repo / "scripts/pi-sessions-sync.py"
    link_script = repo / "scripts/pi-sessions-link-legacy.py"
    lineage_script = repo / "scripts/pi-sessions-lineage.py"
    for script in (sync_script, link_script, lineage_script):
        if not script.is_file():
            raise SystemExit(f"missing script: {script}")

    hub_is_remote, hub_host, hub_path = parse_hub(args.hub)
    # The hub can be spelled HOST:/path and still be this machine, which is how
    # it is normally used. Decide by what exists here, not by the spelling: a
    # manifest diff, a push-back, or a relink needs the tree on this filesystem.
    hub_here = hub_is_local(hub_is_remote, hub_host, hub_path)
    if not hub_is_remote and not hub_here:
        raise SystemExit(f"local hub not found: {hub_path}")
    if hub_is_remote and not hub_here:
        # Say it every time, and say what it costs: a silent downgrade looks
        # exactly like a clean run while the hub is never relinked.
        missing = " (that path does not exist here)" if not Path(hub_path).is_dir() else ""
        print(f"   note: this machine is not {hub_host}{missing}; the hub is treated as "
              f"remote, so the hub relink, push-back and incremental staging are skipped",
              file=sys.stderr)

    selected = []
    for host in HOSTS:
        if host["kind"] == "local":
            continue
        if args.only and host["name"] not in args.only:
            continue
        if host["kind"] in {"rex", "rex-win"} and args.no_rex:
            continue
        selected.append(host)
    if args.only:
        known = {host["name"] for host in HOSTS}
        unknown = sorted(set(args.only) - known)
        if unknown:
            raise SystemExit(f"unknown host(s): {', '.join(unknown)}")
    if not selected:
        print("nothing to sync")
        return 0

    print(f"hub: {args.hub}")
    results = []
    for host in selected:
        name = host["name"]
        started = time.monotonic()
        action = describe(host, args.push_back, args.full_stage)
        try:
            if args.dry_run:
                detail = f"would {action}"
            elif host["kind"] == "ssh":
                detail = merge_ssh(host, args.hub, args.jobs, sync_script, link_script,
                                   lineage_script, args.dry_run, args.timeout)
            elif host["kind"] in {"rex", "rex-win"}:
                detail = merge_staged(host, args.hub, hub_here, hub_path, args.jobs,
                                      sync_script, link_script, lineage_script, args.push_back,
                                      args.dry_run, args.full_stage, args.settle_seconds,
                                      args.timeout)
            else:
                detail = "skipped"
            status = "ok"
        except (SystemExit, subprocess.TimeoutExpired, OSError) as exc:
            detail = str(exc).splitlines()[0] if str(exc) else "failed"
            status = "failed"
        elapsed = time.monotonic() - started
        results.append((name, status, detail, elapsed))
        if status == "failed":
            print(f"{name}: {action}\n  failed after {elapsed:.0f}s: {detail}", file=sys.stderr)
        else:
            print(f"{name}: {action}\n  {detail} ({elapsed:.0f}s)")

    # Every host relinks its own tree, but their legacy sessions also land in the
    # hub's legacy directories, so the hub needs one relink no matter which host
    # produced them.
    if hub_here and link_script.is_file():
        if args.dry_run:
            print("hub: would relink legacy sessions")
        else:
            relink = subprocess.run([sys.executable, str(link_script), "--root", hub_path, "--apply"],
                                    text=True, capture_output=True, check=False)
            detail = relink.stdout.strip().splitlines()[-1] if relink.stdout.strip() else ""
            if relink.returncode != 0:
                print(f"hub relink failed: {(relink.stderr or relink.stdout).strip()[:120]}",
                      file=sys.stderr)
                results.append(("hub-relink", "failed", "relink failed", 0.0))
            else:
                print(f"hub: {detail}")

    failures = [name for name, status, _, _ in results if status == "failed"]
    print(f"\n{len(results) - len(failures)}/{len(results)} hosts ok")
    if failures:
        print(f"failed: {', '.join(failures)}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
