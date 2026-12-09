#!/usr/bin/env python3
"""Static cross-platform checks for Windows and WSL configuration."""

from __future__ import annotations

import json
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8-sig")


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


# All JSON shipped to native Windows must remain syntactically valid.
for relative in (
    "windows-terminal/settings.json",
):
    json.loads(read(relative))

terminal = read("windows-terminal/settings.json")
require("C:\\\\Users\\\\" not in terminal, "Windows Terminal contains a hard-coded user path")
require("%USERPROFILE%\\\\scoop\\\\apps\\\\pwsh" in terminal, "pwsh profile is not user-portable")

leopard = tomllib.loads(read("config-windows/leopardwm/config.toml"))
require(leopard["layout"]["gap"] == 10, "LeopardWM inner gap drifted from OmniWM")
require(leopard["layout"]["outer_gap_left"] == 5, "LeopardWM left outer gap drifted")
require(leopard["layout"]["outer_gap_right"] == 5, "LeopardWM right outer gap drifted")
require(leopard["layout"]["outer_gap_top"] == 15, "LeopardWM top outer gap drifted")
require(leopard["layout"]["outer_gap_bottom"] == 5, "LeopardWM bottom outer gap drifted")
require(leopard["layout"]["centering_mode"] == "on_overflow", "LeopardWM centering mode drifted")
require(leopard["layout"]["center_single_column"] is True, "LeopardWM should center a single column")
require(leopard["behavior"]["focus_follows_mouse"] is False, "LeopardWM unexpectedly follows the mouse")
require(leopard["behavior"]["mouse_follows_focus"] is True, "LeopardWM should warp to keyboard-focused windows")
require(leopard["behavior"]["new_window_monitor"] == "focused", "LeopardWM new windows should follow the focused monitor")
require(leopard["behavior"]["skip_empty_workspaces"] is True, "LeopardWM should skip empty workspaces")
require(len(leopard["workspaces"]["names"]) == 9, "LeopardWM workspace names must cover its nine slots")
require(leopard["workspaces"]["names"][:5] == ["Companion", "Work 1", "Work 2", "Work 3", "Work 4"], "LeopardWM active workspace roles drifted")
require(leopard["workspaces"]["names"][5:] == ["Spare 6", "Spare 7", "Spare 8", "Spare 9"], "LeopardWM spare workspaces must remain clearly marked")

deploy = read("scripts/deploy-windows.ps1")
# Legacy GlazeWM/Zebar config is not deployed; LeopardWM replaces it.
require(".glzr" not in deploy, "legacy GlazeWM/Zebar links survived removal")
require('config-windows\\leopardwm\\config.toml' in deploy, "LeopardWM config source is not deployed")
require('leopardwm\\config\\config.toml' in deploy, "LeopardWM config target path is missing")
require("Microsoft\\Windows Terminal\\settings.json" in deploy, "Unpackaged Windows Terminal settings path is missing")
require("function Render-WindowsTerminalSettings" in deploy, "Windows Terminal settings are not merged")
require('Source = "windows-terminal' not in deploy, "Windows Terminal settings must be merged, never copied over local edits")
require("function Render-ClinkStarship" in deploy, "cmd.exe Starship support through Clink is not deployed")
require(r"clink\starship.lua" in deploy, "Clink Starship hook target is missing")
require("clink autorun install" in deploy, "cmd.exe AutoRun is never configured")
require("Microsoft.WindowsTerminal_8wekyb3d8bbwe" in deploy, "Store Windows Terminal settings path is missing")
require("Get-AppxPackage -Name Microsoft.WindowsTerminal" in deploy, "Windows Terminal install type is not detected")
require("mklink /J" in deploy, "Directory deployment has no non-admin junction fallback")
# Windows Terminal only resolves ms-appx ProfileIcons GUIDs its own package
# ships; a Nushell GUID does not exist there, so the icon must be a deployed
# asset path instead of a dangling package reference.
require("{{nushell_icon}}" in terminal, "Nushell tab icon is not a deploy-time placeholder")
require("ms-appx:///ProfileIcons" not in terminal, "Windows Terminal references a package icon GUID that may not exist")
require("nushell_icon" in deploy, "Deployment never substitutes the Nushell icon path")
require((ROOT / "config/nushell/assets/nushell-terminal.png").is_file(), "Nushell tab icon asset is missing")
require((ROOT / "windows-terminal/icons/nixos.png").is_file(), "NixOS tab icon asset is missing")
# Profile order and machine-local profiles (a WSL distro GUID) come from a
# gitignored overlay so the shared file stays portable.
require('settings.local.json' in deploy, "Terminal settings overlay is not read")
require("function Set-ProfileOrder" in deploy, "Terminal profile order is not applied")
require("$dotfilesOrder" in deploy, "Terminal order metadata is not consumed")
require("$dotfilesOrder" not in terminal, "Order metadata must not ship in the shared fragment")
require("windows-terminal/settings.local.json" in read(".gitignore"), "Local Terminal overlay is not gitignored")
require('Write-Host "  [COPY]' in deploy, "File deployment has no non-admin copy fallback")
require('\nRender-WindowsGitConfig\n' in deploy, "Windows deployment does not call the Git config renderer")
git_template = "config-windows/gitconfig"
require(f'Join-Path $RepoRoot "{git_template}"' in deploy, "Windows deployment does not read the Git config template")
require(f'Source = "{git_template}"' not in deploy, "Windows deployment may install the raw Git config template")
link_removal = deploy.split("if ($existing.LinkType)", 1)[1].split("return", 1)[0]
require("-Recurse" not in link_removal, "Windows deployment can recurse through a configuration link")

