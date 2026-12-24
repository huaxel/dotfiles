#!/usr/bin/env python3
"""Guard the PowerShell profile hotpaths.

On a managed Windows host a single external process costs tens of milliseconds,
so anything the profiles spawn at startup is paid on every shell, and anything
spawned on a hook is paid constantly. Two traps caused this and were fixed:

  * ``just --completions powershell`` prints a stub that re-runs the tool and
    Invoke-Expressions the output. Caching the stub's output still spawns the
    tool on every shell, so the profile must cache expanded output instead and
    never use Invoke-Expression.
  * Atuin replaces PSConsoleHostReadLine, which costs a spawn per accepted
    command line, and it binds Ctrl+r - silently replacing an fzf binding made
    earlier in the same file. It stays opt-in and its key handlers must be
    installed before the fzf binding.

These assertions are static on purpose: they run everywhere, including hosts
without pwsh, and they fail loudly instead of quietly getting slower.
"""

from __future__ import annotations

import re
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

seven = code_only(read("powershell/7/profile.ps1"))

# Resolving a tool must not fall back to Get-Command: on this host proving a tool
# is *absent* costs ~95-107 ms, which is what made the optional-alias block cost
# 103 ms per shell. One shim-directory listing settles the whole set.
require(
    "Get-ShimIndex" in seven,
    "powershell/7/profile.ps1: tool resolution must use the shim index",
)
require(
    "Get-Command" not in seven,
    "powershell/7/profile.ps1: Get-Command is a ~10 ms PATH walk per call; "
    "resolve through Get-ShimIndex/Get-ToolPath instead",
)
require(
    "Get-GitBranchName" in seven,
    "powershell/7/profile.ps1: the prompt must read .git/HEAD itself; shelling out "
    "to git costs ~92 ms per prompt on this host",
)

# PowerShell's System.Char is UTF-16, so `[char]0xF0372` (an astral Nerd Font
# glyph) throws at runtime. The prompt function produced no prompt and the
# shell fell back to bare PS>, so astral glyphs must go through ConvertFromUtf32.
for relative in PROFILES:
    for match in re.finditer(r"\[char\]\s*0[xX]([0-9A-Fa-f]+)", code_only(read(relative))):
        value = int(match.group(1), 16)
        require(
            value <= 0xFFFF,
            f"{relative}: [char]0x{match.group(1)} is outside the BMP and throws at "
            "runtime; use [char]::ConvertFromUtf32",
        )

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

print("PowerShell profile hotpath checks passed")
