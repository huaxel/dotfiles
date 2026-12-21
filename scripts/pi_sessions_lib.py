#!/usr/bin/env python3
"""Shared transport helpers for the Pi session tools.

The sync script travels over SSH stdin, so a host needs only sshd and python3 to
take part. Hosts that expose only a Rex server (the WSL sidecar, Windows) are
driven through `rex`: a short-lived session runs a report or a transfer, and its
file is copied back with `rex cp`.

Nothing here writes to a session directory; the callers decide that.
"""
from __future__ import annotations

import base64
from contextlib import contextmanager
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import socket
import subprocess
import tempfile
import time

SSH_OPTIONS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]


def ssh_command() -> list[str]:
    """Command prefix that opens an SSH connection.

    PI_SESSIONS_SSH overrides the binary, parsed the way a shell would: a
    wrapper for a jump host, or the interpreter-plus-script shim the tests use
    on hosts where an extensionless script on PATH is not executable by name.
    """
    override = os.environ.get("PI_SESSIONS_SSH")
    return shlex.split(override) if override else ["ssh"]


PROBE_TIMEOUT = 90
PROBE_DEADLINE = 150
# A first merge of a multi-GB replica is minutes to an hour of rsync; the
# probe budget would kill it mid-transfer and report a healthy host as failed.
MERGE_TIMEOUT = 3600
# A session another Pi process is appending to right now is not a finished file.
# Staged hosts copy whole files, so moving one mid-write costs its full size and
# can only be a prefix of what the next run would send: wait for it to go quiet.
DEFAULT_SETTLE_SECONDS = 120

# `local` is the canonical hub; ssh hosts merge themselves; rex hosts are staged;
# rex-win contributes sessions but has no rsync, so it cannot receive the archive.
HOSTS = (
    {"name": "framearch", "kind": "local"},
    {"name": "acerpepe", "kind": "ssh", "target": "acerpepe",
     "path": "/home/juan/dotfiles/pi/agent/sessions"},
    {"name": "liedelpi", "kind": "ssh", "target": "liedelpi",
     "path": "/home/juan/dotfiles/pi/agent/sessions"},
    {"name": "mac-juan", "kind": "ssh", "target": "mac-juan",
     "path": "/Users/juanbenjumea/dotfiles/pi/agent/sessions"},
    {"name": "nixos-wsl", "kind": "rex", "target": "https://nixos-wsl-rex.bonobo-fort.ts.net",
     "path": "/home/juan/dotfiles/pi/agent/sessions"},
    {"name": "bf-win", "kind": "rex-win", "target": "https://bf-win-rex.bonobo-fort.ts.net"},
)

PROBE = """p={path}
echo "files=$(find "$p" -type f ! -type l 2>/dev/null | wc -l)"
echo "links=$(find "$p" -maxdepth 1 -type l 2>/dev/null | wc -l)"
echo "broken=$(find "$p" -maxdepth 1 -type l ! -exec test -e {{}} \\; -print 2>/dev/null | wc -l)"
echo "kbytes=$(du -sk "$p" 2>/dev/null | cut -f1)"
echo DONE
"""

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


# Keep in step with EXCLUDE_GLOBS in pi-sessions-sync.py. That script runs as a
# standalone program piped over ssh, so it cannot import this module, and this
# module needs the same exclusions to compare manifests.
SYNC_EXCLUDES = (
    "*.shepherdr-*",
    ".last-cleanup",
    ".DS_Store",
    "*.tmp",
    "*.part",
    # A run killed between renaming a stolen lock aside and deleting it leaves
    # this behind; without the pattern it would sync to every host forever.
    ".pi-sessions-sync.lock.stale-*",
    ".pi-sessions-sync.lock",
)


def is_sync_excluded(relpath: str) -> bool:
    name = relpath.rsplit("/", 1)[-1]
    return any(fnmatch.fnmatch(name, pattern) for pattern in SYNC_EXCLUDES)


def local_manifest(root: Path) -> dict[str, tuple[int, float]]:
    """Relative path -> (size, mtime) for the files a sync would consider."""
    files: dict[str, tuple[int, float]] = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = sorted(
            name for name in dirnames if not name.startswith(".") or name == ".conflicts"
        )
        for name in sorted(filenames):
            path = Path(dirpath) / name
            if path.is_symlink():
                continue
            if is_sync_excluded(name):
                continue
            try:
                stat = path.stat()
            except OSError:
                continue
            if path.is_file():
                files[path.relative_to(root).as_posix()] = (stat.st_size, stat.st_mtime)
    return files


