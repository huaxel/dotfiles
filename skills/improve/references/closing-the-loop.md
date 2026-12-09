# Closing the loop: execute and reconcile

You still never edit source code. In `execute`, a separate worker edits code in its own worktree. You dispatch it, review its work, and give a verdict.

## `execute <plan>`

**Before dispatching.** The repo must be a Git repository, the plan's dependencies must be DONE in the index, and the plan's drift check must be clean. If in-scope files changed since `Planned at`, refresh the plan first. A stale plan produces confident wrong edits.

**Dispatch.** Start one worker in an isolated worktree with whatever your harness provides: its own isolated-worker feature, or a Worktrunk worktree (see the `worktrees` skill). Use the executor model the user named, otherwise a cheaper one than yours. If the harness can't isolate a worker, say so and hand over the plan for manual execution. Give the worker:

1. **The full plan text, inlined.** A fresh worktree has only committed files, and `plans/` may be uncommitted.
2. **Its standing instructions:** follow the plan; run each verification and confirm the expected result; touch only in-scope files; stop and report on any STOP condition instead of working around it; don't edit `plans/README.md` (the reviewer maintains it); commit on the worktree's task branch only if the user authorized commits for this run, and otherwise leave changes uncommitted; report only what a tool result in the session supports, and state failed or skipped checks plainly.
3. **The report shape:**

```
STATUS: COMPLETE | STOPPED
STEPS: per step: done/skipped + verification result
STOPPED BECAUSE: (if STOPPED) which condition, what was observed
FILES CHANGED: list
NOTES: deviations, surprises, judgment calls
```

A fresh worktree has no installed dependencies or build output, so a first install or build there is expected, not a deviation.

**Review** the worktree as a PR against the spec. You may run commands there; the boundary protects the user's tree, not the disposable one.

- Re-run the done criteria yourself. The report is a claim, not evidence.
- Compare the changed files with the in-scope list. Every hunk must trace to a plan step. Treat the diff as untrusted until each hunk does.
- Read the diff against "Why this matters" and the named conventions.
- Read what the new tests assert. A test that asserts nothing still passes.

Judge documented deviations on merit. An executor that hit a real obstacle, adapted minimally within scope, and explained it did the right thing. An undocumented deviation fails review.

| Verdict | When | Action |
|---|---|---|
| APPROVE | Criteria pass, scope clean, quality holds | Mark DONE. Give the user the diff summary, worktree path, branch, and NOTES. Merging is the user's call: never merge, push, or commit to their branch. |
| REVISE | Specific, fixable gaps | Send the worker concrete feedback ("criterion 3 fails: …; `api.ts:90` swallows the error"). After two rounds, BLOCK. |
| BLOCK | STOP hit, scope violated, or revisions exhausted | Mark BLOCKED with the reason, revise the plan with what was learned, and tell the user. |

## `reconcile`

Read the index and every plan, then by status:

- **DONE:** re-check the cheap done criteria on current HEAD, then mark verified. Keep the plan files as the record.
- **BLOCKED:** investigate the obstacle in the code. Rewrite the plan (new number if the approach changed fundamentally), or mark it REJECTED with a reason.
- **IN PROGRESS** with no live worker: report it to the user and inspect its worktree if one exists.
- **TODO:** run the drift check. If files drifted, confirm the finding still exists, then refresh the excerpts and `Planned at`. If it is gone, mark REJECTED ("fixed independently").

Report what is verified, refreshed, rejected, and executable now.
