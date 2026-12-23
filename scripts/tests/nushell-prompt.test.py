#!/usr/bin/env python3
"""Regression guards for the Nushell native prompt and Atuin defaults.

The native prompt briefly rendered a blank OS glyph, a Linux penguin on macOS,
a full FQDN in place of the short hostname, and `juan@localhost` because the
glyph was a literal space, every non-Windows platform shared one symbol, and the
hostname came from `$env.HOSTNAME` (which Nushell does not export). Atuin
integration flips between opt-in and default; these tests pin the current
contract: native prompt by default with the platform's own glyph and short
hostname, the same glyph table as starship.toml, Atuin sourced by default and
owning Ctrl-R, and `DOTFILES_NU_ATUIN=0` restoring Nu's own history menu. The
opt-in starship branch must also clear Nushell's vi-mode fallback indicators,
because starship.nu only clears PROMPT_INDICATOR and edit_mode is vi, which
otherwise rendered starship's `❯` followed by Nushell's own `: `.

Runs against an isolated HOME/cache so it never depends on or mutates the live
shell setup.
"""
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
ENV_NU = ROOT / "config" / "nushell" / "env.nu"
CONFIG_NU = ROOT / "config" / "nushell" / "config.nu"
NU = os.environ.get("NU") or shutil.which("nu")


def base_env(home):
    env = {
        key: value
        for key, value in os.environ.items()
        if not key.startswith("DOTFILES_NU_")
    }
    env["HOME"] = str(home)
    env["USERPROFILE"] = str(home)
    env["XDG_CONFIG_HOME"] = str(home / ".config")
    env["XDG_CACHE_HOME"] = str(home / ".cache")
    env["XDG_DATA_HOME"] = str(home / ".local" / "share")
    return env


def cache_dir(env):
    result = subprocess.run(
        [NU, "--no-config-file", "--no-history", "-c", "print $nu.cache-dir"],
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
        check=True,
    )
    return Path(result.stdout.strip())


# Nerd Font glyph per platform, matching starship.toml's [os.symbols].
GLYPHS = {
    "win32": "\U000F0372",
    "darwin": "\uF179",
    "linux": "\uF313",  # NixOS carries \uF313; other Linux \uF31A
}
TUX = "\uF31A"
INDICATOR = "\u276F"


def glyph_for_host():
    if sys.platform == "win32":
        return GLYPHS["win32"]
    if sys.platform == "darwin":
        return GLYPHS["darwin"]
    return GLYPHS["linux"] if Path("/etc/NIXOS").exists() else TUX


