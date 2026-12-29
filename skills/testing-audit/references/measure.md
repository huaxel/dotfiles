# Measuring and interpreting a test suite

Use the repository's own tooling first. Record commands, tool versions, environment, and source identity so any measurement can be repeated. Separate observed results from estimates.

## Baseline snapshot

- Record the commit plus dirty-state summary. If the baseline is dirty, say which paths differ.
- Capture total wall time and CPU time, the count of tests by level, and the slowest tests by wall and CPU time. Compilation or server startup belongs in a separate bucket from test execution so a rewrite cannot hide cost by moving it.
- Note parallelism and shard settings. A runtime comparison across different concurrency is not a like-for-like comparison.
- Keep existing flake counts and CI retry settings. Retries can make a flaky test look green.
- Preserve a copy of the pre-change result before deleting tests. Behavior lists and mutation results are needed to judge whether the replacement is equivalent.

## Behavioral evidence

- Coverage shows what executed, not what was asserted. Use it to find untested paths, not as a quality score.
- Prefer an existing mutation report. Without one, propose a bounded pilot on one high-value module and wait for explicit authorization before running it. Follow the `mutation` mode (`references/mutation.md` and `references/mutation-results.md`) for isolation, baseline, budget, and classification.
- Spot-check suspicious tests: would the test fail if the assertion were removed, or if the subject returned a constant? Does the test mock the very logic it claims to test? Does it assert an implementation detail while missing the public outcome?
- For property tests, check the law is grounded in the documented contract and that generators reach meaningful boundaries. Read the `property` mode (`references/property.md` and `references/property-practice.md`). Passing sampled cases is evidence over that domain, not a proof. Keep minimized counterexamples as regression cases.

## Isolation evidence

- Run tests individually, shuffled, and under parallel workers (where supported) and compare outcomes.
- Look for shared fixtures, module-global caches, singletons, environment mutations, database rows, ports, temp paths, and clock state. Parallel failures that disappear with `--runInBand` expose isolation problems.
- Check for leaked resources after each test: listeners, timers, open handles, child processes, sockets. Many runners can dump open handles; an in-process diagnostic runner can report deltas directly.
- Distinguish real external dependencies from fakes. A component test needing no network, or a unit test needing no DOM, should not receive them.

## Determinism evidence

- Grep as a lead generator, not a verdict: sleeps and timers, `Date.now`, `new Date`, `Math.random`, locale/timezone APIs, `waitFor`/`waitForTimeout`, and hard-coded custom timeouts.
- Rerun suspicious tests with another timezone (`TZ` where the platform honors it), at year-end, on a leap day, and across a DST transition. Prefer the runner's or a test clock's date controls over changing the machine clock. A single passing run today does not test those boundaries.
- Check dependence on filesystem ordering, unordered map/set iteration, port allocation, shared temp directories, or ambient environment variables.
- Separate a flaky implementation from a flaky test. Reproduce with logs or a deterministic failing seed before judging.

## Cost evidence

- Measure per-test wall and CPU time rather than only suite total; one slow test or setup hook can dominate while most tests are cheap.
- Look for repeated expensive setup (browser launch, database migration, dependency installation), tests above their needed level, redundant compilations, and unnecessary waits.
- Label benchmark-shaped claims as measured or estimated. For a proposed change, give the baseline command and the assumption behind the estimate.
- Cost is only half the ledger: a fast test that cannot fail is cheap but protects nothing. Do not delete a meaningful slow test without either replacing its coverage or recording the removed protection.

## Changes to the measurement

When a rewrite or harness change reveals that the measurement itself was misleading — date-dependent tests, missing diagnostics, timeouts masking slow code — fix the harness or the procedure and rerun the comparison. Do not adjust the metric to make the result look favorable.