SESSION_NAME = re.compile(r"^\d{4}-\d{2}-\d{2}T[\d-]+Z_[0-9a-f-]{36}\.jsonl")
SESSION_UUID = re.compile(r"_([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jsonl$")


def _has_session_header(path: Path) -> bool:
    """Whether the first line of a session file is the header Pi expects.

    A crash during a write can leave a file whose length is right and whose
    contents are NULs; nothing in the sync notices, because the file is not a
    prefix of anything and is simply carried along. Checking the header is the
    cheap way to spot that, and it is what /resume needs to read.
    """
    try:
        with path.open("rb") as handle:
            header = json.loads(handle.readline(1 << 16))
    except (OSError, ValueError):
        return False
    return header.get("type") == "session" and bool(header.get("id"))


def session_uuids(relpaths) -> set[str]:
    """The session ids a manifest or listing carries in its filenames.

    Content legitimately differs between hosts (a live session is longer here, a
    damaged one is NULs everywhere), so only the id set is comparable without
    this module's merge rules: the hub must hold every id a replica holds.
    Counting ids rather than paths survives hosts that lay the tree out
    differently, such as macOS folding case in project directory names.
    """
    ids = set()
    for rel in relpaths:
        match = SESSION_UUID.search(rel.rsplit("/", 1)[-1])
        if match:
            ids.add(match.group(1))
    return ids


UUID_PROBE = """p={path}
find "$p" -type f ! -type l -name '*.jsonl' 2>/dev/null | awk -F/ '{{print $NF}}'
"""

WINDOWS_UUID_PROBE = r"""
$ErrorActionPreference = 'SilentlyContinue'
$p = Join-Path (Join-Path (Join-Path (Join-Path $env:USERPROFILE 'dotfiles') 'pi') 'agent') 'sessions'
$out = Join-Path $env:USERPROFILE 'pi-sessions-uuids.txt'
$lines = @(Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like '*.jsonl' } | ForEach-Object { $_.Name })
$lines += 'DONE'
$lines -join "`r`n" | Set-Content -LiteralPath $out -Encoding ASCII
"""


def uuids_for(host: dict, hub_path: str) -> set[str]:
    """Session ids on one host, by transport."""
    kind = host["kind"]
    if kind == "local":
        return session_uuids(local_manifest(Path(hub_path)))
    if kind == "ssh":
        listing = ssh_text(host["target"], UUID_PROBE.format(path=shlex.quote(host["path"])))
        return session_uuids(listing.splitlines())
    if kind == "rex-win":
        encoded = base64.b64encode(WINDOWS_UUID_PROBE.encode("utf-16le")).decode()
        session_id = rex_session(host["target"], f"pi-uuids-{os.getpid()}",
                                 f"powershell.exe -NoProfile -NonInteractive -EncodedCommand {encoded}")
        with scratch_dir("pi-uuids-") as scratch:
            local_copy = scratch / "uuids.txt"
            try:
                text = rex_collect(host["target"], "pi-sessions-uuids.txt", local_copy)
            finally:
                rex_kill(host["target"], session_id)
        return session_uuids(text.splitlines())
    return session_uuids(rex_manifest(host["target"], host["path"], host["name"]))


