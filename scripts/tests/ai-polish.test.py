#!/usr/bin/env python3
"""Exercise ai-polish against a fake llama router: no real model needed."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = Path(os.environ.get("AI_POLISH_TEST_BIN",
                          ROOT / "blood/ai_polish/ai-polish.py"))


def script_cmd(path):
    return ["python3", str(path)] if str(path).endswith(".py") else [str(path)]


class FakeRouter(BaseHTTPRequestHandler):
    reply = "Polished text."
    requests = []

    def log_message(self, *args):
        pass

    def _json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/v1/models":
            self._json(200, {"data": [{"id": "test-model"}]})
        else:
            self._json(404, {})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        payload = json.loads(self.rfile.read(length))
        type(self).requests.append(payload)
        if self.path != "/v1/chat/completions":
            self._json(404, {})
            return
        self._json(200, {
            "choices": [{"message": {"content": type(self).reply}}],
            "timings": {"prompt_n": 10, "prompt_ms": 100, "predicted_n": 5,
                        "predicted_ms": 200},
        })


class AiPolishTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = HTTPServer(("127.0.0.1", 0), FakeRouter)
        cls.url = "http://127.0.0.1:%d" % cls.server.server_address[1]
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        FakeRouter.requests = []
        FakeRouter.reply = "Polished text."
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = {k: v for k, v in os.environ.items()
                    if k not in ("LLAMA_URL", "AI_POLISH_SERVER", "AI_POLISH_MODEL")}

    def run_tool(self, *args, stdin="", env=None, explicit_server=True):
        e = dict(self.env)
        e.update(env or {})
        cmd = script_cmd(SCRIPT)
        if explicit_server:
            cmd += ["--url", self.url, "--model", "test-model"]
        return subprocess.run(
            [*cmd, *args],
            input=stdin, text=True, capture_output=True, timeout=20, env=e)

    def test_stdin_request_payload_and_clean_stdout(self):
        FakeRouter.reply = "Fixed wording.\n"
        r = self.run_tool(stdin="Fix me please\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, "Fixed wording.\n")
        self.assertEqual(len(FakeRouter.requests), 1)
        p = FakeRouter.requests[0]
        self.assertEqual(p["model"], "test-model")
        self.assertEqual(p["messages"][0]["role"], "system")
        self.assertEqual(p["messages"][1], {"role": "user", "content": "Fix me please\n"})
        self.assertEqual(p["temperature"], 0)
        self.assertEqual(p["seed"], 13)
        self.assertFalse(p["stream"])
        self.assertEqual(p["chat_template_kwargs"], {"enable_thinking": False})
        self.assertIn("copy editor", p["messages"][0]["content"])
        self.assertIn("[ai-polish]", r.stderr)

    def test_llama_url_env_selects_custom_server(self):
        r = self.run_tool(stdin="draft\n", env={"LLAMA_URL": self.url},
                          explicit_server=False)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, "Polished text.\n")
        self.assertEqual(FakeRouter.requests[0]["model"],
                         "ggml-org/gemma-4-E2B-it-GGUF:Q8_0")
        self.assertIn("server=custom", r.stderr)

    def test_model_env_overrides_resolution(self):
        r = self.run_tool(stdin="draft\n",
                          env={"LLAMA_URL": self.url,
                               "AI_POLISH_MODEL": "raw-model"},
                          explicit_server=False)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(FakeRouter.requests[0]["model"], "raw-model")
        self.assertIn("model=raw-model", r.stderr)

    def test_tone_language_and_instruction_reach_system_prompt(self):
        r = self.run_tool("--tone", "concise", "--language", "German",
                          "-x", "keep bullet points", stdin="hello there\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        system = FakeRouter.requests[0]["messages"][0]["content"]
        self.assertIn("Target tone: concise.", system)
        self.assertIn("Write the result in German.", system)
        self.assertIn("keep bullet points", system)

    def test_code_fence_is_unwrapped(self):
        FakeRouter.reply = "```text\nClean output.\n```\n"
        r = self.run_tool(stdin="dirty\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, "Clean output.\n")

    def test_in_place_preserves_trailing_newline_and_mode(self):
        target = self.root / "note.txt"
        target.write_text("dirty draft\n")
        target.chmod(0o600)
        FakeRouter.reply = "clean draft"
        r = self.run_tool(str(target), "-i")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, "")
        self.assertEqual(target.read_text(), "clean draft\n")
        self.assertEqual(target.stat().st_mode & 0o777, 0o600)

    def test_file_without_in_place_writes_stdout_only(self):
        target = self.root / "note.txt"
        target.write_text("draft")
        r = self.run_tool(str(target))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, "Polished text.\n")
        self.assertEqual(target.read_text(), "draft")

    def test_empty_input_fails_without_request(self):
        r = self.run_tool(stdin="  \n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("no input text", r.stderr)
        self.assertEqual(FakeRouter.requests, [])

    def test_oversize_input_refused_unless_truncate(self):
        big = "a" * 50
        r = self.run_tool("--max-chars", "20", stdin=big + "\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("above --max-chars 20", r.stderr)
        self.assertEqual(FakeRouter.requests, [])
        r = self.run_tool("--max-chars", "20", "--truncate", stdin=big + "\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(FakeRouter.requests[0]["messages"][1]["content"], "a" * 20)

    def test_in_place_requires_file(self):
        r = self.run_tool("-i", stdin="text\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("--in-place needs a FILE", r.stderr)

    def test_empty_model_reply_fails(self):
        FakeRouter.reply = "   "
        r = self.run_tool(stdin="text\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("empty text", r.stderr)

    def test_unreachable_server_fails(self):
        r = subprocess.run(
            [*script_cmd(SCRIPT), "--url", "http://127.0.0.1:9",
             "--model", "x"],
            input="text\n", text=True, capture_output=True, timeout=20,
            env=self.env)
        self.assertEqual(r.returncode, 1)
        self.assertIn("cannot reach", r.stderr)


if __name__ == "__main__":
    unittest.main()
