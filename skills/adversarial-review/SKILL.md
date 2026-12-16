---
name: adversarial-review
description: Adversarially review a pull request for correctness, unsupported performance claims, and materially missing improvements, then produce a report. Use when asked for a hostile or adversarial PR review; use code-review for an ordinary diff review.
license: MIT
---

# Adversarial Review

Try to break the change. Assume the author is optimistic, test the claims, and report only findings you can support.

## Pin the change and its claims

Identify the base and head (or working diff). Read the PR description and linked issues, then list the claims: behavior, performance, compatibility, security, and scope. Read repository instructions, gates, and conventions. Inspect the actual diff and surrounding code; never review the description alone.

## Attack correctness

Trace the changed invariants end to end: inputs and validation, ownership and lifetime, ordering and idempotency, error and partial-failure paths, concurrency, serialized contracts, migrations, configuration, callers, and version-pinned behavior. Look for untested branches, swallowed failures, leaks, and mismatches between comments, docs, and code. Run the relevant tests and build checks when allowed. Reproduce a plausible defect in a focused test or isolated probe rather than asserting it from the shape of the diff.

## Interrogate performance claims

For every speed, memory, or throughput claim, identify what was measured, at what scale, against what baseline, with which work completed and errors counted. Suspect benchmarks that hide work, compare different conditions, or omit failed requests. If the numbers are missing or unreproducible, label the claim unverified. Run a focused measurement only when it is safe and in scope, and report noise and limits.

## Check for missing improvements

List material improvements the PR should have included: a simpler approach with the same behavior, missing regression coverage, absent docs or migration notes, needless generalization, unsafe defaults, or follow-up work it creates. Ground each in impact on correctness, maintenance, or cost; skip open-ended wishlists and style nits.

## Report

Lead with a verdict: mergeable, mergeable with fixes, or blocked. Then give:

- Confirmed findings with file and line, failure mode, reproduction or trace, and smallest fix.
- Likely risks and unverified claims, clearly labeled.
- Performance claims with their evidence status.
- Concerns checked and cleared, checks actually run, and remaining gaps.

Do not edit code, commit, or post the review unless asked. Keep nits separate and secondary. Never present a speculation as a confirmed defect.
