# Audit playbook

A finding is only a finding with evidence. "Probably has N+1 queries somewhere" is not one. "`orders/api.ts:142` issues one query per order item inside a loop" is. Size the effort to the repo: a 2K-line CLI needs a lighter pass than a monorepo.

## Categories

These are prompts for attention, not checklists to complete. Look where failure would be costly.

1. **Correctness:** swallowed errors on critical paths, unawaited async work and races, unchecked nulls, boundary cases, unhandled states, non-idempotent retries, clusters of type-system escapes, leaked resources.
2. **Security:** frame findings as defensive maintenance: the code pattern, its production impact, the remediation. Plans describe code, config, and test changes, never runnable exploit strings. Look for untrusted data reaching SQL, shell, HTML, eval, or filesystem paths; missing server-side authorization or ownership checks; unvalidated input boundaries; committed or logged credentials; risky production config; sensitive data in logs or responses. Report only critical/high dependency advisories that reach runtime or distribution paths.
3. **Performance:** algorithmic and architectural wins (N+1, repeated scans, missing caching or pagination, over-fetching, bundle weight, slow CI), not micro-optimizations. Treat a missing index as "verify" unless the schema shows it.
4. **Tests:** which untested code is dangerous (money, auth, data mutation, the repo's core feature, high churn), and whether tests assert anything meaningful. A missing one-command way to verify the codebase works is the top prerequisite.
5. **Tech debt and architecture:** drifted duplicates, layering violations and cycles, dead code and finished feature flags, god modules, three competing patterns (plan consolidation on the most recent one), abstractions that are premature or missing.
6. **Dependencies and migrations:** only lag with a real cost (EOL, security cutoff, ecosystem break), deprecated APIs with removal dates, abandoned dependencies on critical paths, duplicate libraries. Estimate blast radius in files touched.
7. **DX and tooling:** missing or broken typecheck, lint, format, or hooks; slow feedback loops; setup docs that are wrong; undocumented env vars. A missing `AGENTS.md` is high-leverage when agents will execute the plans.
8. **Docs:** only where absence has a concrete cost: published API surface, contested decisions nobody can reconstruct, docs that are actively wrong.
9. **Direction:** what the codebase is evidently trying to become. Every suggestion must cite repo evidence: TODO clusters, unreleased flags, half-built modules, promises in docs or `PRODUCT.md` that the code doesn't keep, one-directional pairs (export without import), capabilities the architecture makes disproportionately cheap. A suggestion that would fit any project in the category is noise. Never re-propose something a decision doc rejected. Note the contradiction instead. Plans for direction are design or spike plans, not build-everything plans.

## Not findings

- **By-design behavior:** standard conventions such as honoring `https_proxy`/`NO_PROXY` or reading `~/.netrc`, a local dev tool shelling out to configured tools, and tradeoffs recorded in an ADR. Flag these only when the implementation adds risk beyond the convention or decision.
- **Secret values:** cite location and credential type only. The fix always includes rotation, because a committed secret stays exposed after deletion.

## Finding format

```markdown
### [CATEGORY-NN] Short imperative title

- **Evidence**: `path/file.ts:123` — what is there. (2–5 strongest sites; "and ~N similar" if widespread.)
- **Impact**: the concrete cost ("every order-list render issues 1+N queries"), not "suboptimal". For direction: who wants it and why now.
- **Effort**: S (hours) / M (about a day) / L (multi-day), including tests.
- **Risk**: LOW/MED/HIGH: what the fix could break.
- **Confidence**: HIGH (read it, certain) / MED (strong signal) / LOW (smell). LOW gets an "investigate" plan, not a fix plan.
- **Fix sketch**: 1–3 sentences, enough to judge effort.
```

## Ranking

Leverage = impact ÷ effort, discounted by confidence and fix risk. Tiebreakers: findings that unblock others (verification baseline, characterization tests) rank first; HIGH-confidence security beats equal non-security leverage; prefer fixes with a clean verification story, because executors succeed at those. Record "not worth doing" verdicts with one line of reasoning.
