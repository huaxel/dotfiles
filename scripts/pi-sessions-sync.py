#!/usr/bin/env python3
"""Merge Pi session directories across machines without deleting or overwriting.

The hub is a session tree on another host (accessed over SSH) or a local path.
Sync is a non-destructive union:

  * files missing on one side are copied to the other;
  * identical files are left alone;
  * when one file is a byte-prefix of the other (an append-only session that
    was continued elsewhere), the longer file replaces the shorter one;
  * when both sides diverged, the hub copy stays canonical and the local copy
    is preserved beside it as <file>.conflict-<host> on both sides.

No file is ever deleted. Machine-local sidecars are excluded, symlinks are
ignored (use pi-sessions-link-legacy.py on each host), and the session file
currently named by PI_SESSION_FILE is never read or overwritten.

Example:
    scripts/pi-sessions-sync.py --hub framearch-juan:/home/juan/dotfiles/pi/agent/sessions --dry-run
"""
from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import shlex
import socket
import subprocess
import sys

DEFAULT_HUB = "framearch-juan:/home/juan/dotfiles/pi/agent/sessions"
EXCLUDE_GLOBS = (
    "*.shepherdr-*",
    ".last-cleanup",
    ".DS_Store",
    "*.tmp",
    "*.part",
)
SSH_OPTIONS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15"]
CHUNK_SIZE = 1024 * 1024


def is_excluded(relpath: str) -> bool:
    name = relpath.rsplit("/", 1)[-1]
    return any(fnmatch.fnmatch(name, pattern) for pattern in EXCLUDE_GLOBS)


def sha256_file(path: Path, limit: int | None = None) -> str:
    digest = hashlib.sha256()
    remaining = limit
    with path.open("rb") as handle:
        while True:
            if remaining is not None:
                if remaining <= 0:
                    break
                chunk = handle.read(min(CHUNK_SIZE, remaining))
            else:
                chunk = handle.read(CHUNK_SIZE)
            if not chunk:
                break
            digest.update(chunk)
            if remaining is not None:
                remaining -= len(chunk)
    return digest.hexdigest()


def local_manifest(root: Path) -> dict[str, dict[str, int]]:
    files: dict[str, dict[str, int]] = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = sorted(
            name
            for name in dirnames
            if not name.startswith(".") or name == ".conflicts"
        )
        for name in sorted(filenames):
            path = Path(dirpath) / name
            if path.is_symlink():
                continue
            try:
                stat = path.stat()
            except OSError:
                continue
            if not path.is_file():
                continue
            rel = path.relative_to(root).as_posix()
            if is_excluded(rel):
                continue
            files[rel] = {"size": stat.st_size, "mtime_ns": stat.st_mtime_ns}
    return files


REMOTE_HELPER = r"""
import fnmatch
import hashlib
import os
from pathlib import Path

EXCLUDE_GLOBS = __EXCLUDE__
CHUNK = 1024 * 1024


def excluded(rel):
    name = rel.rsplit("/", 1)[-1]
    return any(fnmatch.fnmatch(name, pattern) for pattern in EXCLUDE_GLOBS)


def digest(path, limit=None):
    h = hashlib.sha256()
    remaining = limit
    with path.open("rb") as handle:
        while True:
            if remaining is not None:
                if remaining <= 0:
                    break
                chunk = handle.read(min(CHUNK, remaining))
            else:
                chunk = handle.read(CHUNK)
            if not chunk:
                break
            h.update(chunk)
            if remaining is not None:
                remaining -= len(chunk)
    return h.hexdigest()


def safe_rel(rel):
    if not isinstance(rel, str) or rel.startswith("/") or rel.startswith("\\"):
        raise ValueError("unsafe relative path")
    parts = rel.replace("\\", "/").split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise ValueError("unsafe relative path")
    return rel


root = Path(REQUEST["root"])
if REQUEST["op"] == "manifest":
    files = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = sorted(
            name
            for name in dirnames
            if not name.startswith(".") or name == ".conflicts"
        )
        for name in sorted(filenames):
            path = Path(dirpath) / name
            if path.is_symlink():
                continue
            try:
                st = path.stat()
            except OSError:
                continue
            if not path.is_file():
                continue
            rel = path.relative_to(root).as_posix()
            if excluded(rel):
                continue
            files[rel] = {"size": st.st_size, "mtime_ns": st.st_mtime_ns}
    RESULT = {"files": files}
elif REQUEST["op"] == "hashes":
    out = []
    for rel, limit in REQUEST["items"]:
        rel = safe_rel(rel)
        path = root / rel
        limit = int(limit)
        out.append({"path": rel, "limit": limit, "sha256": digest(path, limit or None)})
    RESULT = {"hashes": out}
else:
    raise SystemExit("unknown operation")
"""


