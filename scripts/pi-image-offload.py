#!/usr/bin/env python3
"""Move inline image payloads out of Pi session JSONL files.

Pi stores every ImageContent block as full base64 in the session JSONL. A
session that reads screenshots grows by tens of megabytes; mirroring the
session mirrors all of it. This tool rewrites each image block into a small
text marker and stores the decoded bytes once in a content-addressed directory
next to the sessions (<sessions>/pi-images/<sha256>.<ext>). The companion Pi
extension pi/agent/extensions/image-offload.ts rehydrates markers before each
LLM request and does the same for new messages.

Default is a dry run. With --apply, each rewritten file is written to a temp
file, checked, and atomically renamed; original image bytes are verified in
the store before the rename. Markers are reversible: the blob contains the
exact original bytes. The session file named by PI_SESSION_FILE is skipped.
"""
from __future__ import annotations

import argparse
import base64
import binascii
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import time

MARKER_RE = re.compile(r"^\[pi-image sha256=([a-f0-9]{64}) mime=([^\s\]]+) bytes=(\d+)\]$")
STRICT_BASE64_RE = re.compile(r"^[A-Za-z0-9+/]*={0,2}$")
IMAGE_MIME_RE = re.compile(r"^image/[a-z0-9.+-]+$")
IMAGE_EXTENSIONS = {
    "image/png": "png",
    "image/jpeg": "jpg",
    "image/jpg": "jpg",
    "image/webp": "webp",
    "image/gif": "gif",
    "image/bmp": "bmp",
    "image/svg+xml": "svg",
}
# Keep these in sync with pi/agent/extensions/image-offload.ts.
SKIP_DIR_GLOBS = ("pi-images",)


def extension_for_mime(mime: str) -> str:
    normalized = mime.split(";", 1)[0].strip().lower()
    return IMAGE_EXTENSIONS.get(normalized, "img")


def sniff_mime(raw: bytes) -> str | None:
    """Identify the format from magic bytes.

    A few tool results carry an image block without `mimeType`; the model still
    needs a real media type when the block is rehydrated, and the store names the
    blob by extension.
    """
    if raw.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if raw.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if raw.startswith((b"GIF87a", b"GIF89a")):
        return "image/gif"
    if raw[:4] == b"RIFF" and raw[8:12] == b"WEBP":
        return "image/webp"
    if raw.startswith(b"BM"):
        return "image/bmp"
    if raw.lstrip().startswith(b"<svg") or b"<svg" in raw[:512]:
        return "image/svg+xml"
    return None


def decode_base64_strict(data: str) -> bytes | None:
    if not data or len(data) % 4 != 0 or not STRICT_BASE64_RE.match(data):
        return None
    try:
        raw = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError):
        return None
    return raw or None


def ref_for(data: str, mime_type: str | None) -> tuple[str, bytes, str] | None:
    raw = decode_base64_strict(data)
    if raw is None:
        return None
    mime = (mime_type or "").split(";", 1)[0].strip().lower()
    if not IMAGE_MIME_RE.match(mime):
        sniffed = sniff_mime(raw)
        if sniffed is None:
            return None
        mime = sniffed
    sha = hashlib.sha256(raw).hexdigest()
    return sha, raw, mime


def marker_for(sha: str, mime: str, size: int) -> str:
    return f"[pi-image sha256={sha} mime={mime} bytes={size}]"


def blob_path(store: Path, sha: str, mime: str) -> Path:
    return store / f"{sha}.{extension_for_mime(mime)}"


def ensure_blob(store: Path, sha: str, raw: bytes, mime: str) -> Path:
    target = blob_path(store, sha, mime)
    if target.is_file() and target.stat().st_size == len(raw):
        return target
    store.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{sha}.", suffix=".tmp", dir=store)
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(raw)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, target)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise
    if target.stat().st_size != len(raw):
        raise OSError(f"stored blob {target} has wrong size")
    return target


