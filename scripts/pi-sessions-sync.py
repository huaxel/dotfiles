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

A real run holds a lock file inside the hub directory so two machines cannot
merge into it at once. The holder refreshes the lock while it runs, so a merge
longer than --lock-timeout is not stolen; a lock left behind by a killed run is
broken once it is older than --lock-timeout, and --break-lock breaks it
immediately.

Example:
    scripts/pi-sessions-sync.py --hub fram:/home/juan/dotfiles/pi/agent/sessions --dry-run
"""
from __future__ import annotations

import argparse
import atexit
import base64
from concurrent.futures import ThreadPoolExecutor
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import shlex
import signal
import socket
import subprocess
import sys
import threading
import time

DEFAULT_HUB = "fram:/home/juan/dotfiles/pi/agent/sessions"
LOCK_NAME = ".pi-sessions-sync.lock"
EXCLUDE_GLOBS = (
    "*.shepherdr-*",
    ".last-cleanup",
    ".DS_Store",
    "*.tmp",
    "*.part",
    LOCK_NAME,
    LOCK_NAME + ".stale-*",
)
SSH_OPTIONS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15"]
CHUNK_SIZE = 1024 * 1024


def ssh_command() -> list[str]:
    """Command prefix that opens an SSH connection (PI_SESSIONS_SSH overrides
    the binary; see pi_sessions_lib.ssh_command for why)."""
    override = os.environ.get("PI_SESSIONS_SSH")
    return shlex.split(override) if override else ["ssh"]


def rsync_remote_shell() -> str:
    return " ".join(shlex.quote(item) for item in [*ssh_command(), *SSH_OPTIONS])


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
import time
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
elif REQUEST["op"] == "lock_status":
    lock = Path(REQUEST["path"])
    try:
        age = int(time.time() - lock.stat().st_mtime)
    except OSError:
        RESULT = {"held": False}
    else:
        try:
            holder = lock.read_text(encoding="utf-8", errors="replace").strip()
        except OSError:
            holder = ""
        RESULT = {"held": True, "holder": holder, "age": age}
elif REQUEST["op"] == "lock":
    lock = Path(REQUEST["path"])
    info = REQUEST["info"]
    try:
        fd = os.open(str(lock), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except FileExistsError:
        try:
            age = int(time.time() - lock.stat().st_mtime)
        except OSError:
            age = 0
        if REQUEST["force"] or age > REQUEST["stale_seconds"]:
            # Renaming is atomic, so two runs cannot both break the same lock.
            aside = lock.with_name(f"{lock.name}.stale-{os.getpid()}-{time.time_ns()}")
            try:
                os.rename(lock, aside)
            except OSError:
                RESULT = {"acquired": False, "holder": "another run took the stale lock",
                          "age": age}
            else:
                try:
                    taken_age = time.time() - aside.stat().st_mtime
                except OSError:
                    taken_age = 0
                if taken_age <= REQUEST["stale_seconds"] and not REQUEST["force"]:
                    # The moved file was a fresh lock another run wrote after
                    # the age check. Restore it; exclusive create means a third
                    # racer at the path is never clobbered.
                    try:
                        content = aside.read_bytes()
                    except OSError:
                        content = b""
                    try:
                        fd = os.open(str(lock), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
                    except OSError:
                        pass
                    else:
                        try:
                            os.write(fd, content)
                        finally:
                            os.close(fd)
                    try:
                        os.unlink(aside)
                    except OSError:
                        pass
                    RESULT = {"acquired": False, "holder": "another run took the stale lock",
                              "age": age}
                else:
                    try:
                        os.unlink(aside)
                    except OSError:
                        pass
                    try:
                        fd = os.open(str(lock), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
                    except OSError:
                        RESULT = {"acquired": False,
                                  "holder": "another run took the stale lock", "age": age}
                    else:
                        try:
                            os.write(fd, info.encode())
                        finally:
                            os.close(fd)
                        RESULT = {"acquired": True,
                                  "stale": age > REQUEST["stale_seconds"] and not REQUEST["force"]}
        else:
            try:
                holder = lock.read_text(encoding="utf-8", errors="replace").strip()
            except OSError:
                holder = ""
            RESULT = {"acquired": False, "holder": holder, "age": age}
    else:
        os.write(fd, info.encode())
        os.close(fd)
        RESULT = {"acquired": True, "stale": False}
elif REQUEST["op"] == "lock_refresh":
    lock = Path(REQUEST["path"])
    info = REQUEST["info"]
    try:
        holder = lock.read_text(encoding="utf-8", errors="replace")
    except OSError:
        RESULT = {"refreshed": False, "reason": "missing"}
    else:
        if info not in holder:
            RESULT = {"refreshed": False, "reason": "held by another run",
                      "holder": holder.strip()}
        else:
            try:
                os.utime(lock, None)
            except OSError:
                RESULT = {"refreshed": False, "reason": "missing"}
            else:
                RESULT = {"refreshed": True}
elif REQUEST["op"] == "unlock":
    lock = Path(REQUEST["path"])
    info = REQUEST["info"]
    try:
        holder = lock.read_text(encoding="utf-8", errors="replace")
    except OSError:
        RESULT = {"released": False, "reason": "missing"}
    else:
        if REQUEST["force"] or info in holder:
            lock.unlink()
            RESULT = {"released": True}
        else:
            RESULT = {"released": False, "reason": "held by another run", "holder": holder.strip()}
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
            [*ssh_command(), *SSH_OPTIONS, host, "python3", "-"],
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


def lock_info(host_label: str) -> str:
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    return f"pid={os.getpid()} host={host_label} started={stamp}"


def local_lock_status(path: Path) -> dict:
    try:
        age = int(time.time() - path.stat().st_mtime)
    except OSError:
        return {"held": False}
    try:
        holder = path.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        holder = ""
    return {"held": True, "holder": holder, "age": age}


def restore_aside(path: Path, aside: Path) -> None:
    """Put a fresh lock back after taking it aside by mistake.

    A third racer may have created a new lock at the path since the rename, so
    restoring uses an exclusive create: it fills an empty path but never
    clobbers the new holder's lock.
    """
    try:
        content = aside.read_bytes()
    except OSError:
        content = b""
    try:
        fd = os.open(str(path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except OSError:
        pass
    else:
        try:
            os.write(fd, content)
        finally:
            os.close(fd)
    try:
        os.unlink(aside)
    except OSError:
        pass


def steal_lock(path: Path, info: str, stale_seconds: int, force: bool = False) -> bool:
    """Take an expired lock, so that only one run of many can win.

    Writing the lock file again cannot be atomic: two runs that both judged it
    expired would both write and both believe they hold it. Renaming it aside is
    atomic, so only one racer can move a given lock; the loser finds no source.

    The age is then re-read from the file that was moved, because a racer may
    have judged the lock stale before another run replaced it: in that case the
    file just taken aside is the winner's fresh lock, and it is put back rather
    than stolen a second time.
    """
    aside = path.with_name(f"{path.name}.stale-{os.getpid()}-{time.time_ns()}")
    try:
        os.rename(path, aside)
    except OSError:
        return False
    if not force:
        try:
            taken_age = time.time() - aside.stat().st_mtime
        except OSError:
            taken_age = 0
        if taken_age <= stale_seconds:
            restore_aside(path, aside)
            return False
    try:
        os.unlink(aside)
    except OSError:
        pass
    try:
        fd = os.open(str(path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except FileExistsError:
        return False
    os.write(fd, info.encode())
    os.close(fd)
    return True


def local_lock_acquire(path: Path, info: str, stale_seconds: int, force: bool) -> dict:
    try:
        fd = os.open(str(path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except FileExistsError:
        status = local_lock_status(path)
        age = status.get("age", 0)
        if force or age > stale_seconds:
            if steal_lock(path, info, stale_seconds, force):
                return {"acquired": True, "stale": age > stale_seconds and not force}
            return {"acquired": False, "holder": "another run took the stale lock", "age": age}
        return {"acquired": False, "holder": status.get("holder", ""), "age": age}
    os.write(fd, info.encode())
    os.close(fd)
    return {"acquired": True, "stale": False}


def local_lock_refresh(path: Path, info: str) -> dict:
    try:
        holder = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return {"refreshed": False, "reason": "missing"}
    if info not in holder:
        return {"refreshed": False, "reason": "held by another run", "holder": holder.strip()}
    try:
        os.utime(path, None)
    except OSError:
        return {"refreshed": False, "reason": "missing"}
    return {"refreshed": True}


def local_lock_release(path: Path, info: str, force: bool) -> dict:
    status = local_lock_status(path)
    if not status.get("held"):
        return {"released": False, "reason": "missing"}
    if force or info in status.get("holder", ""):
        try:
            path.unlink()
        except OSError:
            return {"released": False, "reason": "unlink failed"}
        return {"released": True}
    return {"released": False, "reason": "held by another run", "holder": status.get("holder", "")}


def install_termination_handlers(release) -> None:
    """Release the hub lock when the run is interrupted.

    atexit covers a normal exit and SystemExit, but not SIGTERM or Ctrl-C, and a
    run killed mid-transfer would otherwise park the lock until it goes stale.
    """

    def handler(signum, _frame):
        release()
        raise SystemExit(128 + signum)

    for name in ("SIGTERM", "SIGINT", "SIGHUP"):
        sig = getattr(signal, name, None)
        if sig is None:
            continue
        try:
            signal.signal(sig, handler)
        except (OSError, ValueError):
            pass


def start_lock_heartbeat(dispatch, state: dict, stale_seconds: int,
                         interval: float | None = None) -> threading.Event | None:
    """Keep a held hub lock fresh so a long merge is not stolen as stale."""
    if stale_seconds <= 0:
        return None
    stopper = threading.Event()
    if interval is None:
        interval = max(1, min(60, stale_seconds // 3))

    def beat() -> None:
        while not stopper.wait(interval):
            try:
                refreshed = dispatch("refresh", False)
            except (SystemExit, OSError) as exc:
                print(f"warning: hub lock refresh failed: {exc}", file=sys.stderr)
                return
            if not refreshed.get("refreshed"):
                if state["held"]:
                    print("warning: hub lock is no longer held by this run: "
                          f"{refreshed.get('reason', 'unknown')}", file=sys.stderr)
                return

    threading.Thread(target=beat, name="hub-lock-heartbeat", daemon=True).start()
    state["stop_heartbeat"] = stopper
    return stopper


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


def rsync_files(source: str, destination: str, relpaths: list[str], remote: bool, dry_run: bool,
                jobs: int = 1, io_timeout: int = 300) -> None:
    if not relpaths:
        return

    def run_chunk(chunk: list[str]) -> None:
        if not chunk:
            return
        args = ["rsync", "-a", "--append-verify", "--partial", "--compress",
                f"--timeout={io_timeout}", "--files-from=-"]
        if remote:
            args.extend(["-e", rsync_remote_shell()])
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


def rsync_single(source: str, destination: str, src_rel: str, dest_rel: str, remote: bool, dry_run: bool,
                 io_timeout: int = 300) -> None:
    args = ["rsync", "-a", "--append-verify", "--partial", "--compress", f"--timeout={io_timeout}"]
    if remote:
        args.extend(["-e", rsync_remote_shell()])
    if dry_run:
        args.append("--dry-run")
    args.extend([source + src_rel, destination + dest_rel])
    completed = subprocess.run(args, text=True, capture_output=True, check=False)
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise SystemExit(f"rsync failed: {detail}")


def parse_hub(value: str) -> tuple[bool, str, str]:
    # A Windows drive path is local: splitting "C:\\dir" on the colon would make
    # host "C" and send every local hub through ssh.
    drive = len(value) > 2 and value[0].isalpha() and value[1] == ":" and value[2] in "\\/"
    if ":" in value and not value.startswith("/") and not value.startswith(".") and not drive:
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
    parser.add_argument("--push-only", action="store_true",
                        help="only send files to the hub; never copy hub-only files down "
                             "(a conflict still restores the hub copy of that one path)")
    parser.add_argument("--lock-timeout", type=int, default=3600,
                        help="seconds after which a hub lock left by a killed run is broken "
                         "(default: 3600, above the longest plausible merge)")
    parser.add_argument("--break-lock", action="store_true",
                        help="break a hub lock immediately, even when another run may hold it")
    parser.add_argument("--io-timeout", type=int, default=300,
                        help="seconds an rsync transfer may stall before it aborts (default: 300)")
    args = parser.parse_args(argv)
    if args.jobs < 1 or args.jobs > 16:
        raise SystemExit("--jobs must be between 1 and 16")
    if args.lock_timeout < 0:
        raise SystemExit("--lock-timeout must not be negative")
    if args.io_timeout < 0:
        raise SystemExit("--io-timeout must not be negative")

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

    # A real run takes the hub lock so two machines cannot merge into it at once.
    # The lock lives inside the hub directory, which is where both writers agree,
    # and the manifest skips it by name.
    lock_path = f"{hub_path.rstrip('/')}/{LOCK_NAME}"
    info = lock_info(host_label)
    lock_state = {"held": False, "stop_heartbeat": None}

    def dispatch_lock(op: str, force: bool) -> dict:
        request = {"op": "lock_refresh" if op == "refresh" else op,
                   "root": hub_path, "path": lock_path, "info": info,
                   "stale_seconds": args.lock_timeout, "force": force}
        if remote:
            return remote_request(hub_host, request)
        if op == "lock":
            return local_lock_acquire(Path(lock_path), info, args.lock_timeout, force)
        if op == "refresh":
            return local_lock_refresh(Path(lock_path), info)
        if op == "unlock":
            return local_lock_release(Path(lock_path), info, force)
        return local_lock_status(Path(lock_path))

    def release_lock() -> None:
        if not lock_state["held"]:
            return
        lock_state["held"] = False
        stopper = lock_state["stop_heartbeat"]
        if stopper is not None:
            stopper.set()
            lock_state["stop_heartbeat"] = None
        try:
            released = dispatch_lock("unlock", False)
        except SystemExit as exc:
            print(f"warning: could not release the hub lock: {exc}", file=sys.stderr)
            return
        if not released.get("released"):
            print(f"warning: hub lock not released: {released.get('reason')}", file=sys.stderr)

    if args.dry_run:
        status = dispatch_lock("lock_status", False)
        if status.get("held"):
            print(
                f"warning: hub lock held for {status.get('age', 0)}s by "
                f"{status.get('holder') or 'an unknown run'}; a real sync would wait",
                file=sys.stderr,
            )
    else:
        acquired = dispatch_lock("lock", args.break_lock)
        if not acquired.get("acquired"):
            raise SystemExit(
                f"hub lock is held for {acquired.get('age', 0)}s by "
                f"{acquired.get('holder') or 'another run'}; wait for it, or pass --break-lock "
                "if that run died"
            )
        if acquired.get("stale"):
            print("warning: broke a stale hub lock left by a killed run", file=sys.stderr)
        lock_state["held"] = True
        atexit.register(release_lock)
        install_termination_handlers(release_lock)
        start_lock_heartbeat(dispatch_lock, lock_state, args.lock_timeout)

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

    held: list[tuple[str, str]] = []
    if args.push_only:
        # A staged contributor should send its sessions up without pulling the
        # whole archive down into a directory that is thrown away afterwards.
        # The hub copy of a conflicting path is still restored, because the local
        # copy was renamed to <file>.conflict-<host> and this path would be lost.
        keep = {rrel for _, rrel, _ in conflicts}
        held = [pair for pair in to_pull if pair[0] not in keep]
        to_pull = [pair for pair in to_pull if pair[0] in keep]

    print(
        f"Pi sessions sync: pull={len(to_pull)} push={len(to_push)} "
        f"conflicts={len(conflicts)} skipped_active={len(skipped_active)}"
    )
    if held:
        print(f"  holding {len(held)} hub file(s) back (push-only)")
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
        rsync_files(hub_spec, local_spec, pulls_same, remote=True, dry_run=False, jobs=args.jobs,
                    io_timeout=args.io_timeout)
        for src, dest in pulls_rename:
            rsync_single(hub_spec, local_spec, src, dest, remote=True, dry_run=False, io_timeout=args.io_timeout)
        rsync_files(local_spec, hub_spec, pushes_same, remote=True, dry_run=False, jobs=args.jobs,
                    io_timeout=args.io_timeout)
        for src, dest in pushes_rename:
            rsync_single(local_spec, hub_spec, src, dest, remote=True, dry_run=False, io_timeout=args.io_timeout)
    else:
        hub_spec = str(Path(hub_path).resolve()) + "/"
        local_spec = str(local_root) + "/"
        rsync_files(hub_spec, local_spec, pulls_same, remote=False, dry_run=False, jobs=args.jobs,
                    io_timeout=args.io_timeout)
        for src, dest in pulls_rename:
            rsync_single(hub_spec, local_spec, src, dest, remote=False, dry_run=False, io_timeout=args.io_timeout)
        rsync_files(local_spec, hub_spec, pushes_same, remote=False, dry_run=False, jobs=args.jobs,
                    io_timeout=args.io_timeout)
        for src, dest in pushes_rename:
            rsync_single(local_spec, hub_spec, src, dest, remote=False, dry_run=False, io_timeout=args.io_timeout)
    release_lock()
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
