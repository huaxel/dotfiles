#!/usr/bin/env python3
"""ai-polish — rewrite text with a local llama.cpp router: fix grammar,
spelling, punctuation and clarity, and improve flow, while preserving meaning,
facts, tone, structure and language.

Input comes from stdin, or from a FILE argument ("-" means stdin). The result
goes to stdout; -i rewrites FILE in place (same trailing newline as the input).

  ai-polish < draft.txt
  ai-polish notes.md -i
  ai-polish --tone concise < draft.txt
  ai-polish -x "use British spelling" < draft.txt
  ai-polish --server fram --model 35b < draft.txt

Server selection and model aliases match ai-commit (blood/llama_router.py):
--server m5 | fram | auto, LLAMA_URL, else localhost, then maca, then fram.
Environment: LLAMA_URL, AI_POLISH_SERVER, AI_POLISH_MODEL.
"""

import argparse
import os
import re
import sys
import tempfile
import urllib.error

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import llama_router  # noqa: E402

PROG = "ai-polish"

SYSTEM = (
    "You are a careful copy editor. Rewrite the user's text to fix grammar, "
    "spelling, punctuation and clarity, and to improve flow, while preserving "
    "its meaning, facts, tone and structure. Do not add, remove or invent "
    "content. Keep the original language unless the instruction says otherwise. "
    "Reply with only the revised text: no preamble, no explanation, no quotes, "
    "no code fences, no commentary."
)


def build_system(args):
    parts = [SYSTEM]
    if args.language:
        parts.append("Write the result in %s." % args.language.strip())
    if args.tone:
        parts.append("Target tone: %s." % args.tone.strip())
    if args.instruction:
        parts.append(args.instruction.strip())
    return "\n".join(parts)


def clean_text(text):
    text = text.strip()
    if text.startswith("```"):
        lines = text.splitlines()
        if len(lines) >= 2 and lines[-1].strip() == "```":
            text = "\n".join(lines[1:-1]).strip()
    return re.sub(r"\n{3,}", "\n\n", text).strip()


def read_input(path):
    if path and path != "-":
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    return sys.stdin.read()


def write_in_place(path, text):
    directory = os.path.dirname(os.path.abspath(path))
    mode = os.stat(path).st_mode & 0o7777
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".ai-polish.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def main():
    ap = argparse.ArgumentParser(
        description="Polish text with a local llama server."
    )
    ap.add_argument("file", nargs="?", help="input file (default or '-': stdin)")
    ap.add_argument("-i", "--in-place", action="store_true",
                    help="rewrite FILE in place")
    ap.add_argument("--tone", help="target tone, e.g. concise or professional")
    ap.add_argument("-x", "--instruction", help="extra editing instruction")
    ap.add_argument("--language", help="output language (default: keep input)")
    ap.add_argument("--server", default=os.environ.get("AI_POLISH_SERVER", "auto"),
                    help="m5, fram, or auto (default)")
    ap.add_argument("--model", default=os.environ.get("AI_POLISH_MODEL"),
                    help="alias for the chosen server, or a raw model id")
    ap.add_argument("--url", help="override the server base URL")
    ap.add_argument("--max-chars", type=int, default=16000,
                    help="refuse input longer than this (default 16000)")
    ap.add_argument("--truncate", action="store_true",
                    help="send only the first --max-chars characters instead of refusing")
    ap.add_argument("--max-tokens", type=int, default=0,
                    help="reply token cap (default: derived from input length)")
    ap.add_argument("--timeout", type=float, default=300.0)
    args = ap.parse_args()

    if args.in_place and (not args.file or args.file == "-"):
        sys.stderr.write("%s: --in-place needs a FILE\n" % PROG)
        return 1

    try:
        text = read_input(args.file)
    except OSError as exc:
        sys.stderr.write("%s: cannot read input: %s\n" % (PROG, exc))
        return 1

    if not text.strip():
        sys.stderr.write("%s: no input text (pipe text on stdin or pass a FILE)\n" % PROG)
        return 1

    if len(text) > args.max_chars:
        if not args.truncate:
            sys.stderr.write(
                "%s: input is %d chars, above --max-chars %d "
                "(raise --max-chars or pass --truncate)\n"
                % (PROG, len(text), args.max_chars)
            )
            return 1
        text = text[: args.max_chars]

    label, base_url = llama_router.pick_server(
        PROG, args.server, os.environ.get("LLAMA_URL"))
    if args.url:
        label, base_url = "custom", args.url
    model_id = llama_router.resolve_model(label, base_url, args.model)
    if not model_id:
        sys.stderr.write("%s: could not resolve a model id for %s\n" % (PROG, label))
        return 1

    max_tokens = args.max_tokens or min(8192, max(512, len(text) // 3 + 256))
    try:
        reply, timings, wall = llama_router.ask(
            base_url, model_id, build_system(args), text,
            max_tokens, args.timeout)
    except (urllib.error.URLError, OSError, TimeoutError, ValueError) as exc:
        sys.stderr.write("%s: cannot reach %s: %s\n" % (PROG, base_url, exc))
        return 1

    polished = clean_text(reply)
    if not polished:
        sys.stderr.write("%s: model returned empty text\n" % PROG)
        return 1

    sys.stderr.write(llama_router.timing_line(
        PROG, label, model_id, timings, wall))

    ending = "\n" if text.endswith("\n") else ""
    if args.in_place:
        try:
            write_in_place(args.file, polished + ending)
        except OSError as exc:
            sys.stderr.write("%s: cannot write %s: %s\n" % (PROG, args.file, exc))
            return 1
        return 0

    sys.stdout.write(polished + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