class Stats:
    def __init__(self) -> None:
        self.files = 0
        self.files_changed = 0
        self.images = 0
        self.before_bytes = 0
        self.after_bytes = 0
        self.store_added: dict[str, int] = {}
        self.skipped_bad = 0
        self.skipped_files: list[str] = []


def transform_content(content: list, store: Path, stats: Stats, apply: bool, seen: dict[str, int]) -> tuple[list, bool]:
    changed = False
    out: list = []
    for block in content:
        if isinstance(block, dict) and block.get("type") == "image" and isinstance(block.get("data"), str):
            ref = ref_for(block["data"], block.get("mimeType"))
            if ref is not None:
                sha, raw, mime = ref
                if sha not in seen:
                    seen[sha] = len(raw)
                    stats.store_added[sha] = len(raw)
                if apply:
                    ensure_blob(store, sha, raw, mime)
                out.append({"type": "text", "text": marker_for(sha, mime, len(raw))})
                stats.images += 1
                changed = True
                continue
            stats.skipped_bad += 1
        out.append(block)
    return out, changed


def transform_entry(entry: dict, store: Path, stats: Stats, apply: bool, seen: dict[str, int]) -> bool:
    changed = False
    if entry.get("type") == "message" and isinstance(entry.get("message"), dict):
        message = entry["message"]
        content = message.get("content")
        if isinstance(content, list):
            new_content, content_changed = transform_content(content, store, stats, apply, seen)
            if content_changed:
                message["content"] = new_content
                changed = True
    elif entry.get("type") == "custom_message":
        content = entry.get("content")
        if isinstance(content, list):
            new_content, content_changed = transform_content(content, store, stats, apply, seen)
            if content_changed:
                entry["content"] = new_content
                changed = True
    return changed


def verify_markers(line: str, store: Path) -> None:
    entry = json.loads(line)
    containers = []
    if entry.get("type") == "message" and isinstance(entry.get("message"), dict):
        containers.append(entry["message"].get("content"))
    elif entry.get("type") == "custom_message":
        containers.append(entry.get("content"))
    for content in containers:
        if not isinstance(content, list):
            continue
        for block in content:
            if not isinstance(block, dict) or block.get("type") != "text":
                continue
            match = MARKER_RE.match(block.get("text", ""))
            if not match:
                continue
            sha, mime, size = match.groups()
            blob = blob_path(store, sha, mime)
            if not blob.is_file() or blob.stat().st_size != int(size):
                raise OSError(f"marker references missing or wrong-size blob {blob}")