def audit_tree(root: Path) -> dict:
    """Where a session tree's bytes are, and how much of it is duplicated.

    Answers the question a growing archive invites ("is any of this wasted?")
    without deleting anything: content is grouped by size, and only the groups
    that collide are hashed, so a 12 GB tree is audited in seconds instead of
    reading every byte. `written` buckets files by modification time, which is
    when a session was last appended to rather than when it was created, so an
    old conversation resumed today counts as recent: it measures churn, not age.
    """
    total = 0
    groups: dict[str, list[int]] = {}
    paths_of_size: dict[int, list[Path]] = {}
    written = {"last 7 days": 0, "last 30 days": 0, "older": 0}
    now = time.time()
    lock = 0
    broken = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = sorted(name for name in dirnames if not name.startswith("."))
        for name in sorted(filenames):
            path = Path(dirpath) / name
            if path.is_symlink() or not path.is_file():
                continue
            rel = path.relative_to(root).as_posix()
            if name == ".pi-sessions-sync.lock":
                lock += 1
                continue
            if is_sync_excluded(rel):
                continue
            stat = path.stat()
            size = stat.st_size
            total += size
            if name.endswith(".jsonl") and not _has_session_header(path):
                broken.append(rel)
            age = now - stat.st_mtime
            if age <= 7 * 86400:
                written["last 7 days"] += size
            elif age <= 30 * 86400:
                written["last 30 days"] += size
            else:
                written["older"] += size
            parts = rel.split("/")
            if ".conflict-" in name:
                bucket = "conflict copies"
            elif len(parts) > 1 and parts[1] == "artifacts":
                bucket = "subagent artifacts"
            elif len(parts) == 1 and SESSION_NAME.match(name):
                bucket = "flat sessions"
            elif len(parts) > 1 and parts[0].startswith("-"):
                bucket = "legacy cwd dirs"
            else:
                bucket = "other"
            slot = groups.setdefault(bucket, [0, 0])
            slot[0] += 1
            slot[1] += size
            paths_of_size.setdefault(size, []).append(path)

    duplicate_groups = []
    duplicate_bytes = 0
    for size, candidates in paths_of_size.items():
        if len(candidates) < 2:
            continue
        by_digest: dict[str, list[Path]] = {}
        for path in candidates:
            digest = hashlib.sha256()
            with path.open("rb") as handle:
                for chunk in iter(lambda: handle.read(1 << 20), b""):
                    digest.update(chunk)
            by_digest.setdefault(digest.hexdigest(), []).append(path)
        for same in by_digest.values():
            if len(same) > 1:
                duplicate_groups.append(sorted(p.relative_to(root).as_posix() for p in same))
                duplicate_bytes += size * (len(same) - 1)

    largest = sorted(paths_of_size.items(), key=lambda kv: -kv[0])[:5]
    return {
        "root": str(root),
        "bytes": total,
        "files": sum(count for count, _ in groups.values()),
        "buckets": {name: {"files": count, "bytes": size}
                    for name, (count, size) in sorted(groups.items(),
                                                      key=lambda kv: -kv[1][1])},
        "duplicate_groups": duplicate_groups,
        "duplicate_bytes": duplicate_bytes,
        "written": written,
        "broken": broken,
        "stale_lock": lock,
        "largest": [{"bytes": size, "path": paths[0].relative_to(root).as_posix()}
                    for size, paths in largest],
    }


def settling_files(remote: dict[str, tuple[int, float]], settle: int,
                   now: float | None = None) -> list[str]:
    """Files in `remote` written too recently to be a complete session.

    A run that copied one would send a file still growing on the other side, then
    send it again, in full, on every run until it stopped growing.
    """
    if settle <= 0:
        return []
    cutoff = (time.time() if now is None else now) - settle
    return sorted(rel for rel, (_, mtime) in remote.items()
                  if not is_sync_excluded(rel) and mtime > cutoff)


def needed_from_remote(hub: dict[str, tuple[int, float]],
                       remote: dict[str, tuple[int, float]],
                       settle: int = 0, now: float | None = None) -> list[str]:
    """Files to bring here so the merge can see the host's real content.

    Fetch when the hub lacks the file, when the host copy is longer (the
    append-only case), and when the host copy is shorter *but was written later*,
    which is what a diverged branch looks like. A host copy that is shorter and
    older is a stale prefix of the hub's file, so fetching it would copy the
    replica's whole backlog for nothing; `--full-stage` copies everything and
    catches even a same-size divergence. Sidecars the sync never transfers are
    skipped here too, or every run would fetch them and then decline to push.
    A file the sending side is still writing waits for a later run.
    """
    settling = set(settling_files(remote, settle, now))
    needed = []
    for rel, (size, mtime) in remote.items():
        if rel in settling:
            continue
        if is_sync_excluded(rel):
            continue
        known = hub.get(rel)
        if known is None:
            needed.append(rel)
        elif known[0] < size:
            needed.append(rel)
        elif known[0] > size and mtime > known[1]:
            needed.append(rel)
    return sorted(needed)


