---
name: branch-and-release
description: Use explicitly to review and merge open branches, clean up worktrees, leave only main/master, or prepare a release. Verify changes against the actual target and never rewrite shared history.
license: MIT
disable-model-invocation: true
---

# Branch and Release

## Branch triage

1. **Inventory.** Confirm the repo, default branch and in-scope remotes. List local heads and live remote heads (`git ls-remote --heads <remote>`); fetch to inspect their commits. Record full tip SHAs, worktree status (including untracked files), open PRs and protections. Treat divergent local and remote copies separately. If a tip or remote cannot be verified, mark it blocked.
2. **Decide.** Give each tip a verdict and evidence: **merge** (wanted and ready), **fix-and-merge** (wanted, bounded fix), **delete** (redundant or explicitly approved to abandon), or **keep** (state why). Compare code and intent, not titles or age. Check `eventlog` if ownership or a handoff is unclear. Batch any missing approvals for commits, landing/pushing, local and remote deletions, or worktree removal; keep reviewing while waiting.
3. **Land first.** Integrate dependencies first in clean, isolated checkouts via the repo’s normal path. Fix only what is needed to land; stop on incompatible intent or redesign. Don’t rewrite source branches, stage unrelated files, or bypass protection. Run the project gate on the candidate integration, verify the landed result on the actual target, then reclassify against the new base. For squash/rebase, verify the landed changes, not original-tip ancestry.
4. **Delete last.** Prove redundancy against the landed base: the tip is an ancestor, or a conflict-free `git merge-tree --write-tree <base> <tip>` produces the base tree. `git cherry` and `git branch -d` are not proof; patches can be reverted and `-d` can check the upstream. Before deleting a non-ancestor tip, preserve it with an approved recovery ref or verified backup. Recheck approved tips, PRs and worktrees. Leave moved, protected, active or checked-out refs alone; coordinate with local writers and lease each remote delete against its approved SHA. Use `git-sweep` to preview; use `--apply` only if its entire rescanned deletion set is in scope, approved and protected by the same checks.
5. **Verify and report.** Re-list local and live remote heads. Report ref, verdict, evidence, result and blockers; include landed SHAs, checks and recovery refs. Claim “only the default branch remains” only where verified. Don’t remove worktrees, drop stashes or release anything as a side effect.

## Release (only when requested)

Confirm the artifact, included files and unused version. Follow the repo’s release workflow: update version and notes, tag the exact build commit, and obtain explicit authorization before committing, pushing, tagging or publishing. Verify pushed SHAs with `git ls-remote` and verify that the registry, tag and release notes agree. Exit codes alone are not proof.
