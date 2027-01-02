#!/usr/bin/env python3
"""Pin pkgs/omniwm.nix to an OmniWM GitHub release (latest stable by default).

OmniWM publishes Developer ID-signed release ZIPs with SHA-256 digests on the
GitHub release asset. This resolves the release, the OmniWM asset's digest and
its filename, and rewrites only the version, filename and hash in
pkgs/omniwm.nix, so a bump is one reviewable diff. Run `just bump-omniwm
[version]`; the next `just darwin-switch` installs the pinned release.
"""
import argparse
import base64
import hashlib
import json
import re
import urllib.error
import urllib.request
from pathlib import Path

REPO = "OmniNull/OmniWM"
ROOT = Path(__file__).resolve().parents[1]
PIN_FILE = ROOT / "pkgs/omniwm.nix"
# Upstream renamed this asset across releases (0.9.7 shipped
# `OmniWM-v0.9.7.zip`, 0.9.8 shipped `OmniWM-v0.9.8-macos.zip`), so match the
# app ZIP by pattern and pin whatever name the release actually uses. The
# GhosttyKit framework ZIP is published alongside it and must not be picked up.
ASSET_RE = re.compile(r"^OmniWM-v{version}(-[^/]*)?\.zip$")
TAG_RE = re.compile(r"v?(\d+\.\d+\.\d+)")


def api_json(url):
    request = urllib.request.Request(
        url,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": "dotfiles-bump-omniwm",
        },
    )
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


def download_sha256(url):
    digest = hashlib.sha256()
    request = urllib.request.Request(url, headers={"User-Agent": "dotfiles-bump-omniwm"})
    with urllib.request.urlopen(request, timeout=300) as response:
        for chunk in iter(lambda: response.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sri_from_hex(hexdigest):
    return "sha256-" + base64.b64encode(bytes.fromhex(hexdigest)).decode("ascii")


def resolve_release(version):
    if version:
        match = TAG_RE.fullmatch(version)
        if not match:
            raise SystemExit(f"Expected a stable version like 0.9.7, got: {version}")
        version = match.group(1)
        release = api_json(f"https://api.github.com/repos/{REPO}/releases/tags/v{version}")
    else:
        release = api_json(f"https://api.github.com/repos/{REPO}/releases/latest")
        match = TAG_RE.fullmatch(release["tag_name"])
        if not match:
            raise SystemExit(f"Latest release has an unexpected tag: {release['tag_name']}")
        version = match.group(1)
    if release.get("draft") or release.get("prerelease"):
        raise SystemExit(f"Refusing pre-release {release['tag_name']} for the stable pin")
    if release["tag_name"] != f"v{version}":
        raise SystemExit(f"Tag {release['tag_name']} does not match version {version}")

    asset_pattern = re.compile(ASSET_RE.pattern.format(version=re.escape(version)))
    matches = [a for a in release["assets"] if asset_pattern.fullmatch(a["name"])]
    if not matches:
        names = ", ".join(a["name"] for a in release["assets"]) or "none"
        raise SystemExit(
            f"Release v{version} has no OmniWM app ZIP (assets: {names})"
        )
    if len(matches) > 1:
        names = ", ".join(a["name"] for a in matches)
        raise SystemExit(f"Release v{version} has several OmniWM app ZIPs: {names}")
    asset = matches[0]
    asset_name = asset["name"]

    digest = asset.get("digest") or ""
    if digest.startswith("sha256:") and re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        hexdigest = digest.removeprefix("sha256:")
    else:
        # GitHub sometimes omits asset digests; hash the published asset directly.
        hexdigest = download_sha256(asset["browser_download_url"])
    return version, asset_name, sri_from_hex(hexdigest)


def rewrite_pin(text, version, asset_name, sri_hash):
    version_re = re.compile(r'(?m)^(\s*version = ")[^"]+(";)')
    file_re = re.compile(r'(?m)^(\s*fileName = ")[^"]+(";)')
    hash_re = re.compile(r'(?m)^(\s*hash = ")sha256-[^"]+(";)')
    text, versions = version_re.subn(rf"\g<1>{version}\g<2>", text, count=1)
    text, files = file_re.subn(rf"\g<1>{asset_name}\g<2>", text, count=1)
    text, hashes = hash_re.subn(rf"\g<1>{sri_hash}\g<2>", text, count=1)
    if versions != 1 or files != 1 or hashes != 1:
        raise SystemExit(
            f"Could not find version/fileName/hash lines to rewrite in {PIN_FILE}"
        )
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "version",
        nargs="?",
        default="",
        help="release version to pin (default: latest stable GitHub release)",
    )
    args = parser.parse_args()

    try:
        version, asset_name, sri_hash = resolve_release(args.version)
    except (urllib.error.URLError, TimeoutError) as error:
        raise SystemExit(f"OmniWM release lookup failed: {error}")
    current = PIN_FILE.read_text()
    updated = rewrite_pin(current, version, asset_name, sri_hash)
    if updated == current:
        print(f"Already pinned to OmniWM {version} ({asset_name})")
        return
    PIN_FILE.write_text(updated)
    print(
        f"Pinned OmniWM {version} ({asset_name}, {sri_hash}) "
        f"in {PIN_FILE.relative_to(ROOT)}"
    )


if __name__ == "__main__":
    main()
