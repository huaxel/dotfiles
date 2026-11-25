#!/usr/bin/env python3
"""Guard the PowerShell profile hotpaths.

On a managed Windows host a single external process costs tens of milliseconds,
so anything the profiles spawn at startup is paid on every shell, and anything
spawned on a hook is paid constantly. Two traps caused this and were fixed:

  * ``starship init powershell`` and ``just --completions powershell`` print a
    stub that re-runs the tool and Invoke-Expressions the output. Caching the
    stub's output still spawns the tool on every shell, so the profiles must
    cache ``--print-full-init`` instead and never use Invoke-Expression.
  * Atuin replaces PSConsoleHostReadLine, which costs a spawn per accepted
    command line, and it binds Ctrl+r - silently replacing an fzf binding made
    earlier in the same file. It stays opt-in and its key handlers must be
    installed before the fzf binding.

These assertions are static on purpose: they run everywhere, including hosts
without pwsh, and they fail loudly instead of quietly getting slower.
"""

from __future__ import annotations

import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8-sig")


def code_only(source: str) -> str:
    """Drop comment lines so explanations may mention the banned constructs."""
    return "\n".join(
        line for line in source.splitlines() if not line.lstrip().startswith("#")
    )


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


PROFILES = ("powershell/7/profile.ps1", "powershell/5.1/profile.ps1")

for relative in PROFILES:
    source = code_only(read(relative))

    require(
        "Invoke-Expression" not in source,
        f"{relative}: Invoke-Expression means a tool is shelling out at startup; "
        "cache the expanded init instead",
    )
    require(
        "--print-full-init" in source,
        f"{relative}: starship init is not expanded into a cache "
        "(`starship init powershell` only prints a stub)",
    )

seven = code_only(read("powershell/7/profile.ps1"))

require(
    "DOTFILES_ENABLE_ATUIN" in seven,
    "powershell/7/profile.ps1: atuin hook is not opt-in",
)
require(
    "DOTFILES_ENABLE_UV_COMPLETION" in seven,
    "powershell/7/profile.ps1: uv completion is not opt-in",
)

# The fzf Ctrl+r binding must come after tool init, otherwise a tool that binds
# the same chord first gets silently replaced.
atuin_gate = seven.index("DOTFILES_ENABLE_ATUIN")
fzf_binding = seven.index("Set-PSReadLineKeyHandler -Chord 'Ctrl+r'")
require(
    fzf_binding > atuin_gate,
    "powershell/7/profile.ps1: bind fzf Ctrl+r after tool integrations so it wins",
)

# Per-prompt cost: `git status --porcelain=v2` is a full spawn on every prompt.
starship = tomllib.loads(read("starship.toml"))
require(
    starship.get("git_status", {}).get("disabled") is True,
    "starship.toml: git_status runs an extra git process per prompt; keep it disabled",
)

print("PowerShell profile hotpath checks passed")
