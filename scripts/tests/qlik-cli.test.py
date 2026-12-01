"""Exercise the real subprocess/socket lifecycle without a browser or credentials."""

import concurrent.futures
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest

CLI = Path(__file__).resolve().parents[2] / "bin/qlik"

FAKE = """
import asyncio
from contextlib import asynccontextmanager
from pathlib import Path
import os

class QlikSessionLimitError(Exception):
    pass

class FakePage:
    def __init__(self):
        self._handlers = {}
    def on(self, event, cb):
        self._handlers[event] = cb
    def emit_close(self):
        cb = self._handlers.get('close')
        if cb:
            cb()

@asynccontextmanager
async def browser_page(url):
    home = Path(os.environ['HOME'])
    if os.environ.get('FAKE_FAIL_LOGIN'):
        raise RuntimeError('browser window closed before Hub\\nsecret line 2')
    if os.environ.get('FAKE_BLOCK_LOGIN'):
        (home / 'login-started').touch()
        await asyncio.Event().wait()
    with (home / 'logins').open('a') as f:
        f.write('login\\n')
    page = FakePage()
    async def close_when_requested():
        while not (home / 'close-page').exists():
            await asyncio.sleep(0.01)
        page.emit_close()
    close_task = asyncio.create_task(close_when_requested())
    try:
        yield page
    finally:
        close_task.cancel()
        if os.environ.get('FAKE_HANG_CLEANUP'):
            (home / 'cleanup-started').touch()
            await asyncio.Event().wait()
        if (home / 'rpc-started').exists() and not (home / 'engine-closed').exists():
            (home / 'browser-closed-too-early').touch()
        with (home / 'cleanups').open('a') as f:
            f.write('cleanup\\n')

class BrowserEngineTransport:
    def __init__(self, *args, **kw):
        pass

class EngineSession:
    def __init__(self, *args):
        pass
    async def connect(self):
        pass
    async def close(self):
        if os.environ.get('FAKE_BLOCK_RPC'):
            (Path(os.environ['HOME']) / 'engine-closed').touch()
    async def open_doc(self, app):
        self.handle = app
        return self
    async def rpc(self, h, m, *args):
        if m == 'GetDocList':
            if os.environ.get('FAKE_SESSION_LIMIT'):
                raise QlikSessionLimitError('session limit reached (code 1001)')
            if os.environ.get('FAKE_BLOCK_RPC'):
                home = Path(os.environ['HOME'])
                (home / 'rpc-started').touch()
                while not (home / 'release-rpc').exists():
                    await asyncio.sleep(0.01)
                if (home / 'cleanups').exists():
                    raise RuntimeError('browser closed before the RPC finished')
            return {
                'qDocList': [
                    {'qDocId': 'b-id', 'qTitle': 'Zeta'},
                    {'qDocId': 'a-id', 'qDocName': 'alpha'},
                ]
            }
        if m == 'GetObjects':
            return {'qList': [{'qInfo': {'qId': h}, 'qMeta': None}]}
        if m == 'GetTablesAndKeys':
            return {'qtr': [{'qFields': [{'qName': 'demo'}]}]}
        raise AssertionError(m)
"""


def make_env(tmp, **extra):
    p = Path(tmp)
    (p / "python/.venv/bin").mkdir(parents=True, exist_ok=True)
    (p / "qlik/tools").mkdir(parents=True, exist_ok=True)
    py = p / "python/.venv/bin/python"
    if not py.exists():
        py.symlink_to(sys.executable)
    (p / "qlik/tools/qlik_engine.py").write_text(FAKE)
    return dict(
        os.environ,
        HOME=tmp,
        QLIK_ATOM_ROOT=tmp,
        XDG_RUNTIME_DIR=tmp,
        QLIK_CONNECTION="work",
        LD_LIBRARY_PATH=os.environ.get("LD_LIBRARY_PATH") or "/nonexistent",
        **extra,
    )


