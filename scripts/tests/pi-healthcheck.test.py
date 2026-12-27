#!/usr/bin/env python3
"""End-to-end tests for bin/pi-healthcheck using isolated temp fixtures."""

from __future__ import annotations

import json
import os
from pathlib import Path
import importlib.machinery
import importlib.util
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
HEALTHCHECK = ROOT / "bin/pi-healthcheck"

# Reported regardless of which source the cost figures come from.
COST_METRIC_KEYS = (
    "source", "window_days", "as_of", "sessions", "total_cost",
    "avg_cost", "median_cost", "avg_turns", "avg_tokens", "total_tokens",
)


def write_json(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2), encoding="utf-8")


def write_session(path: Path, cwd: Path | str, cost: float = 0.01,
                  turns: int = 1, mtime: float | None = None) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [{
        "type": "session",
        "version": 3,
        "id": "00000000-0000-7000-8000-000000000000",
        "timestamp": "2026-01-01T00:00:00.000Z",
        "cwd": str(cwd),
    }]
    for _ in range(turns):
        lines.append({
            "type": "message",
            "message": {
                "role": "assistant",
                "model": "test-model",
                "usage": {
                    "input": 10,
                    "output": 5,
                    "totalTokens": 15,
                    "cost": {"total": cost / turns},
                },
            },
        })
    path.write_text(
        "\n".join(json.dumps(line) for line in lines) + "\n",
        encoding="utf-8",
    )
    if mtime is not None:
        os.utime(path, (mtime, mtime))


class PiHealthcheckTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.dotfiles = self.base / "dotfiles"
        self.source_agent = self.dotfiles / "pi" / "agent"
        self.runtime_agent = self.base / "runtime-agent"
        self.active_agent = self.source_agent
        self.runtime_agent.mkdir(parents=True)

        write_json(self.source_agent / "settings.json", {
            "defaultProvider": "test-provider",
            "defaultModel": "test-model",
        })
        write_json(self.source_agent / "trust.json", {})
        write_json(self.source_agent / "observability" / "settings.json", {
            "version": 1,
            "preset": "standard",
            "segments": {"cost": True, "tps": True},
        })
        write_json(
            self.source_agent / "npm" / "node_modules" / "@juanbenjumea"
            / "pi-dynamic-footer" / "package.json",
            {"name": "@juanbenjumea/pi-dynamic-footer", "version": "0.9.0"},
        )
        write_json(self.source_agent / "crashes.json", [])

    def env(self, **overrides):
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("PI_") and k not in ("NO_COLOR", "DOTFILES_DIR")}
        env.update({
            "DOTFILES_DIR": str(self.dotfiles),
            "PI_RUNTIME_DIR": str(self.runtime_agent),
            "PI_CODING_AGENT_DIR": str(self.active_agent),
        })
        env.update({k: str(v) for k, v in overrides.items()})
        return env

    def run_health(self, *args, **env):
        return subprocess.run(
            [sys.executable, str(HEALTHCHECK), *args],
            env=self.env(**env),
            capture_output=True,
            text=True,
            timeout=30,
        )

    def run_json(self, **env):
        result = self.run_health("--json", **env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_json_contract_and_terminal_summary(self):
        sessions = self.source_agent / "sessions"
        write_session(sessions / "recent.jsonl", self.base, cost=0.005)

        report = self.run_json()
        self.assertEqual(report["repo"], "huaxel/dotfiles")
        self.assertIn("timestamp", report)
        self.assertEqual(set(report), {
            "timestamp", "repo", "grades", "details",
            "critical_issues", "recommendations",
        })
        self.assertEqual(set(report["grades"]), {
            "cost_performance", "config_hygiene", "session_storage",
            "reliability", "observability",
        })
        for grade in report["grades"].values():
            self.assertIn(grade["grade"], set("ABCDF"))
            self.assertIsInstance(grade["score"], int)
            self.assertIn("label", grade)
            self.assertIn("note", grade)
        self.assertEqual(report["grades"]["cost_performance"]["grade"], "A")
        self.assertEqual(report["details"]["cost_performance"]["source"], "recent_sessions")
        self.assertAlmostEqual(report["details"]["cost_performance"]["avg_cost"], 0.005)
        self.assertLessEqual(
            set(COST_METRIC_KEYS), set(report["details"]["cost_performance"])
        )
        self.assertEqual(report["grades"]["config_hygiene"]["grade"], "A")
        self.assertEqual(report["grades"]["session_storage"]["grade"], "A")
        self.assertEqual(report["grades"]["reliability"]["grade"], "A")
        self.assertEqual(report["grades"]["observability"]["grade"], "A")

        terminal = self.run_health()
        self.assertEqual(terminal.returncode, 0, terminal.stderr)
        self.assertIn("PI HEALTH CHECK - huaxel/dotfiles", terminal.stdout)
        self.assertIn("Cost & Performance", terminal.stdout)
        self.assertIn("Run with --json for full machine-readable output.", terminal.stdout)
        self.assertNotIn("\x1b[", terminal.stdout)
        for forbidden in ("\u2014", "⚠", "→", "ℹ"):
            self.assertNotIn(forbidden, terminal.stdout)

    def test_cost_uses_recent_sessions_and_ignores_stale_history(self):
        now = time.time()
        sessions = self.source_agent / "sessions"
        write_session(sessions / "recent.jsonl", self.base, cost=0.005)
        old = sessions / "old.jsonl"
        write_session(old, self.base, cost=100.0, mtime=now - 60 * 86400)

        history = self.source_agent / "observability" / "history.jsonl"
        history.write_text(json.dumps({
            "endedAt": int((now - 90 * 86400) * 1000),
            "turns": 20,
            "cost": 500.0,
            "inputTokens": 100,
            "outputTokens": 100,
        }) + "\n", encoding="utf-8")

        report = self.run_json()
        cost = report["details"]["cost_performance"]
        self.assertEqual(cost["source"], "recent_sessions")
        self.assertEqual(cost["sessions"], 1)
        self.assertAlmostEqual(cost["avg_cost"], 0.005)
        obs = report["details"]["observability"]
        self.assertEqual(obs["history_status"], "stale")
        self.assertGreater(obs["history_age_days"], 30)
        self.assertTrue(any("history.jsonl" in rec and "stale" in rec
                            for rec in report["recommendations"]))
        storage = report["details"]["session_storage"]
        self.assertGreaterEqual(storage["old_sessions"], 1)
        self.assertGreater(storage["safe_to_prune_pct"], 0)

    def test_cost_falls_back_to_recent_history_when_no_sessions(self):
        now = time.time()
        history = self.source_agent / "observability" / "history.jsonl"
        rows = [
            {"endedAt": int((now - 86400) * 1000), "turns": 3, "cost": 0.02,
             "inputTokens": 40, "outputTokens": 10},
            {"endedAt": int((now - 60 * 86400) * 1000), "turns": 3, "cost": 9.0,
             "inputTokens": 500, "outputTokens": 500},
        ]
        history.write_text(
            "\n".join(json.dumps(row) for row in rows) + "\n", encoding="utf-8"
        )

        report = self.run_json()
        cost = report["details"]["cost_performance"]
        self.assertEqual(cost["source"], "history_30d")
        self.assertEqual(cost["sessions"], 1)
        self.assertAlmostEqual(cost["avg_cost"], 0.02)
        self.assertAlmostEqual(cost["median_cost"], 0.02)
        self.assertEqual(cost["total_tokens"], 50)
        self.assertEqual(report["grades"]["cost_performance"]["grade"], "B")
        self.assertLessEqual(set(COST_METRIC_KEYS), set(cost))
        self.assertEqual(
            report["details"]["observability"]["history_status"], "fresh"
        )

    def test_storage_detects_duplicate_tree_and_orphans(self):
        now = time.time()
        sessions = self.source_agent / "sessions"
        write_session(sessions / "recent.jsonl", self.base)

        project = sessions / "--home-juan-projects-demo--"
        original = project / "same.jsonl"
        write_session(original, self.base)
        duplicate_root = sessions / "from-dotfiles" / "--home-juan-projects-demo--"
        duplicate = duplicate_root / "same.jsonl"
        duplicate.parent.mkdir(parents=True, exist_ok=True)
        duplicate.write_bytes(original.read_bytes())
        os.utime(duplicate, (now - 5 * 86400, now - 5 * 86400))

        orphan_dir = sessions / "--home-juan-.herdr-worktrees-demo-feature--"
        write_session(
            orphan_dir / "orphan.jsonl",
            "/nonexistent/.herdr/worktrees/demo/feature",
        )

        storage = self.run_json()["details"]["session_storage"]
        self.assertGreater(storage["duplicate_bytes"], 0)
        self.assertGreater(storage["orphan_bytes"], 0)
        self.assertGreaterEqual(storage["worktree_orphan_sessions"], 1)
        self.assertGreater(storage["orphan_sessions"], 0)
        self.assertGreater(storage["safe_to_prune_pct"], 0)
        names = [item["name"] for item in storage["top_projects"]]
        self.assertIn("from-dotfiles (legacy copy)", names)

    def test_config_drift_compares_active_dir_and_flags_trust_cruft(self):
        active = self.base / "active-agent"
        active.mkdir()
        write_json(active / "settings.json", {
            "defaultProvider": "other-provider",
            "defaultModel": "other-model",
        })
        existing = self.base / "existing-project"
        existing.mkdir()
        write_json(active / "trust.json", {
            str(existing): True,
            str(self.base / "deleted-project"): True,
        })
        # Legacy ~/.pi/agent config must not be compared when PI_CODING_AGENT_DIR
        # points somewhere else.
        write_json(self.runtime_agent / "trust.json", {
            "/legacy/runtime/path": True,
            "/another/legacy/path": True,
        })

        report = self.run_json(PI_CODING_AGENT_DIR=active)
        config = report["details"]["config_hygiene"]
        self.assertFalse(config["using_dotfiles_directly"])
        self.assertEqual(config["critical_count"], 2)
        self.assertEqual(config["stale_trust_count"], 1)
        self.assertEqual(report["grades"]["config_hygiene"]["grade"], "F")
        types = {drift["type"] for drift in config["drifts"]}
        self.assertIn("VALUE_DIFF", types)
        self.assertIn("STALE_TRUST_ENTRY", types)
        self.assertFalse(any("/legacy/runtime/path" in drift["key"]
                             for drift in config["drifts"]))
        self.assertTrue(any("Reconcile active config" in rec
                            for rec in report["recommendations"]))

    def test_stale_trust_entries_do_not_count_as_value_drift(self):
        paths = [str(self.base / f"gone-{index}") for index in range(2)]
        write_json(self.source_agent / "trust.json", {path: True for path in paths})

        report = self.run_json()
        config = report["details"]["config_hygiene"]
        self.assertTrue(config["using_dotfiles_directly"])
        self.assertEqual(config["value_drift_count"], 0)
        self.assertEqual(config["stale_trust_count"], 2)
        self.assertEqual(report["grades"]["config_hygiene"]["grade"], "B")
        self.assertTrue(any("stale trust.json" in rec
                            for rec in report["recommendations"]))

    def test_reliability_counts_recent_crashes_and_quota_events(self):
        now = time.time()
        recent = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 5 * 86400))
        old = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 60 * 86400))
        write_json(self.source_agent / "crashes.json", [
            {"timestamp": old, "kind": "uncaught_exception", "message": "old failure"},
            {"timestamp": recent, "kind": "uncaught_exception",
             "message": "ENOSPC: no space left on device, write"},
        ])
        (self.source_agent / "opencode-go-failover.log").write_text(
            "2026-12-10 quota-like error 429\n"
            "2026-12-11 HTTP 429\n",
            encoding="utf-8",
        )

        report = self.run_json()
        rel = report["details"]["reliability"]
        self.assertEqual(rel["crash_count"], 2)
        self.assertEqual(rel["recent_crashes"], 1)
        self.assertEqual(rel["quota_exhaustion_events"], 2)
        self.assertEqual(report["grades"]["reliability"]["grade"], "C")
        self.assertTrue(any("ENOSPC" in message for message in rel["crash_messages"]))
        self.assertTrue(any("Investigate 1 recent crash" in rec
                            for rec in report["recommendations"]))

    def test_observability_flags_disabled_segments_and_missing_sessions(self):
        sessions = self.source_agent / "sessions"
        write_session(sessions / "recent.jsonl", self.base, cost=0.005)
        write_json(self.source_agent / "observability" / "settings.json", {
            "version": 1,
            "segments": {"cost": False, "tps": True},
        })

        report = self.run_json()
        obs = report["details"]["observability"]
        self.assertFalse(obs["segments_cost"])
        self.assertEqual(report["grades"]["observability"]["grade"], "C")
        self.assertTrue(any("cost and tps" in rec
                            for rec in report["recommendations"]))

        sessions.joinpath("recent.jsonl").unlink()
        report = self.run_json()
        self.assertEqual(report["grades"]["observability"]["grade"], "F")
        self.assertEqual(report["details"]["cost_performance"]["source"], "none")
        self.assertLessEqual(
            set(COST_METRIC_KEYS), set(report["details"]["cost_performance"])
        )

    def test_cwd_exists_memoizes_and_skips_foreign_roots(self):
        # Session cwds come from every synced host; macOS /home is autofs and
        # blocks ~5-10 ms per stat, so foreign roots must not be stated at all.
        loader = importlib.machinery.SourceFileLoader("pi_healthcheck", str(HEALTHCHECK))
        spec = importlib.util.spec_from_loader("pi_healthcheck", loader)
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)

        calls = []

        def fake_exists(_path):
            calls.append(str(_path))
            return False

        with mock.patch.object(Path, "exists", fake_exists):
            with mock.patch.object(module.sys, "platform", "darwin"):
                cache = {}
                self.assertFalse(module.cwd_exists("/Users/x/project", cache))
                self.assertFalse(module.cwd_exists("/Users/x/project", cache))
                self.assertEqual(calls, ["/Users/x/project"])
                calls.clear()
                self.assertFalse(module.cwd_exists("/home/juan/project", cache))
                self.assertFalse(module.cwd_exists("/home/juan/other", cache))
                self.assertEqual(calls, [])
            calls.clear()
            with mock.patch.object(module.sys, "platform", "linux"):
                cache = {}
                self.assertFalse(module.cwd_exists("/Users/x/project", cache))
                self.assertEqual(calls, [])
                self.assertFalse(module.cwd_exists("/home/juan/project", cache))
                self.assertEqual(calls, ["/home/juan/project"])


if __name__ == "__main__":
    unittest.main()
