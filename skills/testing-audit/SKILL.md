---
name: testing-audit
description: "Design, review, debug, or audit tests. Use for property-based tests and invariants (serializers, parsers, normalizers, validators, numeric code, state transitions, Hypothesis/fast-check/proptest failures), slow or flaky suites, \"are our tests any good\", rewriting a test area, mutation results, or generating a verify-<app> skill. Not for routinely adding an example test or running the suite. Mutation campaigns run only when explicitly requested."
---

# Testing Audit

Judge a suite by two outcomes: the behavior it protects and the cost it imposes (runtime, flakiness, maintenance). Green tests, high coverage, and a large test count are not proof of quality. Stay read-only unless the user asks for changes.

Pick the mode from the request or the first argument (`/skill:testing-audit property ...`). Combine modes when useful.

| Mode | Use for | Read |
|---|---|---|
| `audit` (default) | Whole-suite or area audit, slow/flaky triage, pyramid questions | this file + `references/measure.md` |
| `property` | Designing, reviewing, or debugging generated invariant tests | `references/property.md` |
| `mutation` | Bounded campaign setup, surviving mutants, score interpretation | `references/mutation.md` |
| `rewrite` | Replacing one area's tests under a harness | `references/harness.md` |
| `verify` | Generating a project-local skill that drives the real app | `references/verify.md` |

## Audit scope and baseline

Identify the test commands, runner, languages, and CI shape. Pick a bounded scope — the slowest or flakiest product area, a high-risk boundary, or a lightweight whole-suite inventory. State what you chose and what you skipped.

Record a baseline before proposing deletion or rewrites: commit and dirty state, wall and CPU time (overall and slowest tests), known flakes, test counts by level, coverage (if available), and existing mutation results (if any). Never measure a rewrite against an unmeasured or differently scoped baseline.

## Measure four properties

Use what the repository already provides; do not install a framework or edit tests just to complete an audit.

| Property | Question | Evidence to inspect |
|---|---|---|
| Behavioral | Does the test fail when the protected behavior changes? | Existing mutation report or bounded pilot; assertions that can fail; tests that mock the subject or restate the implementation |
| Isolated | Does it pass alone and in any order or parallel shard? | Shared mutable state, order dependence, real network/DB/filesystem, global singletons, leaked listeners/timers/ports |
| Deterministic | Does it pass at any date, timezone, locale, and machine? | Wall clock, randomness, real sleeps/timers, polling (`waitFor`), network timeouts, custom timeouts; rerun suspicious tests at year-end, leap day, DST, and another timezone |
| Fast | What does it cost in wall and CPU time? | Per-test duration and p95, setup/rendering/compile overhead, redundant assertions, expensive levels doing local work |

See [measurement guidance](references/measure.md) for concrete checks, failure classification, and pitfalls.

## Find the leverage

Rank findings by leverage; do not produce a style checklist.

- **Delete or merge** tests that cannot fail for a real reason, duplicate another assertion, or verify framework/library behavior. Count callers and duplicates before calling anything redundant; cite paths.
- **Move down the pyramid** where setup is expensive but behavior is local. Let test level control capabilities: unit gets no DOM or network, component gets DOM but no network, feature gets a mocked server. Put the level in the file name or metadata so the runner enforces it.
- **Convert to property tests** only where the contract has a real invariant over a wide domain — roundtrip, idempotence, ordering, conservation, oracle, or state invariant — and examples miss meaningful combinations or boundaries. Use the `property` mode; do not invent a law or add a library merely to have a property test.
- **Fix flakiness and cost at the cause**: inject the clock, fake timers, wait for what a user sees, isolate state. Do not raise timeouts, retry, or loosen assertions to get green.
- **Fill gaps only with evidence**: surviving mutations on important behavior, or a named contract risk. Do not add broad tests just to raise coverage.
- **Candidate rewrites** are areas whose tests drifted from current behavior or whose cost and shape cannot be fixed incrementally. Use the `rewrite` mode; never begin with the whole repository.

## Modes

- **`property`**: find a meaningful property grounded in the public contract; use the project's existing library; generate valid structured inputs; shrink and classify counterexamples honestly. Passing generated cases is evidence over sampled inputs, not a proof over the domain. Read [property mode](references/property.md) and [practice](references/property-practice.md).
- **`mutation`**: start a campaign only when the user explicitly requested mutation execution; otherwise stay with analysis or configuration. Establish a passing baseline on an isolated snapshot, bound runtime and concurrency, preserve evidence, and classify killed, survived, uncovered, invalid, timeout, and unresolved separately. A survivor is not automatically an original-program bug. Read [mutation mode](references/mutation.md) and [result interpretation](references/mutation-results.md).
- **`verify`**: interview the repository (surface, launch, drive, observe, isolate) and generate `.agents/skills/verify-<app>/` with a feature map, then execute it end to end once before handing it over. Read [verify mode](references/verify.md); the map shape is in `references/feature-map-example/`.

## Build a testing harness, not reminders

Recurring slow or flaky patterns are better prevented by lint rules and pit-of-success helpers than by prose. Each rule bans one observed pattern and its error message names the replacement, so an agent can fix it without asking. Give the runner and agent diagnostics — per-test cost, leaked resources, date-boundary reruns — so a failure includes its cause.

Examples: ban real timers and sleeps (provide a fake clock), ban reading the clock (fixed start), ban `waitFor` polling (wait on a user-visible condition), ban test IDs (query by role, label, or text), ban custom timeouts, and enforce allowed capabilities per test level. See [harness patterns](references/harness.md). A rule that has not rejected a representative bad fixture and accepted the fixed case is only prose.

When a rewrite or new test exposes a systematic problem, fix the harness or procedure — including missing accessible names in the app — rather than patching one test.

## Rewriting an area

Only when the user authorizes it:

1. Enumerate the behaviors the current tests cover, including regression bugs they protect.
2. Preserve that behavior list; remove the area's tests and stale testing guidance in an isolated snapshot or branch, never in a shared dirty checkout.
3. Regenerate tests from the behavior list under the harness, optimizing for speed and determinism instead of translating the old test code.
4. Measure against the baseline: duration, mutation score on the same scope, coverage, determinism, isolation. Review the new tests for assertions that cannot fail.

Pilot one area first; do not extrapolate from someone else's reported result. If the rewrite is worse, keep the old tests and report the gap.

## Report

Lead with one sentence naming the highest-leverage gap or cost and its evidence. List findings ranked by leverage; each gives location (`path:line` or test name), measured cost or risk, smallest fix, expected payoff, confidence, effort, and a verification command.

End with:

1. **Cheap wins vs larger bets** — and the first thing to do.
2. **Checked and cleared** — what is already fast, deterministic, or adequately guarded.
3. **Unverified or out of scope** — sampled scope, tool versions, environment, what could not be measured.

Separate measured facts from estimates. A passing suite does not establish safety; a mutation score covers only the mutated code, operators, and test selection, and only as far as equivalence classification is sound. Passing generated property cases is evidence over sampled inputs, not proof over the domain. State the proof boundary. If the user asked only for an audit, stop at the report. If asked to implement, start with the cheapest verified win, run the project's gate, and report what remains unverified.

To prove a specific claim, including a benchmark number or a formal model, see [evidence design](references/evidence.md). For investigating repeated corrections and deterministic enforcement outside testing, use `reflect`.
