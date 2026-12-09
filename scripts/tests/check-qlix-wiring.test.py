#!/usr/bin/env python3
"""Check qlix wiring statically: offline gates keep the local Qlik check out,
the standalone recipe survives, install stays a PyPI tool install, and the
skill documents the no-argument invocation. Nothing here runs Qlik, uv, or the
network."""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
JUSTFILE = ROOT / "justfile"
SKILL = ROOT / "skills/qlik/SKILL.md"
JUST = shutil.which("just")
LOCAL_CHECK = "check-qlik"
INSTALL_RECIPE = "install-qlix"
INSTALL_COMMAND = 'uv tool install --upgrade --python 3.12 "qlix[browser,direct]"'
WIRING_TEST = "python3 scripts/tests/check-qlix-wiring.test.py"


def recipe_line(source, name):
    """Return the dependency list line of the aggregate recipe `name`."""
    return next(line for line in source.splitlines() if line.startswith(f"{name}:"))


def recipe_body(source, name):
    """Return the recipe body lines of the recipe `name`."""
    lines = source.splitlines()
    start = next(
        index for index, line in enumerate(lines)
        if line.startswith(f"{name}:") and not line.startswith(f"{name}-")
    )
    body = []
    for line in lines[start + 1:]:
        if line and not line[0].isspace():
            break
        body.append(line)
    return "\n".join(body)


@unittest.skipIf(JUST is None, "just is required to inspect recipes")
class QlixWiringTests(unittest.TestCase):
    def just(self, *args, env=None):
        return subprocess.run(
            [JUST, "--justfile", str(JUSTFILE), *args],
            text=True, capture_output=True, timeout=60, env=env,
        )

    def test_aggregate_gates_omit_the_local_qlik_check(self):
        source = JUSTFILE.read_text()
        for gate in ("ci", "ci-public"):
            with self.subTest(gate=gate):
                dependencies = recipe_line(source, gate).split()
                self.assertNotIn(LOCAL_CHECK, dependencies)
                # check-skills carries the wiring test, so both gates reach it.
                self.assertIn("check-skills", dependencies)
        self.assertIn(WIRING_TEST, recipe_body(source, "check-skills"))

    def test_standalone_qlik_recipe_remains_callable(self):
        result = self.just("--show", LOCAL_CHECK)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("qlix --version", result.stdout)
        self.assertIn("qlix connections", result.stdout)

    def test_install_is_a_pypi_tool_install(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        bindir = Path(temp.name)
        marker = bindir / "uv-called"
        fake = bindir / "uv"
        fake.write_text(f'#!/bin/sh\necho "$@" > "{marker}"\nexit 0\n')
        fake.chmod(0o755)
        result = self.just(
            "--dry-run", INSTALL_RECIPE,
            env={**os.environ, "PATH": f"{bindir}{os.pathsep}{os.environ['PATH']}"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(INSTALL_COMMAND, result.stdout + result.stderr)
        self.assertFalse(marker.exists(), "dry run executed uv")

    def test_skill_documents_no_argument_invocation(self):
        text = SKILL.read_text()
        self.assertIn("`just install-qlix`", text)
        for legacy in ("just install-qlix ", ".whl", "SHA256", "/absolute/path"):
            with self.subTest(legacy=legacy):
                self.assertNotIn(legacy, text)
        self.assertIn("PyPI", text)
        self.assertIn("`just check-qlik`", text)
        # Chromium setup and the SSO/broker rules survive the install rewrite.
        self.assertIn("install chromium", text)
        self.assertIn("QLIK_CONNECTION=work", text)
        self.assertIn("session-limit", text)


if __name__ == "__main__":
    unittest.main()