def process_file(path: Path, store: Path, stats: Stats, apply: bool, seen: dict[str, int]) -> None:
    stats.files += 1
    stat = path.stat()
    before = after = 0
    changed_any = False
    mode = stat.st_mode & 0o7777
    tmp: Path | None = None
    out = None
    try:
        if apply:
            fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
            tmp = Path(tmp_name)
            out = os.fdopen(fd, "wb")
        with path.open("rb") as handle:
            for raw in handle:
                before += len(raw)
                if b"image" not in raw:
                    written = raw
                else:
                    try:
                        entry = json.loads(raw.decode("utf-8"), strict=False)
                    except (UnicodeDecodeError, json.JSONDecodeError):
                        entry = None
                    if isinstance(entry, dict) and transform_entry(entry, store, stats, apply, seen):
                        written = json.dumps(entry, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n"
                        changed_any = True
                    else:
                        written = raw
                after += len(written)
                if out is not None:
                    out.write(written)
        stats.before_bytes += before
        stats.after_bytes += after
        if not changed_any:
            if out is not None:
                out.close()
                out = None
                tmp.unlink(missing_ok=True)
                tmp = None
            return
        stats.files_changed += 1
        if out is None:
            return
        out.flush()
        os.fsync(out.fileno())
        out.close()
        out = None
        os.chmod(tmp, mode)
        with tmp.open("rb") as handle:
            for line in handle:
                if b"pi-image sha256=" not in line:
                    continue
                verify_markers(line.decode("utf-8"), store)
        os.replace(tmp, path)
    except BaseException:
        if out is not None:
            out.close()
        if tmp is not None:
            tmp.unlink(missing_ok=True)
        raise


def is_excluded_dir(name: str) -> bool:
    if name.startswith("."):
        return True
    return any(fnmatch.fnmatch(name, pattern) for pattern in SKIP_DIR_GLOBS)


def iter_session_files(root: Path):
    if root.is_file():
        if not root.is_symlink():
            yield root
        return
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = sorted(name for name in dirnames if not is_excluded_dir(name))
        for name in sorted(filenames):
            if not name.endswith(".jsonl"):
                continue
            path = Path(dirpath) / name
            if path.is_symlink() or not path.is_file():
                continue
            if any(fnmatch.fnmatch(name, pattern) for pattern in ("*.tmp", "*.part")):
                continue
            yield path


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    default_root = Path(
        os.environ.get(
            "PI_CODING_AGENT_SESSION_DIR",
            str(Path(os.environ.get("PI_CODING_AGENT_DIR", str(Path.home() / ".pi" / "agent"))) / "sessions"),
        )
    )
    parser.add_argument("paths", nargs="*", type=Path, help="session files or directories (default: session root)")
    parser.add_argument("--store", type=Path, help="image blob directory (default: <root>/pi-images)")
    parser.add_argument("--apply", action="store_true", help="rewrite files (default: dry run)")
    parser.add_argument("--no-skip-active", action="store_true", help="also process PI_SESSION_FILE")
    parser.add_argument(
        "--skip-recent",
        type=float,
        default=0.0,
        metavar="MINUTES",
        help="leave alone any session modified within the last MINUTES (a live Pi appends often)",
    )
    parser.add_argument(
        "--skip",
        action="append",
        default=[],
        metavar="PATH",
        help="session file (or glob) to leave alone, e.g. a session another process has open; repeatable",
    )
    args = parser.parse_args(argv)

    roots = args.paths or [default_root]
    store = args.store
    if store is None:
        base = roots[0].parent if roots[0].is_file() else roots[0]
        store = base / "pi-images"
    active = None if args.no_skip_active else os.environ.get("PI_SESSION_FILE")
    active_path = Path(active).resolve() if active else None
    skip_names = [pattern for pattern in args.skip if pattern]
    recent_window = args.skip_recent * 60.0

    stats = Stats()
    seen: dict[str, int] = {}
    for root in roots:
        if not root.exists():
            print(f"error: {root} does not exist", file=sys.stderr)
            return 2
        for path in iter_session_files(root):
            if active_path is not None and path.resolve() == active_path:
                stats.skipped_files.append(str(path))
                continue
            if any(fnmatch.fnmatch(path.name, pattern) or fnmatch.fnmatch(str(path), pattern) for pattern in skip_names):
                stats.skipped_files.append(str(path))
                continue
            if recent_window > 0 and time.time() - path.stat().st_mtime < recent_window:
                stats.skipped_files.append(str(path))
                continue
            try:
                process_file(path, store, stats, args.apply, seen)
            except Exception as exc:  # noqa: BLE001 - report the file and continue
                print(f"error: {path}: {exc}", file=sys.stderr)
                return 1

    mode = "applied" if args.apply else "dry-run"
    saved = stats.before_bytes - stats.after_bytes
    store_bytes = sum(stats.store_added.values())
    print(f"{mode}: scanned {stats.files} session files, rewrote {stats.files_changed}")
    print(f"  images replaced: {stats.images} (unparsed image blocks left in place: {stats.skipped_bad})")
    print(f"  session bytes: {stats.before_bytes} -> {stats.after_bytes} (saved {saved})")
    print(f"  image store: {len(stats.store_added)} unique blobs, {store_bytes} bytes ({store})")
    if stats.skipped_files:
        print(f"  skipped (active, recent or --skip): {len(stats.skipped_files)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
