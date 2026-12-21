#!/usr/bin/env python3
"""Regression guards for the Nushell native prompt and Atuin defaults.

The native prompt briefly rendered a blank OS glyph and `juan@localhost`
because the non-Windows glyph was a literal space and the hostname came from
`$env.HOSTNAME` (which Nushell does not export). Atuin integration flips between
opt-in and default; these tests pin the current contract: native prompt by
default with a real glyph/hostname, Atuin sourced by default and owning Ctrl-R,
and `DOTFILES_NU_ATUIN=0` restoring Nu's own history menu.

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


def probe(env, glyph, host):
    env = dict(env)
    env["PROBE_GLYPH"] = glyph
    env["PROBE_HOST"] = host
    script = """
let prompt = (do $env.PROMPT_COMMAND)
{
  hooks: ($env.config.hooks.pre_execution | length),
  pre_prompt: ($env.config.hooks.pre_prompt | length),
  history_menu_null: ($env.config.keybindings
    | where name == history_menu
    | get event
    | all {|event| $event == null }),
  glyph: ($prompt | str contains $env.PROBE_GLYPH),
  host: ($prompt | str contains $env.PROBE_HOST),
  localhost: ($prompt | str contains 'localhost'),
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
        self.glyph = "󰍲" if sys.platform == "win32" else ""
        self.host = socket.gethostname()

    def test_native_prompt_and_atuin_are_defaults(self):
        default = probe(self.env, self.glyph, self.host)
        opt_out_env = dict(self.env)
        opt_out_env["DOTFILES_NU_ATUIN"] = "0"
        opt_out = probe(opt_out_env, self.glyph, self.host)
        self.assertEqual(default["hooks"], 1, "Atuin hooks must load by default")
        self.assertEqual(default["pre_prompt"], opt_out["pre_prompt"] + 1,
                         "Atuin pre_prompt hook must load by default")
        self.assertTrue(default["history_menu_null"], "Atuin must own Ctrl-R by default")
        self.assertFalse(opt_out["history_menu_null"], "opt-out must keep Nu's own Ctrl-R")
        self.assertTrue(default["glyph"], "native prompt must show the OS glyph")
        self.assertTrue(default["host"], f"native prompt must show hostname {self.host!r}")
        self.assertFalse(default["localhost"], "native prompt must not fall back to localhost")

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