@contextmanager
def scratch_dir(prefix: str):
    """A temp directory that is always removed, including on failure.

    Probes land a report file here; leaving one directory per probe behind per
    run would quietly fill the temp directory.
    """
    path = Path(tempfile.mkdtemp(prefix=prefix))
    try:
        yield path
    finally:
        shutil.rmtree(path, ignore_errors=True)


def parse_hub(value: str) -> tuple[bool, str, str]:
    # A Windows drive path is local: splitting "C:\\dir" on the colon would make
    # host "C" and send every local hub through ssh.
    drive = len(value) > 2 and value[0].isalpha() and value[1] == ":" and value[2] in "\\/"
    if ":" in value and not value.startswith("/") and not value.startswith(".") and not drive:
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


def human_size(counts: dict) -> str:
    try:
        value = int(counts.get("kbytes", ""))
    except ValueError:
        return "-"
    for unit in ("K", "M", "G", "T"):
        if value < 1024 or unit == "T":
            return f"{value:.0f}{unit}"
        value /= 1024
    return "-"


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


def run(args: list[str], *, timeout: int, stdin: str | None = None,
        what: str | None = None) -> str:
    completed = subprocess.run(args, input=stdin, text=True, capture_output=True,
                               check=False, timeout=timeout)
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        label = what or " ".join(args[:2])
        raise SystemExit(f"{label} failed: {detail.splitlines()[0] if detail else 'exit ' + str(completed.returncode)}")
    return completed.stdout


def ssh_text(target: str, script: str, timeout: int = PROBE_TIMEOUT) -> str:
    return run([*ssh_command(), *SSH_OPTIONS, target, "bash -s"], timeout=timeout, stdin=script,
               what=f"probe of {target}")


def ssh_python(target: str, script_path: Path, args: list[str],
               timeout: int = PROBE_DEADLINE) -> str:
    return run([*ssh_command(), *SSH_OPTIONS, target, "python3", "-", *args], timeout=timeout,
               stdin=script_path.read_text(), what=f"{script_path.name} on {target}")


def local_text(path: str) -> str:
    return run(["bash", "-s"], timeout=PROBE_TIMEOUT, stdin=PROBE.format(path=shlex.quote(path)),
               what="local probe")


def counts_for(kind: str, path: str, target: str | None = None) -> dict:
    """File/link/size counts for one host, without running a sync."""
    if kind == "local":
        return read_counts(local_text(path))
    if kind == "ssh":
        return read_counts(ssh_text(target or "", PROBE.format(path=shlex.quote(path))))
    with scratch_dir("pi-count-") as scratch:
        return _rex_counts(kind, path, target or "", scratch / "report.txt")


def _rex_counts(kind: str, path: str, target: str, local_copy: Path) -> dict:
    if kind == "rex-win":
        encoded = base64.b64encode(WINDOWS_PROBE.encode("utf-16le")).decode()
        session_id = rex_session(target, f"pi-count-{os.getpid()}",
                                 f"powershell.exe -NoProfile -NonInteractive -EncodedCommand {encoded}")
        remote_report = "pi-sessions-status.txt"
    else:
        remote_report = f"/tmp/pi-count-{os.getpid()}.txt"
        quoted_report = shlex.quote(remote_report)
        quoted_path = shlex.quote(path)
        command = (
            f"p={quoted_path}; cp /dev/null {quoted_report}; "
            f"echo files=$(find \"$p\" -type f ! -type l 2>/dev/null | wc -l) >> {quoted_report}; "
            f"echo links=$(find \"$p\" -maxdepth 1 -type l 2>/dev/null | wc -l) >> {quoted_report}; "
            f"echo broken=$(find \"$p\" -maxdepth 1 -type l ! -exec test -e {{}} \\; -print 2>/dev/null | wc -l) >> {quoted_report}; "
            f"echo kbytes=$(du -sk \"$p\" 2>/dev/null | cut -f1) >> {quoted_report}; "
            f"echo DONE >> {quoted_report}"
        )
        session_id = rex_session(target, f"pi-count-{os.getpid()}", command)
    try:
        text = rex_collect(target, remote_report, local_copy)
    finally:
        rex_kill(target, session_id)
    return read_counts(text)


def rex(*args: str, timeout: int = 60) -> str:
    return run(["rex", *args], timeout=timeout, what=f"rex {args[0] if args else ''}".strip())


