#!/usr/bin/env python3
"""Stage skill catalogs from an offline bundle or a pinned local Git snapshot."""

import argparse
import gzip
import hashlib
import io
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[1]
CATALOG_COMMIT = "8a15e103894550c1e26e1d23953b323cf37360a6"
CATALOGS = ("skills/modern-web-guidance", "skills/synced")
# Vendor skills promoted to locally maintained top-level copies are omitted from
# the pinned hydration so their top-level SKILL.md stays the single canonical copy.
LOCAL_OVERRIDES = ("web-artifacts-builder",)
COMPONENT = re.compile(r"[A-Za-z0-9_.-]+")
WINDOWS_DEVICE = re.compile(r"(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?", re.I)


def members(archive):
    """Accept only regular files and directories at portable catalog paths."""
    entries = {}
    for member in archive:
        name = member.name
        if name == "skills" or name in CATALOGS:
            allowed = member.isdir()
        else:
            allowed = any(name.startswith(f"{root}/") for root in CATALOGS)
        if not allowed or member.type not in (tarfile.DIRTYPE, tarfile.REGTYPE):
            raise ValueError(f"unexpected archive entry: {name!r}")
        if any(
            not COMPONENT.fullmatch(part)
            or part.endswith(".")
            or WINDOWS_DEVICE.fullmatch(part)
            for part in name.split("/")
        ):
            raise ValueError(f"non-portable archive path: {name!r}")
        key = name.lower()
        if key in entries:
            raise ValueError(f"duplicate archive path: {name!r}")
        entries[key] = member
    for member in entries.values():
        parent = str(PurePosixPath(member.name).parent)
        if parent == ".":
            continue
        directory = entries.get(parent.lower())
        if directory is None or not directory.isdir() or directory.name != parent:
            raise ValueError(f"missing archive directory: {parent!r}")
    for root in CATALOGS:
        if not any(
            m.isreg() and m.name.startswith(f"{root}/") and m.name.endswith("/SKILL.md")
            for m in entries.values()
        ):
            raise ValueError(f"missing skills in {root}")
    return sorted(entries.values(), key=lambda entry: entry.name)


def is_local_override(path: str) -> bool:
    parts = path.split("/")
    return (
        len(parts) >= 4
        and parts[0] == "skills"
        and parts[1] == "synced"
        and parts[3] in LOCAL_OVERRIDES
    )


def archive_specs():
    specs = list(CATALOGS)
    for name in LOCAL_OVERRIDES:
        specs.append(f":(exclude,glob)skills/synced/*/{name}/**")
    return specs


def git_archive(root, ref):
    # Never fetch implicitly from a partial clone. A full local snapshot works offline.
    env = {**os.environ, "GIT_NO_LAZY_FETCH": "1", "GIT_NO_REPLACE_OBJECTS": "1"}
    commit = subprocess.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}"],
        cwd=root, env=env, text=True,
    ).strip()
    return subprocess.check_output(
        ["git", "archive", "--format=tar", commit, "--", *archive_specs()], cwd=root, env=env,
    )


def pack(root, ref, output):
    payload = git_archive(root, ref)
    with tarfile.open(fileobj=io.BytesIO(payload), mode="r:") as archive:
        members(archive)
    data = gzip.compress(payload, mtime=0)
    with output.open("xb") as stream:
        stream.write(data)
    return hashlib.sha256(data).hexdigest()


def extract(archive, destination, *, merge=False):
    entries = members(archive)
    if merge:
        pending = []
        for member in entries:
            path = destination / member.name
            if not path.exists() and not path.is_symlink():
                pending.append(member)
                continue
            if path.is_symlink() or path.resolve() != path:
                raise FileExistsError(f"refusing to follow an existing catalog link: {path}")
            if member.isdir() and path.is_dir():
                continue
            if member.isreg() and path.is_file():
                with archive.extractfile(member) as source:
                    if path.read_bytes() == source.read():
                        continue
            raise FileExistsError(f"existing path differs from the pinned catalog; back it up before retrying: {path}")
        entries = pending
    created = []
    if not merge:
        destination.mkdir()  # An offline staging destination must not exist.
        created.append((destination, True))
    try:
        for member in entries:
            path = destination / member.name
            if member.isdir():
                path.mkdir()
                created.append((path, True))
            else:
                with archive.extractfile(member) as source, path.open("xb") as target:
                    created.append((path, False))
                    shutil.copyfileobj(source, target)
                path.chmod(0o755 if member.mode & 0o111 else 0o644)
    except BaseException:
        for path, is_dir in reversed(created):
            path.rmdir() if is_dir else path.unlink()
        raise


def restore(bundle, digest, destination):
    data = bundle.read_bytes()
    if not re.fullmatch(r"[0-9a-f]{64}", digest) or hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("skill bundle SHA-256 mismatch (expected a pinned lowercase digest)")
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
        extract(archive, destination)


def stage_git(repo, destination, *, merge=False):
    payload = git_archive(repo, CATALOG_COMMIT)
    with tarfile.open(fileobj=io.BytesIO(payload), mode="r:") as archive:
        extract(archive, destination, merge=merge)


def hydrate(checkout):
    checkout = checkout.resolve()
    stage_git(checkout, checkout, merge=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("pack", help="create a new bundle from a committed Git tree")
    build.add_argument("output", type=Path)
    build.add_argument("--ref", default=CATALOG_COMMIT)
    stage = commands.add_parser("restore", help="verify and stage a bundle in a new directory")
    stage.add_argument("bundle", type=Path)
    stage.add_argument("sha256")
    stage.add_argument("destination", type=Path)
    install = commands.add_parser("hydrate", help="restore absent catalogs from the pinned local Git commit")
    install.add_argument("--checkout", required=True, type=Path)
    args = parser.parse_args()
    try:
        if args.command == "pack":
            print(pack(ROOT, args.ref, args.output))
        elif args.command == "restore":
            restore(args.bundle, args.sha256, args.destination)
        else:
            try:
                hydrate(args.checkout)
            except subprocess.CalledProcessError:
                parser.exit(1, f"skill bundle: cannot read local commit {CATALOG_COMMIT}; use a full checkout\n")
    except (OSError, EOFError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as exc:
        parser.exit(1, f"skill bundle: {exc}\n")


if __name__ == "__main__":
    main()
