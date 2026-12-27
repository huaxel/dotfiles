#!/usr/bin/env python3
"""ai-commit — draft (and by default make) a git commit message from the staged
diff using a local llama.cpp router: this Mac (maca) or the Strix Halo box
(fram), both reachable over the tailnet by MagicDNS.

Server selection:
  --server m5 | fram   explicit
  (default) auto: LLAMA_URL if set, else whatever answers on 127.0.0.1:8000
  (this Mac's router, or fram's own HaloBox when run there), else probe
  maca then fram.

Models are resolved per server; on fram with no --model it reuses the
currently loaded model instead of evicting it. Pass any raw model id to use it.

  ai-commit                      generate from staged diff and commit
  ai-commit -p                   print the message only
  ai-commit -a                   stage tracked changes first, then commit
  ai-commit --server fram   use the Strix Halo box
  ai-commit --model 26b          use gemma-4-26B-A4B (m5) / alias list below
  ai-commit --diff-file D        generate from a saved diff (no git commit)

Environment: LLAMA_URL, AI_COMMIT_SERVER, AI_COMMIT_MODEL.
"""

import argparse
import json
import os
import re
import subprocess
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

SYSTEM = (
    "You write git commit messages. Summarize the change in the imperative "
    "mood, focused on what changed and why. Reply with only the commit message: "
    "a single subject line of at most 72 characters, then optionally a blank "
    "line and a short body wrapped at 72 columns. No code fences, no quotes, no "
    "prefix like 'Commit message:', no extra commentary."
)
USER_TMPL = (
    "Changed files:\n{stat}\n\nDiff:\n{diff}\n\n"
    "Write the commit message for this change."
)


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def git_diff(args):
    return run(["git", "diff", "--no-color", "--no-ext-diff"] + args)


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


def pick_server(name):
    """Return (label, base_url)."""
    env_url = os.environ.get("LLAMA_URL")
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
    sys.exit("ai-commit: no llama server reachable (tried localhost, maca, fram)")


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


def ask(url, model_id, prompt, max_tokens, timeout=180):
    payload = {
        "model": model_id,
        "messages": [
            {"role": "system", "content": SYSTEM},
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


def clean_message(text):
    text = text.strip()
    if text.startswith("```"):
        text = re.sub(r"^```[a-zA-Z]*\n?", "", text)
        text = re.sub(r"\n?```$", "", text).strip()
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        text = text[1:-1].strip()
    text = re.sub(r"(?i)^commit message:\s*", "", text)
    text = "\n".join(line.rstrip() for line in text.splitlines())
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    return text


def main():
    ap = argparse.ArgumentParser(description="Draft a git commit message with a local llama server.")
    ap.add_argument("-p", "--print", dest="print_only", action="store_true",
                    help="print the message instead of committing")
    ap.add_argument("-a", "--all", action="store_true",
                    help="stage tracked changes before generating")
    ap.add_argument("--server", default=os.environ.get("AI_COMMIT_SERVER", "auto"),
                    help="m5, fram, or auto (default)")
    ap.add_argument("--model", default=os.environ.get("AI_COMMIT_MODEL"),
                    help="alias for the chosen server, or a raw model id")
    ap.add_argument("--url", help="override the server base URL")
    ap.add_argument("--diff-file", help="read a diff from this file instead of git")
    ap.add_argument("--max-chars", type=int, default=9000,
                    help="cap on diff text sent to the model")
    ap.add_argument("--max-tokens", type=int, default=220)
    ap.add_argument("--timeout", type=float, default=180.0)
    ap.add_argument("git_args", nargs="*", help="extra args passed to git commit")
    args = ap.parse_args()

    label, base_url = pick_server(args.server)
    if args.url:
        label, base_url = "custom", args.url
    model_id = resolve_model(label, base_url, args.model)
    if not model_id:
        sys.exit("ai-commit: could not resolve a model id for %s" % label)

    if args.all and not args.diff_file:
        r = run(["git", "add", "-u"])
        if r.returncode != 0:
            sys.stderr.write(r.stderr)
            return 1

    if args.diff_file:
        with open(args.diff_file) as fh:
            diff = fh.read()
        stat = ""
    else:
        d = git_diff(["--cached"])
        if d.returncode != 0:
            sys.stderr.write(d.stderr)
            return 1
        diff = d.stdout
        if not diff.strip():
            sys.stderr.write("ai-commit: no staged changes (use -a or git add)\n")
            return 1
        st = git_diff(["--cached", "--name-status"])
        stat = st.stdout.strip()

    if not diff.strip():
        sys.stderr.write("ai-commit: empty diff\n")
        return 1

    truncated = False
    if len(diff) > args.max_chars:
        diff = diff[: args.max_chars]
        truncated = True
    prompt = USER_TMPL.format(
        stat=stat or "(not available)",
        diff="```diff\n" + diff + ("\n[... diff truncated ...]\n" if truncated else "\n") + "```",
    )
    try:
        text, timings, wall = ask(base_url, model_id, prompt, args.max_tokens, args.timeout)
    except (urllib.error.URLError, OSError, TimeoutError) as exc:
        sys.stderr.write("ai-commit: cannot reach %s: %s\n" % (base_url, exc))
        return 1

    msg = clean_message(text)
    if not msg:
        sys.stderr.write("ai-commit: model returned an empty message\n")
        return 1

    prompt_ms = timings.get("prompt_ms")
    pred_ms = timings.get("predicted_ms")
    sys.stderr.write(
        "[ai-commit] %s  server=%s model=%s prompt_n=%s prompt=%.2fs gen=%.2fs "
        "pred_n=%s wall=%.2fs\n"
        % (
            time.strftime("%H:%M:%S"),
            label,
            model_id,
            timings.get("prompt_n"),
            (prompt_ms or 0) / 1000.0,
            (pred_ms or 0) / 1000.0,
            timings.get("predicted_n"),
            wall,
        )
    )

    if args.print_only or args.diff_file:
        sys.stdout.write(msg + "\n")
        return 0

    sys.stderr.write("--- commit message ---\n" + msg + "\n----------------------\n")
    r = run(["git", "commit", "-F", "-"] + args.git_args, input=msg)
    if r.returncode != 0:
        sys.stderr.write(r.stdout)
        sys.stderr.write(r.stderr)
        return r.returncode
    sys.stderr.write(r.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
