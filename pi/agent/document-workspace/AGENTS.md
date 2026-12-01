# Document Workspace Instructions

This directory is the design and development workspace for the Pi document-first collaboration effort.

## Before acting

1. Read `README.md`, `DESIGN.md`, and `ROADMAP.md`.
2. If the task has an active worksheet, read it under the project `.worksheets/` directory.
3. Inspect `pi/agent/extensions/worksheet-loop.ts.disabled` and `pi/agent/skills/worksheet-loop/SKILL.md` before changing behavior. The `.disabled` suffix keeps the prototype out of Pi discovery; do not enable or deploy it during verification.
4. Check `git status` and preserve unrelated local changes.

## Working rules

- Keep the workflow Markdown-first and editor-agnostic.
- Treat saved revisions as events; do not design around per-keystroke streaming.
- Keep one canonical home for substantive work. Do not duplicate full agent answers in both the TUI and the worksheet without a deliberate document-first mode.
- Preserve human-owned worksheet notes. Append durable agent state rather than rewriting history.
- Record important design decisions in `DECISIONS.md` and update `ROADMAP.md` after milestones.
- Keep `.worksheets/*.md` as runtime project documents; this directory contains design and implementation notes, not the active task documents.

## Verification

Run:

```bash
node pi/agent/extensions/worksheet-loop.test.mjs
node pi/agent/extensions/worksheet-mode.test.mjs
nix develop .#ci -c just ci
```

Use a temporary smoke test for watcher behavior when changing event routing, attachment, debouncing, or loop prevention. Run these checks from the repository root.
