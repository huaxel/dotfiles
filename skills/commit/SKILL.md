---
name: commit
description: "Split changes into a small stack of coherent, reviewable commits and write plain-language Mitchell-style commit messages. Invoke explicitly for incremental commits or commit messages; only create commits with the user's authorization and never push."
license: MIT
disable-model-invocation: true
---

# Commit

Build a sequence a reviewer can read from first commit to last. Each commit should carry one reviewable idea and leave the tree in a state you would defend.

## Inspect before splitting

Read `git status`, the diff against the intended base, and untracked files. Separate the task's changes from concurrent edits; do not stage or revert work you cannot attribute. Confirm the base and whether history is shared. If committing was not authorized, propose the split first.

## Choose the boundaries

Group by one coherent change, with its test or doc update in the same commit where it belongs. Avoid:

- one grab-bag commit that mixes refactor, behavior change, and cleanup
- micro-commits that are only noise (`rename`, `typo`, `wip`)
- one mega-commit that hides independent decisions
- an intermediate state that fails the focused checks when a different order would work

Order dependencies first: pure refactor or rename, then behavior and its tests, then callers and cleanup. If a slice cannot stand alone without breaking the build, say why and keep it with the change it depends on. Keep generated files and lockfiles with the change that requires them.

## Build the stack

Stage explicit paths for each commit; do not use `git add -A` in a shared worktree. Read `git diff --cached` before every commit and run the focused tests or build for that slice.

Do not amend, rebase, or rewrite existing commits unless asked. If a slice fails because of the commit you are building, fix or regroup it rather than committing broken work. Leave unrelated or unresolved changes unstaged and state what remains. Do not push.

## Write the message

Write for a person reading `git log` months later. Follow an explicit format from the user when given; otherwise apply these rules.

- No jargon, semicolons, or em dashes. Use short direct sentences and ordinary punctuation.
- Explain what was done and why. Lead with the change a reader would recognize. Keep ticket or PR labels only when they help find context.
- Include benchmark numbers only when relevant and already measured, for example from the handoff being committed. Do not run a benchmark just to fill a message. Say what was measured and the result.
- Include references only when necessary, such as a source revision, issue, incident, or specification.
- Keep the message easy to understand and human friendly. Match the subject/body convention in recent commits and project guidance.
- No co-author trailer or generated-by attribution unless the user asks for it.

## Report

List each commit hash and subject, what it contains, and the checks run on it. Report anything left uncommitted and any change you could not split cleanly.
