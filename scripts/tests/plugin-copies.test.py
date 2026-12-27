#!/usr/bin/env python3
"""Guard the vendored copies that Pi Roam plugins must carry themselves.

Pi Roam builds each plugin folder as a self-contained unit: a relative import
that leaves the plugin root is a build error, and a path into another plugin's
folder is forbidden (pi-roam docs/plugins.md, "Imports"). So plugins that use
the usage fetcher or the agent runtime keep their own copies. Copies are fine;
silent drift is not. This test fails when copies of the same module diverge.
"""
from __future__ import annotations

import hashlib
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
PLUGINS = ROOT / "config" / "pi" / "plugins"


def file_digests(root: Path) -> dict[str, str]:
    return {
        path.relative_to(root).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in root.rglob("*")
        if path.is_file()
    }


def describe_drift(label: str, copies: dict[str, dict[str, str]]) -> list[str]:
    names = list(copies)
    baseline = names[0]
    problems = []
    for name in names[1:]:
        left, right = copies[baseline], copies[name]
        for rel in sorted(set(left) & set(right)):
            if left[rel] != right[rel]:
                problems.append(f"{label}: {baseline}/{rel} differs from {name}/{rel}")
    return problems


class PluginVendoredCopyTests(unittest.TestCase):
    def test_usage_and_blended_providers_share_identical_copies(self):
        copies = {
            plugin: file_digests(PLUGINS / plugin / "lib")
            for plugin in ("usage", "blended-providers")
        }
        common = set(copies["usage"]) & set(copies["blended-providers"])
        self.assertTrue(common, "expected shared lib files between usage and blended-providers")
        problems = describe_drift("usage/blended-providers", copies)
        self.assertEqual(problems, [], "\n" + "\n".join(problems))

    def test_agent_runtime_is_identical_across_providers(self):
        copies = {
            plugin: file_digests(PLUGINS / plugin / "lib" / "agent-runtime")
            for plugin in ("antigravity", "claude-code", "vibe")
        }
        for plugin, files in copies.items():
            self.assertIn("index.js", files, f"{plugin} lost its vendored agent runtime")
            self.assertIn("read-frames.js", files, f"{plugin} lost its vendored agent runtime")
        problems = describe_drift("agent-runtime", copies)
        self.assertEqual(problems, [], "\n" + "\n".join(problems))


if __name__ == "__main__":
    unittest.main()
