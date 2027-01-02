"""Shared client for the local llama.cpp routers.

Selection order matches bin/ai-commit: an explicit --server (m5 or fram), an
LLAMA_URL override, a router on 127.0.0.1:8000 identified by its loaded models,
then probing maca and fram over the tailnet. Models resolve per server; on fram
with no explicit model the already-loaded model is reused so it is not evicted.
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request

SERVERS = {
    "m5": {
        "url": os.environ.get("M5_LLAMA_URL", "http://maca:8000"),
        "local": "http://127.0.0.1:8000",
        "default_model": "e2b",
        "aliases": {
            "e2b": "ggml-org/gemma-4-E2B-it-GGUF:Q8_0",
            "fast": "ggml-org/gemma-4-E2B-it-GGUF:Q8_0",
            "26b": "ggml-org/gemma-4-26B-A4B-it-GGUF:Q4_0",
            "big": "ggml-org/gemma-4-26B-A4B-it-GGUF:Q4_0",
            "35b": "unsloth/Qwen3.6-35B-A3B-MTP-GGUF:IQ4_XS",
            "lfm3": "ggml-org/LFM3-Omni-2B-GGUF:Q8_0",
        },
    },
    "fram": {
        "url": os.environ.get("FRAMEARCH_LLAMA_URL", "http://fram:8000"),
        "local": "http://127.0.0.1:8000",
        "default_model": None,  # prefer the already-loaded model
        "aliases": {
            "35b": "Qwen3.6-35B-A3B-MTP",
            "fast": "Qwen3.6-35B-A3B-MTP",
            "27b": "Qwen3.8-27B",
            "big": "Qwen3.8-27B",
            "qwen4": "Qwen4-35B-A3B",
            "9b": "Qwen3.5-9B-MTP",
        },
    },
}


def probe(url, timeout=2.0):
    try:
        with urllib.request.urlopen(url.rstrip("/") + "/health", timeout=timeout) as r:
            return r.status == 200
    except (urllib.error.URLError, OSError):
        return False


def list_models(url, timeout=3.0):
    try:
        with urllib.request.urlopen(url.rstrip("/") + "/v1/models", timeout=timeout) as r:
            body = json.loads(r.read())
        return body.get("data") or []
    except (urllib.error.URLError, OSError, ValueError):
        return []


def local_server():
    """Identify the router listening on localhost, if any."""
    url = "http://127.0.0.1:8000"
    if not probe(url):
        return None, None
    ids = [m.get("id") or "" for m in list_models(url)]
    if any("gemma-4-E2B" in i for i in ids):
        return "m5", url
    if ids:
        return "fram", url
    return None, None


def pick_server(prog, name="auto", env_url=None):
    """Return (label, base_url)."""
    if name == "auto" and env_url:
        return "custom", env_url
    llabel, lurl = local_server()
    if name in SERVERS:
        if llabel == name:
            return name, lurl
        return name, SERVERS[name]["url"]
    if llabel:
        return llabel, lurl
    for cand in ("m5", "fram"):
        if probe(SERVERS[cand]["url"]):
            return cand, SERVERS[cand]["url"]
    sys.exit("%s: no llama server reachable (tried localhost, maca, fram)" % prog)


def resolve_model(label, base_url, wanted):
    aliases = SERVERS.get(label, {}).get("aliases", {})
    if wanted:
        return aliases.get(wanted, wanted)
    if label == "fram":
        loaded = [m.get("id") for m in list_models(base_url)
                  if ((m.get("status") or {}).get("value") == "loaded")]
        if loaded:
            return loaded[0]
        return aliases.get("35b")
    return aliases.get(SERVERS.get(label, {}).get("default_model", "e2b"),
                       "ggml-org/gemma-4-E2B-it-GGUF:Q8_0")


def ask(url, model_id, system, prompt, max_tokens, timeout=180):
    payload = {
        "model": model_id,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": prompt},
        ],
        "temperature": 0,
        "seed": 13,
        "max_tokens": max_tokens,
        "stream": False,
        "chat_template_kwargs": {"enable_thinking": False},
    }
    req = urllib.request.Request(
        url.rstrip("/") + "/v1/chat/completions",
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"},
    )
    t0 = time.monotonic()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        body = json.loads(r.read())
    wall = time.monotonic() - t0
    timings = body.get("timings") or {}
    text = (body.get("choices") or [{}])[0].get("message", {}).get("content", "")
    return text, timings, wall


def timing_line(prog, label, model_id, timings, wall):
    return (
        "[%s] %s  server=%s model=%s prompt_n=%s prompt=%.2fs gen=%.2fs "
        "pred_n=%s wall=%.2fs\n"
        % (
            prog,
            time.strftime("%H:%M:%S"),
            label,
            model_id,
            timings.get("prompt_n"),
            (timings.get("prompt_ms") or 0) / 1000.0,
            (timings.get("predicted_ms") or 0) / 1000.0,
            timings.get("predicted_n"),
            wall,
        )
    )
