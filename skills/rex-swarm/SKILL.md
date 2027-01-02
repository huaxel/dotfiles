---
name: rex-swarm
description: Dispatch parallelizable subtasks to multiple pi-coding-agent workers in isolated Rex tabs (one window per worker) in one task-named Rex session, using the blended provider and one git worktree per writing worker. Use when a task splits into 2+ independent units (parallel refactors, multi-module implementation, concurrent audits, test writing). Not for sequential tasks or trivial one-file edits.
---

# rex-swarm

You are the **orchestrator**. You decompose, dispatch, then **review, integrate, verify, and clean up**; workers only implement, commit on their own branch, and report (never push, merge, clean up, or delegate).

Follow the `rex` skill (`rex skill show run`, `blocks`) for command syntax and the `worktrees` skill for checkout layout. Rules specific to this skill:

- **Session:** named after the repo and task (e.g. `swarm-auth-tests`), never a fixed generic label; reuse or rename (`rex session rename`) an existing session when the work moved on.
- **Workers:** `pi --provider blended --model deepseek-v4.1-flash --no-session -p "$(cat "$PROMPT_FILE")"` (`--provider` requires `--model`). Print mode cannot be steered; on failure re-dispatch a corrected prompt, never drop it.
- **Rex delta:** pass `-s "$SESSION"` to every `rex wait`/`rex capture` (blocks resolve in the current session; otherwise `not found`, exit 3), and track tabs by `$BLOCK_ID` from `rex run --json`, not label.

## Plan

Skip for sequential work or single-file edits. List each worker's slug, owned files (no overlaps), and whether it needs a worktree (yes: edits tracked files, shared-state builds/tests, or possible conflicts; no: read-only or one new file). The base must be clean (`git status --porcelain` empty) — uncommitted changes don't follow a worktree.

## Prepare & dispatch

```bash
REPO_ROOT="$(git rev-parse --show-toplevel)"
BASE_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD)"
SWARM_ID="$(date +%Y%m%d-%H%M%S)"
SESSION="swarm-<task-slug>"

rex ls --json | jq -e --arg s "$SESSION" '.sessions[] | select(.label == $s)' >/dev/null \
  || rex new "$SESSION" >/dev/null

# per worktree worker (read-only workers use WORKDIR="$REPO_ROOT" and no branch)
BRANCH="swarm/${SWARM_ID}/${SLUG}"
WORKDIR="$(dirname "$REPO_ROOT")/.worktrees/$(basename "$REPO_ROOT")/${SWARM_ID}/${SLUG}"
mkdir -p "$(dirname "$WORKDIR")"
git -C "$REPO_ROOT" worktree add -b "$BRANCH" "$WORKDIR" "$BASE_SHA"
```

Prompt file in `mktemp -d -t rex-swarm.XXXXXX` must state: objective + acceptance criteria, workdir and branch, file boundaries, verification command, commit on own branch, final summary with SHA and verification output.

```bash
J="$(rex run -s "$SESSION" --keep-open --focus=false --json \
  --label "swarm:${SLUG}" -c "$WORKDIR" -- \
  sh -c "pi --provider blended --model deepseek-v4.1-flash --no-session -p \"\$(cat '$PROMPT_FILE')\"")"
BLOCK_ID="$(printf '%s' "$J" | jq -er '.block_ids[0]')"
```

Record `SLUG, BLOCK_ID, WORKDIR, BRANCH, BASE_SHA, PROMPT_FILE` in `$PROMPT_DIR/manifest.tsv`.

## Collect

```bash
rex wait --for 45m -s "$SESSION" "$BLOCK_ID"; echo "exit=$?"
rex capture -s "$SESSION" -b "$BLOCK_ID" --trim | tail -n 150
```

On failure (non-zero, or 3 = not found/wrong session), read the scrollback and re-dispatch a corrected worker or fix it yourself.

## Review & clean up (orchestrator)

1. Inspect each branch: `git -C "$WORKDIR" status --short`, `git -C "$WORKDIR" log --oneline "$BASE_SHA"..HEAD`, `git -C "$REPO_ROOT" diff "$BASE_SHA"...$BRANCH`.
2. Merge or cherry-pick reviewed work, resolve conflicts, and run the project gate (`nix develop .#ci -c just ci` here).
3. Remove worktrees/branches only when merged and clean (`git worktree remove "$WORKDIR"`, `branch -d`; after cherry-pick use `-D` only once commits are in HEAD). Leave dirty, unmerged, or unreviewed checkouts and report them — never force.
4. Close the tabs this swarm created and remove `$PROMPT_DIR` (see `rex` skill for close/kill). Kill the session only if it is swarm-only and the user agrees.

Report a table: slug, exit status, branch/worktree disposition, files changed, verification result.
