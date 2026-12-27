#!/usr/bin/env python3
"""Pin pkgs/omniwm.nix to an OmniWM GitHub release (latest stable by default).

OmniWM publishes Developer ID-signed release ZIPs with SHA-256 digests on the
GitHub release asset. This resolves the release and asset digest and rewrites
only the version and hash in pkgs/omniwm.nix, so a bump is one reviewable
diff. Run `just bump-omniwm [version]`; the next `just darwin-switch` installs
the pinned release.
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
ASSET = "OmniWM-v{version}.zip"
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

    asset_name = ASSET.format(version=version)
    asset = next((a for a in release["assets"] if a["name"] == asset_name), None)
    if asset is None:
        raise SystemExit(f"Release v{version} has no asset {asset_name}")

    digest = asset.get("digest") or ""
    if digest.startswith("sha256:") and re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        hexdigest = digest.removeprefix("sha256:")
    else:
        # GitHub sometimes omits asset digests; hash the published asset directly.
        hexdigest = download_sha256(asset["browser_download_url"])
    return version, sri_from_hex(hexdigest)


def rewrite_pin(text, version, sri_hash):
    version_re = re.compile(r'(?m)^(\s*version = ")[^"]+(";)')
    hash_re = re.compile(r'(?m)^(\s*hash = ")sha256-[^"]+(";)')
    text, versions = version_re.subn(rf"\g<1>{version}\g<2>", text, count=1)
    text, hashes = hash_re.subn(rf"\g<1>{sri_hash}\g<2>", text, count=1)
    if versions != 1 or hashes != 1:
        raise SystemExit(f"Could not find version/hash lines to rewrite in {PIN_FILE}")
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
        version, sri_hash = resolve_release(args.version)
    except (urllib.error.URLError, TimeoutError) as error:
        raise SystemExit(f"OmniWM release lookup failed: {error}")
    current = PIN_FILE.read_text()
    updated = rewrite_pin(current, version, sri_hash)
    if updated == current:
        print(f"Already pinned to OmniWM {version}")
        return
    PIN_FILE.write_text(updated)
    print(f"Pinned OmniWM {version} ({sri_hash}) in {PIN_FILE.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
