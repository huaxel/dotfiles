---
name: worktrees
description: Use Worktrunk (wt) to create and manage isolated Git checkouts for parallel tasks, and optionally launch a program or agent in a Rex tab or pane there. Use when asked to keep a fix separate from current changes, give an agent its own checkout, or inspect or clean up a task worktree. For opening a tab or pane without checkout isolation, use the rex skill.
---

# Worktrees and Rex

**Worktrunk owns the checkout; Rex owns the process.** Use either alone when possible. A worktree is not a security sandbox, and opening a terminal is not authorization to delegate, publish, or delete work.

## Create or reuse a checkout

Identify the repository and host, inspect `git worktree list` and the working tree, and choose a task-specific branch and an agreed base. Use the current `HEAD` only when that is the intended base. Uncommitted changes do not follow the new checkout; make that explicit if the task depends on them. Don't take over an existing checkout or branch just because its name matches.

With `$repo` the absolute repository path, `$branch` a new branch name, and `$base_ref` the chosen ref:

```sh
base=$(git -C "$repo" rev-parse --verify --end-of-options "$base_ref^{commit}") || exit 1
if ! result=$(wt -C "$repo" switch --create "$branch" --base "$base" \
  --no-hooks --no-cd --format=json); then
  printf '%s\n' "$result"  # May describe a checkout created before the failure.
  exit 1
fi
checkout=$(printf '%s\n' "$result" | jq -er '.path | select(type == "string" and startswith("/"))') || exit 1
test "$(git -C "$checkout" branch --show-current)" = "$branch" || exit 1
test "$(git -C "$checkout" rev-parse HEAD)" = "$base" || exit 1
```

Use the returned path as the working directory for each subsequent tool call. Use `--no-hooks` for unattended setup; run any required, reviewed setup explicitly. Never use `--yes` to silence unknown hook prompts. If creation errors or times out, inspect any JSON and `git worktree list --porcelain` before retrying; the checkout may already exist. For an intended existing worktree, verify its path and branch rather than using `--create` again. If `wt` is missing, choose an unused absolute path and use `git -C "$repo" worktree add -b "$branch" "$checkout" "$base"` in a trusted repo; Git may run `post-checkout`, so check hook policy first.

### Checkout locations on this machine

`~/.config/worktrunk/config.toml` sets
`worktree-path = "~/worktrees/{{ repo }}/{{ branch | sanitize }}"`. `wt` therefore
creates checkouts under `~/worktrees/<repo>/`, and `~/projects` stays a listing of
repositories only. Do not create sibling `~/projects/<repo>.<branch>` checkouts,
and do not assume a checkout sits next to its repository: derive paths from `wt`
output or `git worktree list`, never by appending a suffix to the repo path.
`wt step relocate` moves existing mismatched checkouts to the template path, but
it does not create the parent directory first.

Moving a checkout is a rename, yet it invalidates every absolute path inside it.
Python virtualenvs are the usual casualty: the editable-install finder,
console-script shebangs, and `bin/activate*` embed the old path, so imports fail
and `source .venv/bin/activate` selects the wrong interpreter. Repair with
`uv sync --reinstall` (or the project's own install recipe), then replace the old
path in the `bin/activate*` files, which `uv sync` does not rewrite, and delete
stale `.pyc` caches. Node `node_modules` and pnpm stores survive the move because
their links are relative. Verify with an import, a console script, the activated
interpreter path, and a test run, not by inspecting alone.

## Launch or hand off in Rex

Consult the `rex` skill or the installed `rex skill show` guide. Use `rex whoami --json` and `rex ls --json` if the intended session isn't known. Both CLIs must act on the same host's filesystem; for a remote Rex session, create or locate the checkout on that host. Never pass a local path to a remote server assuming it exists there.

In these examples, `PROGRAM` and `ARG` stand for the requested executable and its arguments. Choose one command; pass the actual argument vector after `--` instead of typing into an existing shell:

```sh
# New tab in a known session:
created=$(rex window new -s "$session" Task -c "$checkout" --focus=false --json -- PROGRAM ARG)
# Or a pane next to a known block:
created=$(rex split -b "$anchor" --split=right -c "$checkout" --focus=false --json -- PROGRAM ARG)
```

Record `.block_ids[0]` and, for a new tab, `.window_id`. Check `rex block call -b "$block" process` and `rex capture -b "$block" --trim` to confirm startup. Keep interactive agents and servers asynchronous; for a finite command whose result you need, use `rex run --wait --keep-open` (tab) or `rex split --wait --keep-open` (pane), with the same target and working directory. On timeout, inspect the target session before retrying so you don't launch twice. If Rex is unavailable, report the checkout path; the Git work does not depend on the picker or the Rex app.

- **Agent for the user:** launch the requested CLI in its normal interactive mode, focus it if requested, and hand over the tab or pane. Don't send a task unless asked.
- **Delegated task:** only when permitted by the active harness. Give the worker a bounded brief with its working directory, allowed files, checks, and handoff. Give writing workers separate worktrees, prohibit further delegation, and verify their result and Git status before considering the task done. End the brief with a finish contract so no work is left parked: the worker may commit to and push its own branch only (not the default branch, tags, or releases), and must stop in exactly one state, stated in its last line: `ready` (committed, pushed, gate green), `blocked: <question>` (work so far committed and pushed), or `abandoned` (nothing worth keeping). Don't use Rex to bypass delegation or approval policies, or paste secrets into a terminal.

## Preserve work and clean up

After landing anything on the default branch, run `git-sweep -C "$repo"` (dry run) and report its `retire` rows; it lists branches whose tip is already on the base or whose merge would not change it, and skips branches checked out in a worktree. Delete with `git-sweep --apply` only when branch deletion is authorized. Rows it keeps need judgment, not deletion.

Report the branch, checkout path, pane ID if applicable, and remaining work. Leave dirty or unreviewed checkouts alone, including any ignored files worth preserving. Don't close an agent with work or a question pending. Closing a Rex pane does not remove a worktree, and direct `wt remove` is not a request to close a Rex session.

Only after the user authorizes removal, confirm no active process needs the checkout and recheck the selected non-main path, branch, and `HEAD` against the approved target. Remove by absolute path from a surviving checkout; retain the branch unless its deletion was separately authorized:

```sh
wt -C "$repo" remove --no-hooks --no-delete-branch --foreground --format=json -- "$checkout"
```

Verify the returned `kind` and `path` and confirm the checkout is gone. With Git alone, use `git -C "$repo" worktree remove -- "$checkout"` after the same checks. If removal is refused, report why; never force it or use broad pruning as a substitute. Close only the authorized task-owned Rex resource by its recorded ID.