def remote_request(host: str, request: dict) -> dict:
    helper = REMOTE_HELPER.replace("__EXCLUDE__", repr(EXCLUDE_GLOBS))
    payload = (
        "import base64, json\n"
        f"REQUEST = json.loads(base64.b64decode({base64.b64encode(json.dumps(request).encode()).decode()!r}))\n"
        + helper
        + "\nprint(json.dumps(RESULT))\n"
    )
    try:
        completed = subprocess.run(
            ["ssh", *SSH_OPTIONS, host, "python3", "-"],
            input=payload,
            text=True,
            capture_output=True,
            check=False,
        )
    except OSError as exc:
        raise SystemExit(f"cannot run ssh: {exc}") from exc
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise SystemExit(f"remote request on {host} failed: {detail}")
    try:
        return json.loads(completed.stdout)
    except json.JSONDecodeError as exc:
        raise SystemExit(f"remote response from {host} is not JSON: {completed.stdout!r}") from exc


def unique_conflict_path(local_root: Path, rel: str, host_label: str) -> str:
    base = f"{rel}.conflict-{host_label}"
    candidate = base
    counter = 2
    source = local_root / rel
    while (local_root / candidate).exists():
        if sha256_file(local_root / candidate) == sha256_file(source):
            return candidate
        candidate = f"{base}-{counter}"
        counter += 1
    return candidate


def rsync_files(source: str, destination: str, relpaths: list[str], remote: bool, dry_run: bool, jobs: int = 1) -> None:
    if not relpaths:
        return

    def run_chunk(chunk: list[str]) -> None:
        if not chunk:
            return
        args = ["rsync", "-a", "--append-verify", "--partial", "--compress", "--files-from=-"]
        if remote:
            args.extend(["-e", "ssh " + " ".join(shlex.quote(item) for item in SSH_OPTIONS)])
        if dry_run:
            args.append("--dry-run")
        args.extend([source, destination])
        completed = subprocess.run(
            args,
            input="".join(f"{rel}\n" for rel in chunk),
            text=True,
            capture_output=True,
            check=False,
        )
        if completed.returncode != 0:
            detail = completed.stderr.strip() or completed.stdout.strip()
            raise SystemExit(f"rsync failed: {detail}")

    workers = max(1, min(jobs, len(relpaths)))
    if workers == 1:
        run_chunk(relpaths)
        return
    shards = [relpaths[index::workers] for index in range(workers)]
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(run_chunk, shard) for shard in shards]
        for future in futures:
            future.result()


def local_is_case_insensitive(root: Path) -> bool:
    probe = str(root)
    swapped = probe.swapcase()
    if swapped == probe:
        return False
    try:
        return os.path.samefile(probe, swapped)
    except OSError:
        return False


def rsync_single(source: str, destination: str, src_rel: str, dest_rel: str, remote: bool, dry_run: bool) -> None:
    args = ["rsync", "-a", "--append-verify", "--partial", "--compress"]
    if remote:
        args.extend(["-e", "ssh " + " ".join(shlex.quote(item) for item in SSH_OPTIONS)])
    if dry_run:
        args.append("--dry-run")
    args.extend([source + src_rel, destination + dest_rel])
    completed = subprocess.run(args, text=True, capture_output=True, check=False)
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise SystemExit(f"rsync failed: {detail}")