class Lifecycle(unittest.TestCase):
    def _call(self, env, *args, ok=True, timeout=30):
        r = subprocess.run(
            [CLI, *args],
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        self.assertEqual(r.returncode == 0, ok, f"stdout={r.stdout!r} stderr={r.stderr!r}")
        return json.loads(r.stdout if ok else r.stderr)

    def test_two_terminals(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            env = make_env(tmp)
            url = "https://example.invalid/proxy"
            try:
                with concurrent.futures.ThreadPoolExecutor(2) as pool:
                    statuses = list(
                        pool.map(
                            lambda _: self._call(env, "connect", "work", "--url", url),
                            range(2),
                        )
                    )
                self.assertEqual(statuses[0]["pid"], statuses[1]["pid"])
                ready = self._call(
                    env, "connect", "work", "--url", "https://EXAMPLE.INVALID:443/proxy/", "--wait"
                )
                self.assertEqual(ready["state"], "ready")
                self.assertEqual((p / "logins").read_text(), "login\n")
                self.assertEqual(
                    self._call(env, "apps"),
                    [{"id": "a-id", "name": "alpha"}, {"id": "b-id", "name": "Zeta"}],
                )
                self._call(env, "connect", "alias", "--url", url, ok=False)
                self._call(env, "connect", "work", "--url", "https://other.invalid", ok=False)
                for i in [1, 2]:
                    app = f"00000000-0000-0000-0000-{i:012}"
                    self._call(env, "use", app, "--context", str(i))
                for i in [1, 2]:
                    self.assertEqual(
                        self._call(env, "sheets", "--context", str(i))[0],
                        {"id": f"00000000-0000-0000-0000-{i:012}", "title": None},
                    )
                self.assertEqual(self._call(env, "fields", "--context", "1"), ["demo"])
                for bad_url in (
                    "http://example.invalid",
                    "https://example.invalid:abc/proxy",
                    "https://example.invalid/proxy/hub",
                    "https://example.invalid/proxy/sense/app/123",
                    "https://user@example.invalid/proxy",
                    "https://example.invalid/proxy?x=1",
                ):
                    self._call(env, "connect", "bad", "--url", bad_url, ok=False)
            finally:
                res = self._call(env, "disconnect", "work")
                self.assertTrue(res["stopped"])
            self.assertEqual(self._call(env, "connections"), [])
            self.assertEqual((p / "cleanups").read_text(), "cleanup\n")
            # Immediate reconnect after disconnect succeeds cleanly.
            status = self._call(env, "connect", "work", "--url", url, "--wait")
            self.assertEqual(status["state"], "ready")
            self._call(env, "disconnect", "work")
            self.assertEqual(self._call(env, "connections"), [])

    def _wait_until(self, predicate):
        deadline = time.monotonic() + 10
        while not predicate():
            if time.monotonic() >= deadline:
                self.fail("timed out waiting for broker test condition")
            time.sleep(0.02)

    def test_status_and_sigterm_drain_active_rpc(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            env = make_env(tmp, FAKE_BLOCK_RPC="1")
            url = "https://example.invalid/proxy"
            status = self._call(env, "connect", "work", "--url", url, "--wait")
            pid = status["pid"]
            try:
                with concurrent.futures.ThreadPoolExecutor(1) as pool:
                    fut = pool.submit(self._call, env, "apps")
                    try:
                        self._wait_until((p / "rpc-started").exists)
                        self.assertEqual(self._call(env, "connections")[0]["state"], "ready")
                        os.kill(pid, signal.SIGTERM)
                        error = self._call(env, "apps", ok=False)
                        self.assertIn("disconnecting", error["error"])
                        self.assertFalse((p / "cleanups").exists())
                    finally:
                        (p / "release-rpc").touch()
                    self.assertEqual(len(fut.result()), 2)
                self._wait_until(lambda: not self._call(env, "connections"))
                self.assertTrue((p / "engine-closed").exists())
                self.assertEqual((p / "cleanups").read_text(), "cleanup\n")
            finally:
                if self._call(env, "connections"):
                    self._call(env, "disconnect", "work")

    def test_disconnect_cancels_overdue_rpc(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            env = make_env(tmp, FAKE_BLOCK_RPC="1")
            url = "https://example.invalid/proxy"
            self._call(env, "connect", "work", "--url", url, "--wait")
            try:
                with concurrent.futures.ThreadPoolExecutor(1) as pool:
                    client = pool.submit(self._call, env, "apps", ok=False)
                    self._wait_until((p / "rpc-started").exists)
                    self.assertTrue(self._call(env, "disconnect", "work")["stopped"])
                    self.assertIn("cancelled during broker shutdown", client.result()["error"])
                self.assertTrue((p / "engine-closed").exists())
                self.assertFalse((p / "browser-closed-too-early").exists())
                self.assertEqual((p / "cleanups").read_text(), "cleanup\n")
            finally:
                if self._call(env, "connections"):
                    self._call(env, "disconnect", "work")

    def test_stalled_browser_cleanup_does_not_hold_broker_lease(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            env = make_env(tmp, FAKE_HANG_CLEANUP="1")
            url = "https://example.invalid/proxy"
            before = self._call(env, "connect", "work", "--url", url, "--wait")
            stopped = self._call(env, "disconnect", "work", timeout=25)
            self.assertTrue(stopped["stopped"])
            self.assertTrue((p / "cleanup-started").exists())
            self.assertFalse((p / "cleanups").exists())
            self.assertEqual(self._call(env, "connections"), [])
            del env["FAKE_HANG_CLEANUP"]
            try:
                after = self._call(env, "connect", "work", "--url", url, "--wait")
                self.assertNotEqual(before["pid"], after["pid"])
            finally:
                if self._call(env, "connections"):
                    self.assertTrue(self._call(env, "disconnect", "work")["stopped"])

    def test_disconnect_cancels_pending_sign_in(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            env = make_env(tmp, FAKE_BLOCK_LOGIN="1")
            url = "https://example.invalid/proxy"
            try:
                status = self._call(env, "connect", "work", "--url", url)
                self.assertEqual(status["state"], "signing-in")
                self._wait_until((p / "login-started").exists)
                error = self._call(
                    env, "connect", "work", "--url", url, "--wait", "--timeout", "0.1", ok=False
                )
                self.assertIn("timed out waiting", error["error"])
                with socket.socket(socket.AF_UNIX) as client:
                    client.settimeout(3)
                    client.connect(str(p / "qlik-cli/work.sock"))
                    client.shutdown(socket.SHUT_WR)
                    self.assertEqual(client.recv(1), b"")
                self.assertTrue(self._call(env, "disconnect", "work")["stopped"])
                self.assertEqual(self._call(env, "connections"), [])
                self.assertFalse((p / "logins").exists())
            finally:
                if self._call(env, "connections"):
                    self._call(env, "disconnect", "work")

    def test_browser_close_exits_broker(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            env = make_env(tmp)
            url = "https://example.invalid/proxy"
            try:
                self._call(env, "connect", "work", "--url", url, "--wait")
                (p / "close-page").touch()
                self._wait_until(lambda: not self._call(env, "connections"))
                self.assertEqual((p / "cleanups").read_text(), "cleanup\n")
            finally:
                if self._call(env, "connections"):
                    self._call(env, "disconnect", "work")

    def test_login_failure_and_session_limit(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = make_env(tmp, FAKE_FAIL_LOGIN="1")
            url = "https://example.invalid/proxy"
            try:
                err = self._call(env, "connect", "work", "--url", url, "--wait", ok=False)
                self.assertIn("sign-in-failed", err["error"])
                self.assertIn("browser window closed before Hub", err["error"])
                self.assertNotIn("secret line 2", err["error"])
            finally:
                if self._call(env, "connections"):
                    self._call(env, "disconnect", "work")

        with tempfile.TemporaryDirectory() as tmp:
            env = make_env(tmp, FAKE_SESSION_LIMIT="1")
            url = "https://example.invalid/proxy"
            try:
                self._call(env, "connect", "work", "--url", url, "--wait")
                err = self._call(env, "apps", ok=False)
                self.assertIn("QlikSessionLimitError", err["error"])
                self.assertEqual(self._call(env, "connections")[0]["state"], "session-limit")
                err2 = self._call(env, "apps", ok=False)
                self.assertIn("session-limit", err2["error"])
            finally:
                self._call(env, "disconnect", "work")

    def test_cli_error_messages(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = make_env(tmp)
            err = self._call(env, "apps", ok=False)
            self.assertIn("no active connection named 'work'", err["error"])
            err_use = self._call(
                env, "use", "00000000-0000-0000-0000-000000000001", ok=False
            )
            self.assertIn("--context", err_use["error"])
            self.assertNotIn("--app", err_use["error"])
            bad_root = dict(env, QLIK_ATOM_ROOT=str(Path(tmp) / "missing"))
            err_root = self._call(
                bad_root, "connect", "work", "--url", "https://example.invalid/proxy", ok=False
            )
            self.assertIn("QLIK_ATOM_ROOT", err_root["error"])
            err_timeout = self._call(
                env, "connect", "work", "--url", "https://example.invalid", "--timeout", "nan", ok=False
            )
            self.assertIn("finite and positive", err_timeout["error"])


if __name__ == "__main__":
    unittest.main()
