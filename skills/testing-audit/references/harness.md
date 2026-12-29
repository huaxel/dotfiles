# Testing harness patterns

A testing harness constrains what a test may do so slow or flaky tests are rejected at the earliest point: the lint rule, the test-level boundary, the runner diagnostic, and finally the review. Guidance can be forgotten in a long session; a rule that names its replacement gets fixed immediately.

## Lint rules with actionable replacements

Derive rules from failures observed in this repository. Each error must identify the forbidden pattern and the preferred replacement; add a fixture test that fails on the bad pattern and passes on the replacement so the rule is known to work.

| Ban | Why | Replacement |
|---|---|---|
| Real timers, sleeps, and delayed work | Burns real time and turns scheduling into a race | Inject a clock fixture that fakes timers and advances time only when the test says so |
| Reading the wall clock (`Date.now`, `new Date` without arguments) | Passes today, fails at year-end or in another machine state | Fixed start instant per test through the clock fixture |
| Polling waits (`waitFor`, `waitForTimeout`) | Hides what is being awaited and adds delay | Await the user-visible condition directly, e.g. a `findBy*` query for role, label, or text |
| Test IDs and internal selectors | Binds tests to implementation rather than behavior | Query by accessible role, label, or visible text; fix missing accessible names in the app when a control has none |
| Custom per-test timeouts | Hides a slow or hanging cause | Fix the cause; keep one runner default |

Not every repository needs every rule. Start with the pattern actually causing cost or flakes, and leave an explicit, narrow escape hatch only for a test with a documented reason. Do not silently bypass rules across a whole directory.

## Test levels as capability boundaries

Declare the level in the file name or metadata, for example `plan.unit.test.ts`, and let the harness enforce what each level can access:

| Level | DOM | Network | Typical scope |
|---|---|---|---|
| Unit | No | No | Pure logic, parsing, validators, small state transitions |
| Component | Yes | No | One component with rendered behavior |
| Feature | Yes | Mocked server | A user flow across components and routing |

This prevents a unit test from quietly pulling in a DOM or a component test from hitting the network, and makes the suite shape visible. New tests should use the cheapest level that still exercises the behavior in question. When a feature test covers logic that belongs lower, split out the unit or property test and keep only the integration risk at the top.

## Diagnostic runner

Pass/fail is a single bit. When the runner reports per-test cost and leaked state, an agent sees the problem at the moment it writes the test and can fix it immediately:

- wall and CPU time per test, with a configurable warning threshold;
- leaked listeners, timers, open handles, and child processes per test;
- optional reruns under boundary dates (year-end, leap day, DST change) and another timezone for date-sensitive suites;
- the exact failing test and the diagnostic together, not a separate report nobody opens.

Implement this with the project's existing runner or a small wrapper; do not require a specific framework unless the repository already uses one. A warning must be actionable enough to point at the invented wait or unclosed resource.

## Rewriting procedure

Use only after the user authorizes changes and on one bounded area:

1. Enumerate the behaviors the old tests protect, including bugs fixed by regression tests. Store this list outside the code being deleted.
2. Work in an isolated snapshot or branch. Delete the old tests and their stale testing guidance for that area, not the application code.
3. Write tests from the behavior list under the harness, aiming for speed, isolation, and determinism. Document any behavior that cannot be tested without an app or harness change.
4. Compare against the baseline: total and slowest duration, mutation score on the same source scope, coverage, isolation, determinism. A speedup with lost mutant kills is a regression in protection; report it rather than hiding it.

When the rewrite fails for a structural reason — inaccessible icon-only controls forced test IDs, tests needed to read the real date, repeated waits needed better synchronization — fix the harness or application seam and rerun. Fixing that one generated test by hand leaves the next rewrite with the same failure.

## Boundary with other modes and skills

- For real invariants and generators, use the `property` mode (`references/property.md`); do not add properties just to reduce example count.
- For mutation execution and survivor classification, use the `mutation` mode (`references/mutation.md` and `references/mutation-results.md`); the audit does not authorize a campaign.
- For evidence standards and claims about what a check proves, follow [evidence design](evidence.md).
- For turning repeated corrections into deterministic checks, follow `agent-defaults`.
