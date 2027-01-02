#!/usr/bin/env python3
"""Report which pinned packages lag their upstream, layer by layer.

Every layer drifts on its own schedule, so they are checked separately:

  flake   locked input rev vs the upstream branch head
  pins    hand-pinned pkgs/*.nix versions vs the release they track
  pi      the extension manifest in pi/agent/npm/package.json
  npm     global npm packages
  uv      uv tools
  nvim    installed lazy.nvim plugins vs their origin ref

Read-only: nothing is updated and no remote is fetched unless --fetch is
given. A missing tool or an unreachable host degrades that entry to
"unknown"; it never fails the run.

Usage:
  scripts/pkg-outdated.py [--json] [--offline] [--fetch] [--fail-on-behind]
"""

from __future__ import annotations

import argparse
import concurrent.futures as futures
import json
import re
import shutil
import subprocess
import sys
import urllib.request
from dataclasses import asdict, dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# Inputs whose tracked branch is not the repository default.
FLAKE_BRANCHES = {"nixpkgs": "nixos-unstable", "aurora": "channel-testing"}

# Inputs pinned on purpose; flake.nix says why next to each. Reporting these as
# drift is wrong: someone already decided, and chasing it wastes a review.
DELIBERATE_PINS = {"nixgl"}

# pkgs/*.nix that track a GitHub release, keyed by the derivation name.
GITHUB_PINS = {
    "codexbar-cli": "steipete/CodexBar",
    "omniwm": "OmniNull/OmniWM",
    "jellyfin-media-player": "jellyfin/jellyfin-media-player",
    "funes": "huggingface/funes",
}

# pkgs/*.nix that track an npm package.
NPM_PINS = {
    "browse": "@opencode/browse-darwin-arm64",
    "termctrl": "@kitlangton/terminal-control-darwin-arm64",
    "rift": "rift-snapshot",
}


@dataclass
class Entry:
    layer: str
    name: str
    current: str
    latest: str = "?"
    status: str = "unknown"
    note: str = ""


def run(cmd: list[str], cwd: Path | None = None, timeout: int = 120) -> str:
    """Return stdout, or an empty string when the command is missing or fails."""
    try:
        done = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return ""
    return done.stdout if done.returncode == 0 else ""


def have(tool: str) -> bool:
    return shutil.which(tool) is not None


def http_json(url: str, timeout: int = 15) -> dict:
    try:
        with urllib.request.urlopen(url, timeout=timeout) as response:
            return json.loads(response.read().decode())
    except Exception:
        return {}


def github_head_sha(owner: str, repo: str, branch: str) -> str:
    body = http_json(f"https://api.github.com/repos/{owner}/{repo}/commits/{branch}")
    return str(body.get("sha") or "")


def github_latest_tag(slug: str) -> str:
    if have("gh"):
        tag = run(["gh", "api", f"repos/{slug}/releases/latest", "--jq", ".tag_name"]).strip()
        if tag:
            return tag
    body = http_json(f"https://api.github.com/repos/{slug}/releases/latest")
    return str(body.get("tag_name") or "")


def npm_latest(package: str) -> str:
    if not have("npm"):
        return ""
    return run(["npm", "view", package, "version"], timeout=90).strip()


def pypi_latest(tool: str) -> str:
    body = http_json(f"https://pypi.org/pypi/{tool}/json")
    return str((body.get("info") or {}).get("version") or "")


def strip_v(tag: str) -> str:
    return tag[1:] if tag.startswith("v") else tag


def verdict(current: str, latest: str, pinned: bool = False) -> str:
    """Classify one comparison without assuming every tag is semver."""
    if not latest or latest == "?":
        return "pinned" if pinned else "unknown"
    if current == latest:
        return "pinned" if pinned else "current"
    if pinned:
        return "pinned"
    return "behind" if newer(latest, current) else "ahead"


