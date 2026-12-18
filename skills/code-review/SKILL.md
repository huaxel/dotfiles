---
name: code-review
description: Review a change, branch, pull request, or repository and report what is actually wrong. Use for "review this", "sanity check", "look over this diff", a verdict before merging, a hostile or adversarial PR review, "what could this break" / blast radius, or "simplify this diff". Read-only unless asked to apply fixes or simplifications.
license: MIT
---

# Code Review

Find what will break, not what could be nicer. Read the actual diff and surrounding code, plus the project's instructions and gate; a rule a check enforces outranks a preference. In a shared worktree, unexpected changes are context, not yours to revert. For a repository-wide review, say what you sampled and what you skipped.

## Evidence grades

Label each finding by the evidence obtained, and never promote a hunch or demote a defect because the fix is awkward:

- **Confirmed defect:** a reproduction, a failing test, or a trace through existing code that must fail.
- **Likely defect:** strong static reasoning with a stated, unexercised assumption.
- **Risk:** a real hazard whose trigger is unknown or out of scope.
- **Nit:** readability or convention only; keep it secondary.

Nothing observed at runtime means runtime behavior stays unverified. A search with no matches narrows uncertainty; it does not prove absence.

## Modes

Pick what the request asks for; combine when useful.

- **Normal review:** track the invariants correctness depends on (ownership, ordering, idempotency, partial failure, contracts, persistence, trust boundaries, pinned dependency behavior) and follow the change past its diff.
- **Adversarial:** assume the author is optimistic. List the PR's claims and test each; reproduce a plausible defect in a focused probe rather than asserting it from the diff's shape. For performance claims, ask what was measured, against what baseline, with which work and errors counted; unreproducible numbers are unverified. Name materially missing work (regression coverage, migration notes, unsafe defaults), not a wishlist.
- **Blast radius:** state the facts the change's safety depends on as falsifiable claims, then trace what grep misses: serialized fields, schemas, wire formats, generated code, config, dynamic registration, flags, caches, other-language consumers, timing. Test the critical facts with the smallest probe that would fail if they were wrong.
- **Simplify:** look for net reductions with unchanged behavior: validation already guaranteed upstream, abstractions with one caller, one-use wrappers, tests that restate implementation, dead code (search config, generated code, and docs before removing a public surface). Keep guards at trust boundaries. If nothing qualifies, say so. When asked to apply, make the clear reductions, run focused checks, and leave ambiguous ones as proposals.

## Report

Lead with the verdict: mergeable, mergeable with fixes, or blocked. Then findings ordered by consequence, each with file, line, failure mode, and the smallest fix or check that would settle it. Also record concerns checked and cleared, checks actually run, and gaps you could not cover.

Do not edit, commit, push, or post unless asked. For merging, branch cleanup, or a release, hand off to `branch-and-release`.
