#!/usr/bin/env python3
"""Exercise pi-image-offload on isolated temp session fixtures."""
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/pi-image-offload.py"


def image_entry(png: bytes) -> str:
    return json.dumps({
        "type": "message",
        "message": {
            "role": "user",
            "content": [{
                "type": "image",
                "data": base64.b64encode(png).decode("ascii"),
                "mimeType": "image/png",
            }],
        },
    }) + "\n"


class ImageOffloadTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.sessions = self.root / "sessions"
        self.sessions.mkdir()
        self.store = self.root / "store"
        self.png = b"\x89PNG\r\n\x1a\n" + b"payload" * 8
        self.sha = hashlib.sha256(self.png).hexdigest()
        self.session = self.sessions / "session.jsonl"
        self.session.write_text(image_entry(self.png), encoding="utf-8")

    def run_script(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--no-skip-active", str(self.session),
             "--store", str(self.store), *args],
            text=True, capture_output=True, check=False,
        )

    def test_dry_run_reports_would_store_and_writes_nothing(self):
        before = self.session.read_bytes()
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("dry-run:", result.stdout)
        self.assertIn("would store: 1 unique blobs, 64 bytes", result.stdout)
        self.assertNotIn("image store:", result.stdout)
        self.assertFalse(self.store.exists())
        self.assertEqual(self.session.read_bytes(), before)

    def test_apply_stores_blob_and_replaces_image_with_marker(self):
        result = self.run_script("--apply")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("image store: 1 unique blobs, 64 bytes", result.stdout)
        blob = self.store / f"{self.sha}.png"
        self.assertTrue(blob.is_file())
        self.assertEqual(blob.read_bytes(), self.png)
        text = self.session.read_text(encoding="utf-8")
        self.assertIn(f"[pi-image sha256={self.sha} mime=image/png bytes=64]", text)
        self.assertNotIn('"type": "image"', text)

        again = self.run_script()
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("would store: 0 unique blobs, 0 bytes", again.stdout)


if __name__ == "__main__":
    unittest.main()