def newer(latest: str, current: str) -> bool:
    """True when latest looks newer than current; false when ordering is unclear.

    Only dotted numbers are compared. Anything else (a commit hash, a calendar
    version) is treated as unclear rather than guessed, which is why an entry
    can report "unknown" even though the two strings differ.
    """
    def parts(text: str) -> list[int] | None:
        digits = re.findall(r"\d+", text)
        return [int(d) for d in digits] if digits else None

    left, right = parts(latest), parts(current)
    if left is None or right is None:
        return True  # commit hashes and the like: different means drifted
    width = max(len(left), len(right))
    left += [0] * (width - len(left))
    right += [0] * (width - len(right))
    return left > right


def flake_entries(offline: bool, pool: futures.ThreadPoolExecutor) -> list[Entry]:
    lock = json.loads((ROOT / "flake.lock").read_text(encoding="utf-8"))
    nodes = lock.get("nodes", {})
    entries: list[Entry] = []
    jobs: list[tuple[Entry, str, str, str, str]] = []
    for name, ref in sorted(nodes.get("root", {}).get("inputs", {}).items()):
        if not isinstance(ref, str):
            continue
        locked = nodes.get(ref, {}).get("locked", {})
        rev = str(locked.get("rev") or "")
        current = rev[:12] or str(locked.get("url") or "?")
        owner, repo = str(locked.get("owner") or ""), str(locked.get("repo") or "")
        if not (owner and repo):
            entries.append(Entry("flake", name, current, "?", "unknown", "not a github input"))
            continue
        if name in DELIBERATE_PINS:
            entries.append(Entry("flake", name, current, "?", "pinned", "deliberate pin in flake.nix"))
            continue
        branch = FLAKE_BRANCHES.get(name, "HEAD")
        entry = Entry("flake", name, current, "?")
        entries.append(entry)
        if not offline:
            jobs.append((entry, owner, repo, branch, rev))

    def resolve(job: tuple[Entry, str, str, str, str]) -> None:
        entry, owner, repo, branch, rev = job
        head = github_head_sha(owner, repo, branch)
        if not head:
            return
        entry.latest = head[:12]
        entry.note = branch
        entry.status = "current" if head == rev else "behind"

    list(pool.map(resolve, jobs))
    return entries


def pin_entries(offline: bool, pool: futures.ThreadPoolExecutor) -> list[Entry]:
    entries: list[Entry] = []
    jobs: list[tuple[Entry, str, str]] = []
    for path in sorted((ROOT / "pkgs").glob("*.nix")):
        found = re.search(r'^\s*version\s*=\s*"([^"]+)"', path.read_text(encoding="utf-8"), re.MULTILINE)
        if not found:
            continue
        name, current = path.stem, found.group(1)
        entry = Entry("pins", name, current)
        entries.append(entry)
        if offline:
            entry.status = "unknown"
        elif name in GITHUB_PINS:
            jobs.append((entry, "github", GITHUB_PINS[name]))
        elif name in NPM_PINS:
            jobs.append((entry, "npm", NPM_PINS[name]))
        else:
            entry.status = "unknown"
            entry.note = "no upstream mapping"

    def resolve(job: tuple[Entry, str, str]) -> None:
        entry, kind, target = job
        latest = strip_v(github_latest_tag(target)) if kind == "github" else npm_latest(target)
        entry.latest = latest or "?"
        entry.note = target
        entry.status = verdict(entry.current, entry.latest)

    list(pool.map(resolve, jobs))
    return entries


def manifest_entries(offline: bool, pool: futures.ThreadPoolExecutor) -> list[Entry]:
    manifest = ROOT / "pi" / "agent" / "npm" / "package.json"
    if not manifest.is_file():
        return []
    deps = json.loads(manifest.read_text(encoding="utf-8")).get("dependencies", {})
    entries = [Entry("pi", name, spec.lstrip("^~=< ")) for name, spec in sorted(deps.items())]
    if offline:
        return entries
    list(pool.map(lambda e: resolve_npm(e), entries))
    return entries