def probe(env, glyph, host, other_glyph=None, cwd=None):
    env = dict(env)
    env["PROBE_GLYPH"] = glyph
    env["PROBE_GLYPH_OTHER"] = other_glyph or ""
    env["PROBE_GLYPH_IND"] = INDICATOR
    env["PROBE_HOST"] = host
    script = """
let prompt = (do $env.PROMPT_COMMAND)
{
  hooks: ($env.config.hooks.pre_execution | length),
  pre_prompt: ($env.config.hooks.pre_prompt | length),
  atuin_search: ((which _atuin_search | length) > 0),
  history_menu_null: ($env.config.keybindings
    | where name == history_menu
    | get event
    | all {|event| $event == null }),
  raw_prompt: ($prompt | ansi strip),
  glyph: ($prompt | str contains $env.PROBE_GLYPH),
  glyph_other: ($prompt | str contains $env.PROBE_GLYPH_OTHER),
  host: ($prompt | str contains $env.PROBE_HOST),
  fqdn: ($prompt | str contains ($env.PROBE_HOST + '.')),
  localhost: ($prompt | str contains 'localhost'),
  vi_indicators: ([$env.PROMPT_INDICATOR_VI_INSERT? $env.PROMPT_INDICATOR_VI_NORMAL?
    $env.PROMPT_INDICATOR_VI_VISUAL?] | all {|i| $i != null and (do $i | ansi strip | str contains $env.PROBE_GLYPH_IND)}),
  vi_default_left: ([$env.PROMPT_INDICATOR_VI_INSERT? $env.PROMPT_INDICATOR_VI_NORMAL?]
    | any {|i| $i == null or (do $i | ansi strip) == ': ' or (do $i | ansi strip) == '> '}),
  info_line_last: ($prompt | str ends-with "\n"),
} | to json -r
"""
    result = subprocess.run(
        [
            NU,
            "--env-config",
            str(ENV_NU),
            "--config",
            str(CONFIG_NU),
            "--no-history",
            "-c",
            script,
        ],
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
        cwd=cwd,
    )
    if result.returncode != 0:
        raise AssertionError(
            f"nu exited {result.returncode}\nstdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return json.loads(result.stdout.strip().splitlines()[-1])


STARSHIP_NU = """export-env {
    load-env {
        PROMPT_INDICATOR: ""
        PROMPT_MULTILINE_INDICATOR: "  "
        PROMPT_COMMAND: {|| "STARSHIP" }
        PROMPT_COMMAND_RIGHT: {|| "" }
    }
}
"""


def probe_starship(env):
    env = dict(env)
    env["DOTFILES_NU_STARSHIP"] = "1"
    script = """
def eval_ind [] {
    let value = $in
    if ($value | describe) == 'closure' { do $value } else { $value }
}
{
  prompt: (do $env.PROMPT_COMMAND | ansi strip),
  vi_set: ([$env.PROMPT_INDICATOR_VI_INSERT? $env.PROMPT_INDICATOR_VI_NORMAL?
    $env.PROMPT_INDICATOR_VI_VISUAL?] | all {|i| $i != null}),
  vi_empty: ([$env.PROMPT_INDICATOR_VI_INSERT? $env.PROMPT_INDICATOR_VI_NORMAL?
    $env.PROMPT_INDICATOR_VI_VISUAL?]
    | all {|i| $i != null and (($i | eval_ind | ansi strip) == '')}),
  indicator_empty: (($env.PROMPT_INDICATOR? | default '' | eval_ind | ansi strip) == ''),
} | to json -r
"""
    result = subprocess.run(
        [
            NU,
            "--env-config",
            str(ENV_NU),
            "--config",
            str(CONFIG_NU),
            "--no-history",
            "-c",
            script,
        ],
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )
    if result.returncode != 0:
        raise AssertionError(
            f"nu exited {result.returncode}\nstdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return json.loads(result.stdout.strip().splitlines()[-1])


@unittest.skipUnless(NU, "nu required")
class PromptAndAtuinTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name).resolve() / "home"
        self.home.mkdir()
        self.env = base_env(self.home)
        self.integrations = cache_dir(self.env)
        self.integrations.mkdir(parents=True, exist_ok=True)
        self.atuin_nu = self.integrations / "atuin.nu"
        self.atuin_nu.write_text(
            "$env.config.hooks.pre_execution = ([] | append {|| null })\n"
            "$env.config.hooks.pre_prompt = ([] | append {|| null })\n"
        )
        self.glyph = glyph_for_host()
        # The prompt shows the short name; `sys host` may return an FQDN.
        self.host = socket.gethostname().split(".")[0]
        self.other = TUX if self.glyph != TUX else GLYPHS["darwin"]

    def test_native_prompt_and_atuin_are_defaults(self):
        default = probe(self.env, self.glyph, self.host, self.other)
        opt_out_env = dict(self.env)
        opt_out_env["DOTFILES_NU_ATUIN"] = "0"
        opt_out = probe(opt_out_env, self.glyph, self.host, self.other)
        self.assertEqual(default["hooks"], 1, "Atuin hooks must load by default")
        self.assertTrue(default["atuin_search"], "_atuin_search must be callable at top level")
        self.assertEqual(default["pre_prompt"], opt_out["pre_prompt"] + 1,
                         "Atuin pre_prompt hook must load by default")
        self.assertTrue(default["history_menu_null"], "Atuin must own Ctrl-R by default")
        self.assertFalse(opt_out["history_menu_null"], "opt-out must keep Nu's own Ctrl-R")
        self.assertTrue(default["glyph"], f"native prompt must show glyph {self.glyph!r}")
        self.assertFalse(
            default["glyph_other"],
            f"native prompt must not show another platform's glyph {self.other!r}",
        )
        self.assertTrue(default["host"], f"native prompt must show hostname {self.host!r}")
        self.assertFalse(default["fqdn"], "native prompt must show the short hostname")
        self.assertFalse(default["localhost"], "native prompt must not fall back to localhost")
        self.assertTrue(
            default["vi_indicators"],
            "edit_mode is vi, so the VI_* indicators must exist and show the prompt glyph",
        )
        self.assertFalse(
            default["vi_default_left"],
            "unset VI indicators fall back to nushell's own ': ' / '> ' leader",
        )
        self.assertTrue(
            default["info_line_last"],
            "native prompt must end with a newline so the indicator gets its own line",
        )

    def test_native_prompt_shows_git_status_signs(self):
        if not shutil.which("git"):
            self.skipTest("git required")
        repo = self.home / "repo"
        repo.mkdir()

        def git(*args):
            subprocess.run(
                ["git", "-C", str(repo), *args],
                check=True,
                capture_output=True,
                text=True,
                timeout=60,
            )

        git("init", "-q")
        git("config", "user.email", "test@example.com")
        git("config", "user.name", "Test")
        for name, content in (
            ("tracked.txt", "a\n"),
            ("staged.txt", "b\n"),
            ("deleted.txt", "c\n"),
            ("rename.txt", "d\n"),
        ):
            (repo / name).write_text(content)
        git("add", ".")
        git("commit", "-qm", "init")

        clean = probe(self.env, self.glyph, self.host, cwd=repo)
        self.assertNotIn("󰝶", clean["raw_prompt"], "clean repo must not show modified signs")
        self.assertNotIn("󰋗", clean["raw_prompt"], "clean repo must not show untracked signs")

        (repo / "tracked.txt").write_text("a\nmodified\n")
        (repo / "staged.txt").write_text("b\nstaged\n")
        git("add", "staged.txt")
        (repo / "deleted.txt").unlink()
        git("mv", "rename.txt", "renamed.txt")
        (repo / "untracked.txt").write_text("u\n")

        dirty = probe(self.env, self.glyph, self.host, cwd=repo)
        self.assertIn(
            "󰩹 1 󰑕 1 󰝶 1 󰐗 1 󰋗 1",
            dirty["raw_prompt"],
            "native prompt must show deleted/renamed/modified/staged/untracked counts",
        )

    def test_starship_branch_clears_nushell_vi_indicators(self):
        (self.integrations / "starship.nu").write_text(STARSHIP_NU)
        result = probe_starship(self.env)
        self.assertEqual(result["prompt"], "STARSHIP",
                         "DOTFILES_NU_STARSHIP=1 must source the starship integration")
        # The three VI indicators must exist and render nothing after starship.
        # starship's nu init leaves VI_* unset; config.nu must override all three
        # so edit_mode vi does not append Nushell's ': ' / '> ' after starship's
        # character.
        self.assertTrue(result["vi_set"],
                        "starship branch must define all VI prompt indicators")
        self.assertTrue(result["vi_empty"],
                        "starship branch must clear Nushell's vi fallback indicators")
        self.assertTrue(result["indicator_empty"],
                        "starship branch must leave no second prompt indicator")

    def test_inline_nushell_configs_clear_starship_vi_indicators(self):
        # server-minimal and the WSL workstation baseline inline their Nushell
        # configs and source starship unconditionally with edit_mode vi.
        indicators = (
            "PROMPT_INDICATOR",
            "PROMPT_INDICATOR_VI_INSERT",
            "PROMPT_INDICATOR_VI_NORMAL",
            "PROMPT_INDICATOR_VI_VISUAL",
        )
        for relative in ("home/server-minimal.nix", "nixos-wsl/workstation-baseline.nix"):
            text = (ROOT / relative).read_text(encoding="utf-8")
            self.assertIn('$env.config.edit_mode = "vi"', text, relative)
            source_at = text.index("source ${starship")
            for name in indicators:
                assignment = f'$env.{name} = {{|| "" }}'
                self.assertIn(assignment, text, f"{relative}: missing {name} override")
                self.assertGreater(
                    text.index(assignment), source_at,
                    f"{relative}: {name} override must come after starship init",
                )

    def test_atuin_opt_out_skips_integration(self):
        env = dict(self.env)
        env["DOTFILES_NU_ATUIN"] = "0"
        result = probe(env, self.glyph, self.host)
        self.assertEqual(result["hooks"], 0)
        self.assertFalse(result["history_menu_null"])

    def test_missing_atuin_integration_does_not_break_startup(self):
        self.atuin_nu.unlink()
        result = probe(self.env, self.glyph, self.host)
        self.assertEqual(result["hooks"], 0)
        self.assertFalse(
            result["history_menu_null"],
            "a missing atuin.nu must not disable Ctrl-R",
        )


if __name__ == "__main__":
    unittest.main()
