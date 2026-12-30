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


darwin = read("darwin/maca.nix")
require("LaunchServices.LSQuarantine = true;" in darwin,
        "macOS download quarantine is not left at the secure default")

common = read("home/common.nix")
require(
    "lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''" in common
    and "exec nu" in common,
    "interactive Bash must only hand off to Nushell on Linux",
)
require("askForPasswordDelay = 0;" in darwin, "screen lock is not immediate")

homebrew_block = re.search(r"homebrew\s*=\s*\{(?P<body>.*?)\n  \};", darwin, re.S)
require(homebrew_block is not None, "darwin/maca.nix has no homebrew block")
assert homebrew_block is not None


def list_block(name: str) -> str:
    match = re.search(rf"{name}\s*=\s*\[(?P<body>.*?)\];", homebrew_block.group("body"), re.S)
    require(match is not None, f"darwin/maca.nix homebrew.{name} is missing")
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


require("masApps" not in homebrew_block.group("body"),
        "darwin/maca.nix homebrew must not own masApps; use programs.mas")
require("restart_service" not in homebrew_block.group("body"),
        "darwin/maca.nix homebrew unexpectedly auto-starts background services")

taps = list_items(list_block("taps"), allow_attrs=True)
casks = list_items(list_block("casks"))
require(len(taps) == len(set(taps)), "darwin/maca.nix has duplicate taps")
require(bool(casks), "darwin/maca.nix declares no casks")
require(len(casks) == len(set(casks)), "darwin/maca.nix has duplicate casks")
require("tailscale-app" in casks, "Tailscale app is missing")
require("tailscale" not in casks, "Tailscale formula conflicts with the macOS app")

# CLI tools belong to Home Manager; keep Homebrew casks GUI-only.
brews_match = re.search(r"brews\s*=\s*\[", homebrew_block.group("body"))
if brews_match is not None:
    require(list_items(list_block("brews")) == [],
            "darwin/maca.nix homebrew.brews must stay empty; CLI tools live in Nix")

require("programs.mas = {" in darwin and "enable = true;" in darwin,
        "darwin/maca.nix does not enable programs.mas")
mas_block = re.search(r"programs\.mas\s*=\s*\{(?P<body>.*?)\n  \};", darwin, re.S)
require(mas_block is not None, "darwin/maca.nix programs.mas block is missing")
assert mas_block is not None
mas_packages = re.search(r"packages\s*=\s*\{(?P<body>.*?)\};", mas_block.group("body"), re.S)
require(mas_packages is not None, "darwin/maca.nix programs.mas.packages is missing")
assert mas_packages is not None
darwin_mas = {}
for line in mas_packages.group("body").splitlines():
    line = line.split("#", 1)[0].strip()
    match = re.fullmatch(r'"([^"]+)"\s*=\s*(\d+);', line)
    if match:
        darwin_mas[match.group(1)] = int(match.group(2))
require(bool(darwin_mas), "darwin/maca.nix programs.mas declares no packages")

cleanup = read("scripts/macos-cleanup.sh")
require("set -euo pipefail" in cleanup, "cleanup failures can be ignored")
require("eval " not in cleanup, "cleanup executes commands through eval")
require('case "$value" in' in cleanup, "cleanup mode inputs are not validated")
require('run mv -n -- "$mov"' in cleanup, "cleanup can overwrite an existing screen recording")

bootstrap = read("bootstrap.sh")
require("config/Brewfile" not in bootstrap and "brew bundle" not in bootstrap,
        "bootstrap still owns Homebrew package provisioning; nix-darwin should")
require("just darwin-switch" in bootstrap, "bootstrap does not activate nix-darwin")
require(
    "trap _dh_deferred_exit EXIT" in darwin,
    "nothing defers activation failures past Home Manager",
)
require(
    "system.activationScripts.mas.text = lib.mkForce" in darwin,
    "nix-darwin's App Store step can exit 0 before Home Manager; it must be replaced",
)
for fragment in ("system.activationScripts.homebrew.text = lib.mkForce",):
    require(fragment in darwin, f"missing override: {fragment}")

require('critical "nix-darwin activation failed' in bootstrap,
        "failed nix-darwin activation is not reported as incomplete")

justfile = read("justfile")
darwin_switch = re.search(r"(?ms)^darwin-switch:\n(?P<body>(?:    .*\n|\n)*)", justfile)
require(darwin_switch is not None, "justfile has no darwin-switch recipe")
assert darwin_switch is not None
darwin_body = darwin_switch.group("body")
require("scripts/nix-switch-finish.sh" in darwin_body,
        "darwin-switch does not print the generation diff or run bounded GC")
require("darwin-rebuild switch --rollback" in darwin_body,
        "darwin-switch does not report how to roll back a failed activation")
require("exec sudo" not in darwin_body,
        "darwin-switch cannot run post-switch reporting after exec sudo")

# A failing `brew bundle` once aborted activation before Home Manager ran, which
# leaves a fresh machine without shell configuration. The check is behavioural
# because that ordering lives in the generated script, not in this tree.
import subprocess

behaviour = subprocess.run(
    ["bash", str(ROOT / "scripts/tests/darwin-activation-passivity.test.sh")],
    capture_output=True,
    text=True,
)
require(behaviour.returncode == 0,
        "activation can stop before Home Manager:\n" + behaviour.stdout + behaviour.stderr)

print("macOS static checks passed")