bootstrap = read("bootstrap.ps1")
require("Age key not found" in bootstrap, "Bootstrap does not preflight the local Age key")
require(bootstrap.index("Age key not found") < bootstrap.index("Installing Scoop..."), "Age key preflight runs after package installation")
for secret in ("environment.d.enc", "llama-webui-config.json.enc", "pi-quota-sessions.json.enc"):
    require(secret in bootstrap, f"Bootstrap does not preflight {secret}")
require('"nerd-fonts"' in bootstrap, "Nerd Fonts bucket is missing")
require('"JetBrainsMono-NF", "FiraCode-NF"' in bootstrap, "Configured terminal fonts are not installed")
require("Assert-NativeSuccess" in bootstrap, "Native Scoop/Git failures are not checked")
require("scoop bucket add $name $customBuckets[$alias]" in bootstrap, "Custom Scoop bucket uses a non-portable alias")

secrets = read("scripts/deploy-secrets.ps1")
require('throw "Failed to decrypt $Source"' in secrets, "Secret decryption failure is non-fatal")
require("throw \"Age key not found" in secrets, "Missing Age key is non-fatal")
require("Required encrypted secret is missing" in secrets, "Missing encrypted inputs are non-fatal")

loader = read("powershell/Load-Secrets.ps1")
require("Skipping Openference auth sync" in loader, "Malformed auth JSON is not preserved")
require("WriteAllText($temporary" in loader and "Move-Item -LiteralPath $temporary" in loader, "Auth writes are not atomic")

compact_ps = read("scripts/compact-wsl.ps1")
require("[switch]$ConfirmDestructive" in compact_ps, "Destructive WSL re-import lacks explicit confirmation")
require("if ($ExportFallback -and -not $ConfirmDestructive)" in compact_ps, "Destructive confirmation is not enforced")
require(compact_ps.count("Invoke-ExportReimport -Name $Distro") == 1, "WSL re-import can run outside the explicit fallback branch")
require("No destructive fallback was run" in compact_ps, "Sparse failure can silently trigger destructive fallback")

compact_sh = read("scripts/compact-wsl.sh")
require('${PURGE_ATOM_DATA:-false}' in compact_sh and '${1:-}' in compact_sh, "Optional purge inputs are unsafe under set -u")
require('${ALLOW_UNSAFE_SPARSE:-false}' in compact_sh, "Unsafe sparse mode is not explicitly gated")
require('"${ORPHANS[@]}"' in compact_sh, "Pacman orphan package arguments are not expanded safely")

vpn = read("scripts/wsl-vpn-setup.sh")
status_block = vpn.split("status)", 1)[1].split(";;", 1)[0]
require("check_mount" in status_block and "mount_atomsrc" not in status_block, "WSL status command mutates mount state")

print("windows/wsl static checks passed")
