#!/usr/bin/env python3
"""Static checks for macOS bootstrap and maintenance scripts."""

from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


brewfile = read("config/Brewfile")
formulae = re.findall(r'^brew "([^"]+)"', brewfile, re.MULTILINE)
casks = re.findall(r'^cask "([^"]+)"', brewfile, re.MULTILINE)
require(len(formulae) == len(set(formulae)), "Brewfile contains duplicate formulae")
require(bool(casks), "Brewfile declares no casks")
require(len(casks) == len(set(casks)), "Brewfile contains duplicate casks")
require('cask "tailscale-app"' in brewfile, "Tailscale app is missing")
require('brew "tailscale"' not in brewfile, "Tailscale formula conflicts with the macOS app")
require("restart_service:" not in brewfile, "Brewfile unexpectedly auto-starts background services")

# One manager per command. A tool declared in both places is not a fallback: in
# an interactive zsh `/opt/homebrew/bin` precedes `~/.nix-profile/bin`, so the
# older brew copy wins. This replaces per-tool assertions ("Brewfile duplicates
# Home Manager-owned ShellCheck") that only guarded the tools someone remembered.
#
# Scope is declarations, not installed formulae: a brew formula pulled in as a
# build dependency of a keepsake (node for llama.cpp) is Homebrew's business.
# The comparison is name-based, so a package whose attr and formula differ
# beyond NIX_NAME_ALIASES escapes it - poppler (attr `poppler-utils`) did, and
# was a live duplicate for a while."
BOOTSTRAP_EXCEPTIONS = set()
# Brew formula names that differ from the command they install. Static analysis
# can only see names, so a pair missing here passes unnoticed -- `just doctor`
# resolves the real command from the Cellar and catches the rest on this host.
BREW_NAME_ALIASES = {
    "kubernetes-cli": "kubectl",
    "huggingface-cli": "hf",
    "gnu-typist": "gtypist",
    "gnu-sed": "gsed",
    "php@8.3": "php",
}
# Nix attribute names that differ from the command they install.
NIX_NAME_ALIASES = {
    "nodejs_24": "node",
    "gnused": "gnu-sed",
    "gnumake": "make",
    "bashInteractive": "bash",
    "huggingface-cli": "hf",
    "julia-bin": "julia",
    "transmission_4": "transmission-cli",
    "claude-code": "claude",
    "github-copilot-cli": "copilot",
}

def nix_package_names(relative: str) -> set[str]:
    source = read(relative)
    names: set[str] = set()
    for block in re.findall(r"home\.packages\s*=\s*with\s+pkgs;\s*\[(.*?)\n\s*\]", source, re.S):
        for line in block.splitlines():
            line = line.split("#", 1)[0].strip()
            if re.fullmatch(r"[A-Za-z0-9_.\-]+", line):
                names.add(line)
                continue
            override = re.search(r"\(([A-Za-z0-9_.\-]+)\.override\s*\{", line)
            if override:
                names.add(override.group(1))
    return names

nix_owned = set()
for module in ("home/shell-base.nix", "home/common.nix", "home/darwin-packages.nix"):
    nix_owned |= {NIX_NAME_ALIASES.get(n, n) for n in nix_package_names(module)}
brew_commands = {BREW_NAME_ALIASES.get(f, f) for f in formulae}
conflicts = sorted((brew_commands & nix_owned) - BOOTSTRAP_EXCEPTIONS)
require(
    not conflicts,
    "Brewfile declares commands Home Manager already owns "
    f"(remove the brew line, or add the binary to NIX_NAME_ALIASES if the name differs): {conflicts}",
)

cleanup = read("macos/cleanup.sh")
require("set -euo pipefail" in cleanup, "cleanup failures can be ignored")
require("eval " not in cleanup, "cleanup executes commands through eval")
require('case "$value" in' in cleanup, "cleanup mode inputs are not validated")
require('run mv -n -- "$mov"' in cleanup, "cleanup can overwrite an existing screen recording")

bootstrap = read("bootstrap.sh")
require("grep -v '^mas \"'" in bootstrap, "bootstrap does not separate App Store entries from Brew packages")
require("mas account" not in bootstrap, "bootstrap uses the removed mas account subcommand")
require("mas install \"$app_id\"" in bootstrap, "bootstrap does not attempt missing App Store apps")
require("grep -qx \"$app_id\"" in bootstrap, "App Store app IDs are matched as substrings")
require('critical "Some Homebrew packages failed' in bootstrap, "failed package provisioning is not reported as incomplete")

# The nix-darwin module carries the same Homebrew state and programs.mas list
# as the Brewfile fallback until activation replaces bootstrap's `brew bundle`.
# Fail early when they drift apart.
darwin = read("darwin/macbook.nix")
require("LaunchServices.LSQuarantine = true;" in darwin, "macOS download quarantine is not left at the secure default")
require("askForPasswordDelay = 0;" in darwin, "screen lock is not immediate")
homebrew_block = re.search(r"homebrew\s*=\s*\{(?P<body>.*?)\n  \};", darwin, re.S)
require(homebrew_block is not None, "darwin/macbook.nix has no homebrew block")
assert homebrew_block is not None


def list_block(name: str) -> str:
    match = re.search(rf"{name}\s*=\s*\[(?P<body>.*?)\];", homebrew_block.group("body"), re.S)
    require(match is not None, f"darwin/macbook.nix homebrew.{name} is missing")
    assert match is not None
    return match.group("body")


def list_items(body: str, *, allow_attrs: bool = False) -> list[str]:
    items = []
    for line in body.splitlines():
        line = line.split("#", 1)[0].strip()
        match = re.fullmatch(r'"([^"]+)"', line)
        if match:
            items.append(match.group(1))
            continue
        if allow_attrs:
            match = re.search(r'name\s*=\s*"([^"]+)"', line)
            if match:
                items.append(match.group(1))
    return items


require("masApps" not in homebrew_block.group("body"), "darwin/macbook.nix homebrew must not own masApps; use programs.mas")
brew_taps = re.findall(r'^tap "([^"]+)"', brewfile, re.MULTILINE)
brew_mas = {name: int(app_id) for name, app_id in re.findall(r'^mas "([^"]+)", id: (\d+)', brewfile, re.MULTILINE)}
require("programs.mas = {" in darwin and "enable = true;" in darwin, "darwin/macbook.nix does not enable programs.mas")
mas_block = re.search(r"programs\.mas\s*=\s*\{(?P<body>.*?)\n  \};", darwin, re.S)
require(mas_block is not None, "darwin/macbook.nix programs.mas block is missing")
assert mas_block is not None
mas_packages = re.search(r"packages\s*=\s*\{(?P<body>.*?)\};", mas_block.group("body"), re.S)
require(mas_packages is not None, "darwin/macbook.nix programs.mas.packages is missing")
assert mas_packages is not None
darwin_mas = {}
for line in mas_packages.group("body").splitlines():
    line = line.split("#", 1)[0].strip()
    match = re.fullmatch(r'"([^"]+)"\s*=\s*(\d+);', line)
    if match:
        darwin_mas[match.group(1)] = int(match.group(2))
require(list_items(list_block("taps"), allow_attrs=True) == brew_taps, "darwin/macbook.nix homebrew taps drifted from Brewfile")
require(list_items(list_block("casks")) == casks, "darwin/macbook.nix homebrew casks drifted from Brewfile")
require(darwin_mas == brew_mas, "darwin/macbook.nix programs.mas.packages drifted from Brewfile")

print("macOS static checks passed")