def rex_session(url: str, label: str, command: str) -> str:
    created = rex("-S", url, "new", label, "--shell=none", "--json", "--", "bash", "-lc", command,
                  timeout=90)
    return json.loads(created)["session_id"]


def rex_kill(url: str, session_id: str) -> None:
    subprocess.run(["rex", "-S", url, "kill", session_id], text=True, capture_output=True,
                   check=False, timeout=60)


def rex_collect(url: str, remote_report: str, local_copy: Path,
                deadline_seconds: int = PROBE_DEADLINE) -> str:
    """Copy a report that a Rex block is still writing, until it says DONE."""
    text = ""
    deadline = time.monotonic() + deadline_seconds
    while time.monotonic() < deadline:
        time.sleep(2)
        try:
            rex("-S", url, "cp", f":{remote_report}", str(local_copy), timeout=60)
        except SystemExit:
            continue
        text = local_copy.read_text(errors="replace")
        if "DONE" in text.splitlines():
            break
    return text


def rex_manifest(url: str, remote_path: str, name: str) -> dict[str, int]:
    """Sizes of a remote tree without copying it.

    GNU find is assumed; a host that lacks `-printf` raises, and the caller
    falls back to staging the whole tree.
    """
    remote_report = f"/tmp/pi-manifest-{name}.txt"
    quoted_report = shlex.quote(remote_report)
    quoted_path = shlex.quote(remote_path)
    command = (
        f"p={quoted_path}; "
        f"find \"$p\" -type f ! -type l -printf '%P\\t%s\\t%T@\\n' 2>/dev/null > {quoted_report}; "
        f"echo DONE >> {quoted_report}"
    )
    with scratch_dir("pi-manifest-") as scratch:
        local_copy = scratch / "manifest.txt"
        session_id = rex_session(url, f"pi-manifest-{name}-{os.getpid()}", command)
        try:
            text = rex_collect(url, remote_report, local_copy)
        finally:
            rex_kill(url, session_id)
    entries: dict[str, tuple[int, float]] = {}
    for line in text.splitlines():
        if line.strip() in {"", "DONE"} or "\t" not in line:
            continue
        rel, _, rest = line.partition("\t")
        size, _, mtime = rest.partition("\t")
        rel = rel.strip()
        if not rel or rel.startswith("/"):
            continue
        try:
            entries[rel] = (int(size.strip()), float(mtime.strip()))
        except ValueError:
            continue
    if not entries:
        raise SystemExit(f"no manifest from {name}")
    return entries


def rex_copy_files(url: str, remote_root: str, rels: list[str], dest_root: Path,
                   name: str, deadline_seconds: int = MERGE_TIMEOUT) -> int:
    """Copy just these files out of a remote tree, keeping their relative paths.

    The staged copy is idempotent and the hub is locked, so stopping at a total
    deadline is safe; without one, a first fetch of thousands of files is
    unbounded per call rather than per file.
    """
    copied = 0
    deadline = time.monotonic() + deadline_seconds
    for rel in rels:
        if time.monotonic() > deadline:
            raise SystemExit(f"staging {name} exceeded {deadline_seconds}s after {copied} "
                             f"of {len(rels)} file(s); it resumes on the next run")
        target = dest_root / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        rex("-S", url, "cp", f":{remote_root.rstrip('/')}/{rel}", str(target), timeout=300)
        copied += 1
    return copied


def rex_push_files(url: str, remote_root: str, rels: list[str], hub_root: Path,
                   name: str) -> int:
    """Send these files to a remote tree, keeping their relative paths."""
    pushed = 0
    for rel in rels:
        source = hub_root / rel
        if not source.is_file():
            continue
        rex("-S", url, "cp", str(source), f":{remote_root.rstrip('/')}/{rel}", timeout=300)
        pushed += 1
    return pushed


