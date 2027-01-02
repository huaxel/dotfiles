#!/usr/bin/env python3
"""Checks for the cross-layer drift audit used by 'just outdated'.

The classification rules are the part that silently rots: a tag-pinned plugin
counted as "behind" sends someone chasing a release branch, and a semver guess
on a commit hash reports drift that is not there.
"""

from __future__ import annotations

import importlib.util
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "pkg-outdated.py"

spec = importlib.util.spec_from_file_location("pkg_outdated", SCRIPT)
assert spec and spec.loader
audit = importlib.util.module_from_spec(spec)
# dataclasses resolves the defining module by name while decorating.
sys.modules[spec.name] = audit
spec.loader.exec_module(audit)


def git(cwd: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(cwd), *args], capture_output=True, text=True, check=True
    ).stdout.strip()


def make_plugin(temp: Path) -> Path:
    repo = temp / "plugin"
    repo.mkdir()
    git(repo, "init", "-q", "-b", "main")
    git(repo, "config", "user.email", "test@example.com")
    git(repo, "config", "user.name", "test")
    # --set-upstream-to only accepts a remote-tracking ref of a configured remote.
    git(repo, "remote", "add", "origin", ".")
    (repo / "f.lua").write_text("return 1\n", encoding="utf-8")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "one")
    return repo


def test_current_when_upstream_matches():
    with tempfile.TemporaryDirectory() as raw:
        repo = make_plugin(Path(raw))
        head = git(repo, "rev-parse", "HEAD")
        git(repo, "update-ref", "refs/remotes/origin/main", head)
        git(repo, "branch", "-q", "--set-upstream-to=origin/main", "main")
        entry = audit.nvim_entry(repo)
        assert entry.status == "current", entry
        assert entry.latest == "current", entry


def test_behind_counts_upstream_commits():
    with tempfile.TemporaryDirectory() as raw:
        repo = make_plugin(Path(raw))
        base = git(repo, "rev-parse", "HEAD")
        (repo / "f.lua").write_text("return 2\n", encoding="utf-8")
        git(repo, "commit", "-qam", "two")
        git(repo, "update-ref", "refs/remotes/origin/main", git(repo, "rev-parse", "HEAD"))
        git(repo, "reset", "-q", "--hard", base)
        git(repo, "branch", "-q", "--set-upstream-to=origin/main", "main")
        entry = audit.nvim_entry(repo)
        assert entry.status == "behind", entry
        assert entry.latest == "1 behind", entry


def test_release_tag_is_pinned_not_behind():
    with tempfile.TemporaryDirectory() as raw:
        repo = make_plugin(Path(raw))
        base = git(repo, "rev-parse", "HEAD")
        git(repo, "tag", "v1.0.0")
        (repo / "f.lua").write_text("return 2\n", encoding="utf-8")
        git(repo, "commit", "-qam", "two")
        git(repo, "update-ref", "refs/remotes/origin/main", git(repo, "rev-parse", "HEAD"))
        git(repo, "reset", "-q", "--hard", base)
        entry = audit.nvim_entry(repo)
        assert entry.status == "pinned", entry
        assert entry.latest == "v1.0.0", entry


def test_version_verdicts():
    assert audit.verdict("0.5.1", "0.5.5") == "behind"
    assert audit.verdict("0.5.5", "0.5.5") == "current"
    assert audit.verdict("0.7.1", "0.1.0") == "ahead"
    assert audit.verdict("1.14.0", "") == "unknown"
    assert audit.verdict("v1.10.2", "v1.10.2", pinned=True) == "pinned"
    assert audit.newer("0.5.0", "0.5.0.dev1") is False


def test_bump_specs_moves_only_behind_ranges():
    # The trap this exists for: a caret range on 0.13.5 can never reach 0.90.0.
    deps = {"transparent": "^0.13.5", "todo": "^2.16.0", "unknown": "^0.1.0"}
    latest = {"transparent": "0.90.0", "todo": "2.16.0", "unknown": "?"}
    assert audit.bump_specs(deps, latest) == {"transparent": "^0.90.0"}


def test_report_groups_by_layer_and_summarizes():
    entries = [
        audit.Entry("pins", "browse", "0.5.1", "0.5.5", "behind"),
        audit.Entry("uv", "pre-commit", "4.6.2", "4.7.0", "behind"),
        audit.Entry("uv", "qlix", "0.9.6", "0.9.6", "current"),
    ]
    report = audit.format_report(entries)
    assert "pins:" in report and "uv:" in report
    assert "BEHIND" in report
    summary = audit.summarize(entries)
    assert summary == "2 layers, 3 entries: 2 behind, 1 current", summary


if __name__ == "__main__":
    failures = 0
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            try:
                fn()
                print(f"ok: {name}")
            except AssertionError as error:
                failures += 1
                print(f"FAIL: {name}: {error}")
    raise SystemExit(1 if failures else 0)