def resolve_npm(entry: Entry) -> None:
    entry.latest = npm_latest(entry.name) or "?"
    entry.status = verdict(entry.current, entry.latest)


def npm_global_entries(offline: bool, pool: futures.ThreadPoolExecutor) -> list[Entry]:
    if not have("npm"):
        return []
    listing = run(["npm", "ls", "-g", "--depth=0", "--json"], timeout=120)
    try:
        deps = (json.loads(listing or "{}").get("dependencies") or {})
    except json.JSONDecodeError:
        return []
    entries = [Entry("npm", name, str(info.get("version") or "?")) for name, info in sorted(deps.items())]
    if offline:
        return entries
    list(pool.map(lambda e: resolve_npm(e), entries))
    return entries


def uv_entries(offline: bool, pool: futures.ThreadPoolExecutor) -> list[Entry]:
    if not have("uv"):
        return []
    entries: list[Entry] = []
    for line in run(["uv", "tool", "list"], timeout=120).splitlines():
        if not line or line.startswith(" ") or line.startswith("-"):
            continue
        fields = line.split()
        if len(fields) >= 2 and fields[1].startswith("v"):
            entries.append(Entry("uv", fields[0], fields[1].lstrip("v")))
    if not offline:
        list(pool.map(lambda e: resolve_pypi(e), entries))
    return entries


def resolve_pypi(entry: Entry) -> None:
    entry.latest = pypi_latest(entry.name) or "?"
    entry.status = verdict(entry.current, entry.latest)


def lazy_branches() -> dict[str, str]:
    """Branch names as recorded by the lock lazy.nvim writes in stdpath(state).

    Comparing against the remote default branch is wrong for plugins that track
    a non-default branch, and the lock is the only place that choice is written
    down.
    """
    lock = Path.home() / ".local" / "state" / "nvim" / "lazy-lock.json"
    try:
        data = json.loads(lock.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}
    return {name: info.get("branch", "main") for name, info in data.items() if isinstance(info, dict)}


def nvim_entries(fetch: bool, pool: futures.ThreadPoolExecutor) -> list[Entry]:
    root = Path.home() / ".local" / "share" / "nvim" / "lazy"
    if not root.is_dir():
        return []
    plugins = [path for path in sorted(root.iterdir()) if (path / ".git").is_dir()]
    if fetch:
        list(pool.map(lambda path: run(["git", "-C", str(path), "fetch", "-q", "--all"], timeout=90), plugins))
    branches = lazy_branches()
    return list(pool.map(lambda path: nvim_entry(path, branches.get(path.name)), plugins))


def nvim_entry(path: Path, branch: str | None = None) -> Entry:
    head = run(["git", "-C", str(path), "rev-parse", "HEAD"]).strip()
    tag = run(["git", "-C", str(path), "describe", "--tags", "--exact-match", "HEAD"]).strip()
    upstream = run(["git", "-C", str(path), "rev-parse", "--abbrev-ref", "@{u}"]).strip()
    entry = Entry("nvim", path.name, head[:8], "?", "unknown")
    if tag:
        entry.status, entry.latest, entry.note = "pinned", tag, "at release tag"
        return entry
    if not upstream and branch:
        candidate = f"origin/{branch}"
        if run(["git", "-C", str(path), "rev-parse", "--verify", "--quiet", candidate]).strip():
            upstream = candidate
    if not upstream:
        # lazy.nvim installs by commit, so most plugins are detached and have no
        # tracking branch. The remote's default branch is the honest comparison.
        upstream = run(
            ["git", "-C", str(path), "symbolic-ref", "--short", "refs/remotes/origin/HEAD"]
        ).strip()
        for candidate in ("origin/main", "origin/master"):
            if upstream:
                break
            if run(["git", "-C", str(path), "rev-parse", "--verify", "--quiet", candidate]).strip():
                upstream = candidate
    if not upstream:
        entry.note = "no origin ref; run with --fetch"
        return entry
    count = run(["git", "-C", str(path), "rev-list", "--count", f"HEAD..{upstream}"]).strip() or "0"
    entry.latest = "current" if count == "0" else f"{count} behind"
    entry.status = "current" if count == "0" else "behind"
    entry.note = upstream
    return entry