def hub_is_local(hub_is_remote: bool, hub_host: str, hub_path: str) -> bool:
    """Whether this machine owns the hub tree.

    Every Linux replica keeps a session tree at the same path, so the mere
    existence of `<hub_path>` cannot mean "this is the hub": running the fleet
    driver on acerpepe would then diff staged hosts against acerpepe's own tree
    and push acerpepe's files to them while calling them canonical. Existence
    only counts when the hub is spelled as a local path, when the label matches
    this machine, or when the override says so.
    """
    if not Path(hub_path).is_dir():
        return False
    if not hub_is_remote:
        return True
    if os.environ.get("PI_SESSIONS_HUB_HERE") == "1":
        return True
    # The hub can be spelled by hostname, by FQDN, by Tailscale name or by its
    # label in HOSTS, so compare against every name that means this machine.
    wanted = hub_host.split(".")[0].split(":")[0]
    names = {socket.gethostname().split(".")[0], socket.getfqdn().split(".")[0]}
    names |= {name.split(".")[0] for name in (os.environ.get("PI_SESSIONS_HUB_NAMES") or "").split(",") if name}
    if wanted in {"localhost", "127", "127.0.0.1", "::1"}:
        return True
    return wanted in names


def push_candidates(replica: dict[str, tuple[int, float]], hub: dict[str, tuple[int, float]],
                    settle: int = 0, now: float | None = None,
                    verify=None) -> tuple[list[str], list[str]]:
    """Files to send a replica, and files held back because the replica differs.

    The sync rule is that the longer copy wins, but `rex cp` is a whole-file copy
    with no conflict handling, so a file the replica already has may only be
    replaced once its bytes are known to be a prefix of the hub's. A replica copy
    that is shorter *and* diverged is the case the fetch rule deliberately never
    brings up, so without this check the hub's copy would silently replace bytes
    that exist nowhere else.

    `verify(rel)` is the caller's content check: True means the replica's copy is
    a prefix of the hub's (or identical). Without it every differing file is held
    back and reported, because a guess is not good enough to overwrite a session.
    """
    needed = []
    diverged = []
    for rel in needed_from_remote(replica, hub, settle, now):
        known = replica.get(rel)
        incoming = hub.get(rel)
        if known is not None:
            if incoming is None:
                continue
            differs = known[0] != incoming[0] or known[1] != incoming[1]
            if differs and (verify is None or not verify(rel)):
                diverged.append(rel)
                continue
        needed.append(rel)
    return needed, diverged


def lineage_summary(text: str) -> str:
    """The one line of a lineage run worth putting in a fleet summary."""
    for line in reversed(text.splitlines()):
        stripped = line.strip()
        if stripped.startswith("linked ") or stripped.startswith("fixable here"):
            return stripped
    return "no lineage output"


def rex_lineage(host: dict, script_path: Path, deadline_seconds: int = MERGE_TIMEOUT) -> str:
    """Repair parentSession links on a Rex host and report what it did.

    The pass stats and opens every session twice, and nixos-wsl serves them from a
    Windows-backed filesystem, so the probe deadline would kill it mid-apply and
    leave half the links made.
    """
    name = host["name"]
    url = host["target"]
    remote_script = f"/tmp/pi-sessions-lineage-{name}.py"
    remote_report = f"/tmp/pi-lineage-{name}.txt"
    command = (f"python3 {shlex.quote(remote_script)} --root {shlex.quote(host['path'])} --apply"
               f" > {shlex.quote(remote_report)} 2>&1; echo DONE >> {shlex.quote(remote_report)}")
    with scratch_dir("pi-lineage-") as scratch:
        local_copy = scratch / "report.txt"
        rex("-S", url, "cp", str(script_path), f":{remote_script}", timeout=60)
        session_id = rex_session(url, f"pi-lineage-{name}-{os.getpid()}", command)
        try:
            text = rex_collect(url, remote_report, local_copy, deadline_seconds)
        finally:
            rex_kill(url, session_id)
    return lineage_summary(text)


def rex_probe(host: dict, hub: str, sync_script: Path) -> tuple[dict, str]:
    """Counts plus a sync dry-run for a host reached only through Rex."""
    name = host["name"]
    url = host["target"]
    remote_report = f"/tmp/pi-status-{name}.txt"
    remote_script = f"/tmp/pi-sessions-sync-status-{name}.py"
    quoted_report = shlex.quote(remote_report)
    quoted_path = shlex.quote(host["path"])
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
    with scratch_dir("pi-status-") as scratch:
        local_copy = scratch / "report.txt"
        rex("-S", url, "cp", str(sync_script), f":{remote_script}", timeout=60)
        session_id = rex_session(url, f"pi-status-{name}-{os.getpid()}", command)
        try:
            text = rex_collect(url, remote_report, local_copy)
        finally:
            rex_kill(url, session_id)
    return read_counts(text), text
