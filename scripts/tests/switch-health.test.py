#!/usr/bin/env python3
"""Checks the post-switch health gate against a stub systemctl.

The gate decides whether an unattended switch rolls back, so its verdict on a
stopped unit is the part that has to be right.
"""

from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "switch-health.sh"

STUB = """#!/usr/bin/env bash
dead="__DEAD__"
last="${!#}"
case " $dead " in
  *" $last "*) exit 3 ;;
esac
exit 0
"""


def run(dead: list[str], units: str | None = None) -> subprocess.CompletedProcess:
    with tempfile.TemporaryDirectory() as raw:
        fake = Path(raw) / "systemctl"
        fake.write_text(STUB.replace("__DEAD__", " ".join(dead)), encoding="utf-8")
        fake.chmod(0o755)
        env = {"SYSTEMCTL": str(fake), "PATH": "/usr/bin:/bin"}
        if units is not None:
            env["SWITCH_HEALTH_UNITS"] = units
        return subprocess.run(
            ["bash", str(SCRIPT)], capture_output=True, text=True, env=env, check=False
        )


def test_everything_active_is_healthy():
    done = run([])
    assert done.returncode == 0, done.stderr
    assert "all 2 gated unit(s) active" in done.stdout, done.stdout


def test_a_stopped_unit_fails_the_gate():
    done = run(["rex.service"])
    assert done.returncode == 1, (done.returncode, done.stdout, done.stderr)
    assert "DEAD user/rex.service" in done.stderr, done.stderr
    assert "1 of 2 gated unit(s) not active" in done.stderr, done.stderr


def test_user_scope_passes_the_user_flag():
    with tempfile.TemporaryDirectory() as raw:
        fake = Path(raw) / "systemctl"
        fake.write_text(
            "#!/usr/bin/env bash\ncase \"$1\" in --user) exit 0 ;; *) exit 3 ;; esac\n",
            encoding="utf-8",
        )
        fake.chmod(0o755)
        env = {
            "SYSTEMCTL": str(fake),
            "PATH": "/usr/bin:/bin",
            "SWITCH_HEALTH_UNITS": "user:rex.service",
        }
        done = subprocess.run(
            ["bash", str(SCRIPT)], capture_output=True, text=True, env=env, check=False
        )
        assert done.returncode == 0, done.stderr


def test_unknown_scope_is_not_silently_healthy():
    done = run([], units="kernel:rex.service")
    assert done.returncode == 2, done.returncode
    assert "unknown scope" in done.stderr, done.stderr
    assert "invalid unit spec" in done.stderr, done.stderr


def test_empty_list_refuses_to_report_healthy():
    done = run([], units=" ")
    assert done.returncode == 2, done.returncode
    assert "no units to check" in done.stderr, done.stderr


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