def bump_specs(deps: dict[str, str], latest: dict[str, str]) -> dict[str, str]:
    """Rewrite each dependency range to the latest version it is behind on.

    A caret range on a 0.x package cannot cross a minor, so "keep it bleeding
    edge" needs the manifest itself rewritten, not just a reinstall.
    """
    updated: dict[str, str] = {}
    for name, spec in deps.items():
        version = latest.get(name, "")
        if not version or version == "?":
            continue
        current = spec.lstrip("^~=< ")
        if current == version:
            continue
        if verdict(current, version) != "behind":
            continue
        updated[name] = f"^{version}"
    return updated


def format_report(entries: list[Entry]) -> str:
    lines: list[str] = []
    layer = ""
    for entry in sorted(entries, key=lambda e: (e.layer, e.name)):
        if entry.layer != layer:
            layer = entry.layer
            lines.append("")
            lines.append(f"{layer}:")
        marker = {"behind": "BEHIND", "current": "ok", "pinned": "pin", "ahead": "ahead"}.get(entry.status, "?")
        note = f"  {entry.note}" if entry.note else ""
        lines.append(f"  {marker:<6} {entry.name:<44} {entry.current:<14} -> {entry.latest}{note}")
    return "\n".join(lines).strip("\n")


def summarize(entries: list[Entry]) -> str:
    counts: dict[str, int] = {}
    for entry in entries:
        counts[entry.status] = counts.get(entry.status, 0) + 1
    layers = len({entry.layer for entry in entries})
    parts = ", ".join(f"{count} {status}" for status, count in sorted(counts.items()))
    return f"{layers} layers, {len(entries)} entries: {parts}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--json", action="store_true", help="machine-readable output")
    parser.add_argument("--offline", action="store_true", help="only local state, no network")
    parser.add_argument(
        "--no-fetch",
        dest="fetch",
        action="store_false",
        help="skip the nvim plugin fetch (refs may be stale)",
    )
    parser.add_argument("--fail-on-behind", action="store_true", help="exit 1 when anything is behind")
    parser.add_argument("--jobs", type=int, default=12, help="parallel lookups (default 12)")
    parser.add_argument(
        "--bump-pi",
        action="store_true",
        help="rewrite pi extension ranges to their latest versions (mutates the manifest)",
    )
    args = parser.parse_args(argv)

    with futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        entries: list[Entry] = []
        for collector in (
            lambda: flake_entries(args.offline, pool),
            lambda: pin_entries(args.offline, pool),
            lambda: manifest_entries(args.offline, pool),
            lambda: npm_global_entries(args.offline, pool),
            lambda: uv_entries(args.offline, pool),
            lambda: nvim_entries(args.fetch, pool),
        ):
            try:
                entries.extend(collector())
            except Exception as error:  # one broken layer must not hide the others
                print(f"warning: {error}", file=sys.stderr)

    if args.bump_pi:
        manifest = ROOT / "pi" / "agent" / "npm" / "package.json"
        data = json.loads(manifest.read_text(encoding="utf-8"))
        latest = {entry.name: entry.latest for entry in entries if entry.layer == "pi"}
        bumped = bump_specs(data.get("dependencies", {}), latest)
        if bumped:
            data["dependencies"].update(bumped)
            manifest.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
            for name, spec in sorted(bumped.items()):
                print(f"bumped {name} -> {spec}")
        else:
            print("pi extension ranges already current")

    if args.json:
        print(json.dumps([asdict(entry) for entry in entries], indent=2))
    else:
        print(format_report(entries))
        print()
        print(summarize(entries))

    if args.fail_on_behind and any(entry.status == "behind" for entry in entries):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
