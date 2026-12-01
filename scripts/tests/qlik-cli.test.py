"""Exercise the real subprocess/socket lifecycle without a browser or credentials."""

import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

CLI = Path(__file__).resolve().parents[2] / "bin/qlik"
FAKE = """
from contextlib import asynccontextmanager
from pathlib import Path
import os
@asynccontextmanager
async def browser_page(url):
    with (Path(os.environ['HOME'])/'logins').open('a') as f: f.write('login\\n')
    yield object()
class BrowserEngineTransport:
    def __init__(self,*args,**kw): pass
class EngineSession:
    def __init__(self,*args): pass
    async def connect(self): pass
    async def close(self): pass
    async def open_doc(self,app): self.handle=app; return self
    async def rpc(self,h,m,*args):
        if m=='GetDocList': return {'qDocList':[]}
        if m=='GetObjects': return {'qList':[{'qInfo':{'qId':h}}]}
        if m=='GetTablesAndKeys': return {'qtr':[{'qFields':[{'qName':'demo'}]}]}
        raise AssertionError(m)
"""


class Lifecycle(unittest.TestCase):
    def test_two_terminals(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            (p / "python/.venv/bin").mkdir(parents=True)
            (p / "qlik/tools").mkdir(parents=True)
            (p / "python/.venv/bin/python").symlink_to(sys.executable)
            (p / "qlik/tools/qlik_engine.py").write_text(FAKE)
            env = dict(
                os.environ,
                HOME=tmp,
                QLIK_ATOM_ROOT=tmp,
                XDG_RUNTIME_DIR=tmp,
                QLIK_CONNECTION="work",
            )

            def call(*args, ok=True):
                r = subprocess.run(
                    [CLI, *args], env=env, capture_output=True, text=True, timeout=90
                )
                self.assertEqual(r.returncode == 0, ok, r.stderr)
                return json.loads(r.stdout if ok else r.stderr)

            url = "https://example.invalid/proxy"
            try:
                with concurrent.futures.ThreadPoolExecutor(2) as pool:
                    statuses = list(
                        pool.map(
                            lambda _: call("connect", "work", "--url", url), range(2)
                        )
                    )
                self.assertEqual(statuses[0]["pid"], statuses[1]["pid"])
                for _ in range(40):
                    if call("connections")[0]["state"] == "ready":
                        break
                    time.sleep(0.05)
                self.assertEqual((p / "logins").read_text(), "login\n")
                self.assertEqual(call("apps"), [])
                call("connect", "alias", "--url", url, ok=False)
                call("connect", "work", "--url", "https://other.invalid", ok=False)
                for i in [1, 2]:
                    app = f"00000000-0000-0000-0000-{i:012}"
                    call("use", app, "--context", str(i))
                for i in [1, 2]:
                    self.assertEqual(
                        call("sheets", "--context", str(i))[0]["id"],
                        f"00000000-0000-0000-0000-{i:012}",
                    )
                self.assertEqual(call("fields", "--context", "1"), ["demo"])
                call("connect", "bad", "--url", "http://example.invalid", ok=False)
            finally:
                call("disconnect", "work")
            for _ in range(40):
                if not call("connections"):
                    break
                time.sleep(0.05)
            self.assertEqual(call("connections"), [])


if __name__ == "__main__":
    unittest.main()
