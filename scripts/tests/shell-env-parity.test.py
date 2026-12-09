#!/usr/bin/env python3
"""Keep shared environment defaults out of Nushell and host-local overrides."""

from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def parse_nu(text: str) -> dict[str, str]:
    found: dict[str, str] = {}
    for match in re.finditer(r'^\$env\.([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$',
                             text, re.MULTILINE):
        name, raw = match.group(1), match.group(2).strip()
        if raw.startswith('"') and raw.endswith('"') and len(raw) >= 2:
            found[name] = raw[1:-1]
        else:
            found[name] = raw
    return found


nu = parse_nu(read("config/nushell/env.nu"))

# Interactive options and $HOME-derived paths stay in Nushell.
for key in ("FZF_DEFAULT_OPTS", "FZF_CTRL_T_OPTS", "FZF_CTRL_R_OPTS",
            "FZF_CTRL_R_COMMAND", "FZF_ALT_C_OPTS", "MANPAGER",
            "PYTHONPYCACHEPREFIX", "PI_CODING_AGENT_DIR",
            "PI_CODING_AGENT_SESSION_DIR", "PRIME_AGENT_CODING_AGENT_DIR",
            "BUN_INSTALL", "JUST_GLOBAL_JUSTFILE"):
    require(key in nu, f"env.nu no longer sets {key}")

# Keys owned by 10-dotfiles.conf must not be re-hardcoded in Nushell.
SHARED = ("LANG", "EDITOR", "VISUAL", "PAGER",
          "PYTHONDONTWRITEBYTECODE",
          "LLAMA_BASE_URL", "MEMORYFIELD_EMBED_PROVIDER",
          "MEMORYFIELD_EMBED_URL", "MEMORYFIELD_EMBED_MODEL",
          "MEMORYFIELD_MODEL_CODE")
defaults = read("config/environment.d/10-dotfiles.conf")
for key in SHARED:
    require(re.search(rf"(?m)^{key}=", defaults) is not None,
            f"{key} missing from 10-dotfiles.conf")
    require(key not in nu, f"{key} re-hardcoded in env.nu (owned by 10-dotfiles.conf)")

# The shared file uses bare KEY=value lines with no quotes or $VAR expansion.
for lineno, line in enumerate(defaults.splitlines(), start=1):
    stripped = line.strip()
    if not stripped or stripped.startswith("#"):
        continue
    match = re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)", stripped)
    require(match is not None,
            f"10-dotfiles.conf:{lineno} is not a bare KEY=value line: {stripped!r}")
    require('"' not in match.group(2) and "'" not in match.group(2)
            and "$" not in match.group(2),
            f"10-dotfiles.conf:{lineno} value needs quoting/expansion, "
            f"which the literal parser cannot handle: {stripped!r}")

# The host module must not re-add the llama/memoryfield values.
framearch = read("home/framearch.nix")
for key in ("LLAMA_BASE_URL", "MEMORYFIELD_EMBED_PROVIDER",
            "MEMORYFIELD_EMBED_URL", "MEMORYFIELD_EMBED_MODEL",
            "MEMORYFIELD_MODEL_CODE"):
    require(re.search(rf"(?m)^\s*{key}\s*=", framearch) is None,
            f"{key} re-added to home/framearch.nix (owned by 10-dotfiles.conf)")

print("shell env parity checks passed")