def parse_hub(value: str) -> tuple[bool, str, str]:
    if ":" in value and not value.startswith("/") and not value.startswith("."):
        host, path = value.split(":", 1)
        if not host or not path:
            raise SystemExit(f"invalid hub specification: {value}")
        return True, host, path
    return False, "", os.path.expanduser(value)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--local", default=os.environ.get("PI_CODING_AGENT_SESSION_DIR", "~/dotfiles/pi/agent/sessions"),
                        help="local session directory (default: PI_CODING_AGENT_SESSION_DIR or ~/dotfiles/pi/agent/sessions)")
    parser.add_argument("--hub", default=DEFAULT_HUB,
                        help=f"HOST:/path or local path for canonical sessions (default: {DEFAULT_HUB})")
    parser.add_argument("--host-label", default=None, help="label used for conflict copies (default: hostname)")
    parser.add_argument("--jobs", type=int, default=1, help="parallel rsync transfers per direction (default: 1)")
    parser.add_argument("--case-insensitive-local", action="store_true",
                        help="force case-insensitive path matching (auto-detected normally)")
    parser.add_argument("--dry-run", action="store_true", help="report the plan without changing files")
    args = parser.parse_args(argv)
    if args.jobs < 1 or args.jobs > 16:
        raise SystemExit("--jobs must be between 1 and 16")

    local_root = Path(os.path.expanduser(args.local)).resolve()
    if not local_root.is_dir():
        raise SystemExit(f"local session directory not found: {local_root}")
    remote, hub_host, hub_path = parse_hub(args.hub)
    host_label = args.host_label or socket.gethostname().split(".")[0]
    host_label = "".join(ch if ch.isalnum() or ch in "._-" else "-" for ch in host_label)

    active = os.environ.get("PI_SESSION_FILE")
    active_rel = None
    if active:
        try:
            active_path = Path(active).resolve()
            active_rel = active_path.relative_to(local_root).as_posix()
        except (OSError, ValueError):
            active_rel = None

    if remote:
        remote_manifest = remote_request(hub_host, {"op": "manifest", "root": hub_path})["files"]
    else:
        hub_root = Path(hub_path)
        if not hub_root.is_dir():
            raise SystemExit(f"hub session directory not found: {hub_root}")
        remote_manifest = local_manifest(hub_root)
    local_files = local_manifest(local_root)
    local_case_insensitive = args.case_insensitive_local or local_is_case_insensitive(local_root)

    # Pair local and remote paths by case-folded identity on case-insensitive
    # local filesystems (macOS APFS/Windows) so legacy cwd folders that differ
    # only by case do not bounce files back and forth or duplicate on the hub.
    pairs: list[tuple[str | None, str | None]] = []
    skipped_case_variants: list[str] = []
    if local_case_insensitive:
        local_by_fold = {rel.casefold(): rel for rel in local_files}
        remote_by_fold: dict[str, list[str]] = {}
        for rel in remote_manifest:
            remote_by_fold.setdefault(rel.casefold(), []).append(rel)
        for key in sorted(set(local_by_fold) | set(remote_by_fold)):
            lrel = local_by_fold.get(key)
            rrels = sorted(remote_by_fold.get(key, []))
            if len(rrels) > 1:
                chosen = lrel if lrel in rrels else rrels[0]
                skipped_case_variants.extend(rel for rel in rrels if rel != chosen)
                rrel = chosen
            else:
                rrel = rrels[0] if rrels else None
            pairs.append((lrel, rrel))
    else:
        for rel in sorted(set(local_files) | set(remote_manifest)):
            pairs.append((rel if rel in local_files else None, rel if rel in remote_manifest else None))

    to_pull: list[tuple[str, str]] = []
    to_push: list[tuple[str, str]] = []
    conflicts: list[tuple[str, str, str]] = []
    skipped_active: list[str] = []

    def hash_local(rel: str, limit: int | None = None) -> str:
        return sha256_file(local_root / rel, limit)

    def hash_remote_many(items: list[tuple[str, int]]) -> dict[tuple[str, int], str]:
        if not items:
            return {}
        if remote:
            response = remote_request(
                hub_host,
                {"op": "hashes", "root": hub_path, "items": [[rel, limit] for rel, limit in items]},
            )["hashes"]
            return {(entry["path"], entry["limit"]): entry["sha256"] for entry in response}
        return {key: sha256_file(Path(hub_path) / key[0], key[1] or None) for key in items}

    # Decide each pair with the minimum hashing needed to detect divergence.
    both = [(lrel, rrel) for lrel, rrel in pairs if lrel is not None and rrel is not None]
    equal_size_diff = []
    prefix_checks_remote: list[tuple[str, str, int]] = []
    prefix_checks_local: list[tuple[str, str, int]] = []

    for lrel, rrel in both:
        if lrel == active_rel:
            continue
        lstat = local_files[lrel]
        rstat = remote_manifest[rrel]
        if lstat["size"] == rstat["size"] and lstat["mtime_ns"] == rstat["mtime_ns"]:
            continue
        if lstat["size"] == rstat["size"]:
            equal_size_diff.append((lrel, rrel))
        elif lstat["size"] < rstat["size"]:
            prefix_checks_remote.append((lrel, rrel, lstat["size"]))
        else:
            prefix_checks_local.append((lrel, rrel, rstat["size"]))

    equal_local_hashes = {lrel: hash_local(lrel) for lrel, _ in equal_size_diff if lrel != active_rel}
    equal_remote_hashes = hash_remote_many([(rrel, 0) for _, rrel in equal_size_diff])

    # Shorter local vs longer remote: local full hash vs remote prefix hash.
    local_prefix_hashes = {lrel: hash_local(lrel) for lrel, _, _ in prefix_checks_remote}
    remote_prefix_hashes = hash_remote_many([(rrel, limit) for _, rrel, limit in prefix_checks_remote])

    # Longer local vs shorter remote: local prefix hash vs remote full hash.
    remote_full_hashes = hash_remote_many([(rrel, 0) for _, rrel, _ in prefix_checks_local])
    local_prefix_only_hashes = {
        lrel: hash_local(lrel, limit)
        for lrel, _, limit in prefix_checks_local
    }

    decisions: dict[tuple[str, str], str] = {}
    for lrel, rrel in equal_size_diff:
        if lrel == active_rel:
            continue
        if equal_local_hashes[lrel] == equal_remote_hashes[(rrel, 0)]:
            decisions[(lrel, rrel)] = "same"
        else:
            decisions[(lrel, rrel)] = "conflict"
    for lrel, rrel, limit in prefix_checks_remote:
        if local_prefix_hashes[lrel] == remote_prefix_hashes[(rrel, limit)]:
            decisions[(lrel, rrel)] = "pull"
        else:
            decisions[(lrel, rrel)] = "conflict"
    for lrel, rrel, limit in prefix_checks_local:
        if local_prefix_only_hashes[lrel] == remote_full_hashes[(rrel, 0)]:
            decisions[(lrel, rrel)] = "push"
        else:
            decisions[(lrel, rrel)] = "conflict"

    for lrel, rrel in pairs:
        if lrel is not None and lrel == active_rel:
            skipped_active.append(lrel)
            continue
        if lrel is not None and rrel is None:
            to_push.append((lrel, lrel))
        elif lrel is None and rrel is not None:
            to_pull.append((rrel, rrel))
        else:
            assert lrel is not None and rrel is not None
            decision = decisions.get((lrel, rrel), "same")
            if decision == "pull":
                to_pull.append((rrel, lrel))
            elif decision == "push":
                to_push.append((lrel, rrel))
            elif decision == "conflict":
                conflict_rel = unique_conflict_path(local_root, rrel, host_label)
                conflicts.append((lrel, rrel, conflict_rel))
                to_push.append((conflict_rel, conflict_rel))
                to_pull.append((rrel, lrel))

    print(
        f"Pi sessions sync: pull={len(to_pull)} push={len(to_push)} "
        f"conflicts={len(conflicts)} skipped_active={len(skipped_active)}"
    )
    for rel in skipped_active:
        print(f"  skipped active session: {rel}")
    for rel in skipped_case_variants:
        print(f"  skipped case-variant: {rel}")
    for src_rel, dest_rel in to_pull:
        print(f"  pull: {src_rel if src_rel == dest_rel else f'{src_rel} -> {dest_rel}'}")
    for src_rel, dest_rel in to_push:
        print(f"  push: {src_rel if src_rel == dest_rel else f'{src_rel} -> {dest_rel}'}")
    for lrel, _, conflict_rel in conflicts:
        print(f"  conflict: {lrel} preserved as {conflict_rel}")

    if args.dry_run:
        return 0

    # Resolve conflicts locally first: keep the hub copy canonical and preserve
    # the local diverged file as a conflict copy, which is also pushed to the hub.
    for lrel, _, conflict_rel in conflicts:
        local_file = local_root / lrel
        conflict_abs = local_root / conflict_rel
        conflict_abs.parent.mkdir(parents=True, exist_ok=True)
        if not conflict_abs.exists():
            os.replace(local_file, conflict_abs)
        elif sha256_file(conflict_abs) == sha256_file(local_file):
            local_file.unlink()
        else:
            # The differing backup already exists and cannot be replaced safely.
            raise SystemExit(f"conflict backup already exists with different content: {conflict_abs}")

    pulls_same = [src for src, dest in to_pull if src == dest]
    pulls_rename = [(src, dest) for src, dest in to_pull if src != dest]
    pushes_same = [src for src, dest in to_push if src == dest]
    pushes_rename = [(src, dest) for src, dest in to_push if src != dest]

    if remote:
        hub_spec = f"{hub_host}:{hub_path}/"
        local_spec = str(local_root) + "/"
        rsync_files(hub_spec, local_spec, pulls_same, remote=True, dry_run=False, jobs=args.jobs)
        for src, dest in pulls_rename:
            rsync_single(hub_spec, local_spec, src, dest, remote=True, dry_run=False)
        rsync_files(local_spec, hub_spec, pushes_same, remote=True, dry_run=False, jobs=args.jobs)
        for src, dest in pushes_rename:
            rsync_single(local_spec, hub_spec, src, dest, remote=True, dry_run=False)
    else:
        hub_spec = str(Path(hub_path).resolve()) + "/"
        local_spec = str(local_root) + "/"
        rsync_files(hub_spec, local_spec, pulls_same, remote=False, dry_run=False, jobs=args.jobs)
        for src, dest in pulls_rename:
            rsync_single(hub_spec, local_spec, src, dest, remote=False, dry_run=False)
        rsync_files(local_spec, hub_spec, pushes_same, remote=False, dry_run=False, jobs=args.jobs)
        for src, dest in pushes_rename:
            rsync_single(local_spec, hub_spec, src, dest, remote=False, dry_run=False)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
