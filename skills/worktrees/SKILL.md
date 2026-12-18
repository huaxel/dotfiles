---
name: worktrees
description: Use Worktrunk (wt) to create and manage isolated Git checkouts for parallel tasks, and optionally launch a program or agent in a Rex tab or pane there. Use when asked to keep a fix separate from current changes, give an agent its own checkout, or inspect or clean up a task worktree. For opening a tab or pane without checkout isolation, use the rex skill.
---

# Worktrees and Rex

**Worktrunk owns the checkout; Rex owns the process.** A worktree is not a security sandbox, and opening a terminal is not authorization to delegate, publish, or delete work.

## Create or reuse a checkout

- Inspect `git worktree list` and the working tree first. Choose a task-specific branch and an agreed base; uncommitted changes do not follow the new checkout, so say so if the task depends on them. Don't take over an existing checkout just because its name matches.
- Create with `wt -C "$repo" switch --create "$branch" --base "$base" --no-hooks --no-cd --format=json` and take the path from the JSON output. Checkouts live under `~/worktrees/<repo>/` (Worktrunk config); never derive a path by suffixing the repo path.
- Verify the checkout's branch and `HEAD` match what you asked for before working in it, and use that absolute path as the working directory for later calls.
- Use `--no-hooks` unattended and run reviewed setup explicitly; never `--yes` past unknown hook prompts. If creation fails or times out, inspect `git worktree list --porcelain` before retrying: it may already exist.
- Without `wt`, `git worktree add -b` works in a trusted repo (it may run `post-checkout`).

Moving a checkout breaks absolute paths in virtualenvs and similar; see [relocating checkouts](references/relocation.md).

Rift snapshot workspaces are an experimental, opt-in alternative for a Rift-initialized repo; they are not Git worktrees and have no shared refs or branch protection. Use them only when the user asks or the repo is already using Rift, follow [Rift snapshot workspaces](references/rift.md) for safety checks, and keep `wt` as the default. Never mix Rift and `wt` checkouts in one repo without the user's decision.

## Launch or hand off in Rex

Use the `rex` skill. Both CLIs must act on the same host's filesystem. Launch with the argument vector after `--` (`rex window new … -c "$checkout" -- PROGRAM ARG` or `rex split …`) instead of typing into a shell, record the returned block ID, and confirm startup with `rex capture`. If Rex is unavailable, report the checkout path.

- **Agent for the user:** start the requested CLI interactively and hand it over; don't send a task unless asked.
- **Delegated task:** only when the harness permits. Give a bounded brief (directory, files, checks, handoff), forbid further delegation, and end with a finish contract: the worker may commit and push its own branch only, and stops in exactly one state on its last line: `ready` (committed, pushed, gate green), `blocked: <question>` (work so far pushed), or `abandoned`. Verify its result and Git status yourself.

## Preserve work and clean up

After landing on the default branch, run `git-sweep -C "$repo"` (dry run) and report its `retire` rows; `--apply` only when branch deletion is authorized. Leave dirty or unreviewed checkouts alone, and don't close an agent with work or a question pending. Closing a pane does not remove a worktree, and vice versa.

Remove a checkout only after the user authorizes it and you have rechecked its path, branch, and `HEAD` and confirmed no process needs it: `wt -C "$repo" remove --no-hooks --no-delete-branch --foreground --format=json -- "$checkout"`, then confirm it is gone. Never force removal or use broad pruning; report a refusal instead.

Report the branch, checkout path, pane ID if any, and remaining work.
