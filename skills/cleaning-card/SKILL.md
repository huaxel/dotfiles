---
name: cleaning-card
description: Pick and run one due routine from a durability ledger — the "cleaning card" on the toilet wall. Use when asked to do a routine, a cleaning pass, "the card", "up my sleeve", or when you have idle capacity and want the stalest useful check. Selects least-recently-done and samples among overdue; never schedules or pushes.
license: MIT
disable-model-invocation: true
---

# Cleaning card

A fixed list of routines plus a ledger of when each was last done. You never
remember the list: invoke this match, it reads the card, picks the due job, runs
it, and stamps it.

The card lives at `~/.pi/agent/memory/card.md`. It is the single global ledger
for the whole portfolio; `last finding` records the repo the work landed on.

## Invocation

`cleaning-card [cheap|normal|deep]`

The argument is the budget for this pass, not a schedule:

- `cheap` — only low-token routines (greps, diffs, doc reads)
- `normal` (default) — cheap + normal
- `deep` — everything, including the expensive zoom-outs

## Selection

1. Read the card. If it is missing, create it from the routine table below with
   every routine never done.
2. Drop rows that are not due: `today - last done < due after`, or `retry-after`
   is in the future. Never done counts as due.
3. Drop rows above the declared budget tier.
4. Among what remains, take the stalest third (at least the single stalest, at
   most the top three) and pick one at random. Not always the strict stalest —
   random among overdue keeps the rotation honest without a rigid order.
5. Nothing due? Say so. Offer the stalest row and stop; do not invent work.

For repo-scoped routines, choose the repo the same way from `~/projects/*`:
prefer a repo with commits since its last recorded finding, and break ties by
staleness. Record `routine@repo` in the finding so the next pick knows where it
was done.

## Running a routine

Do the routine's procedure for real and report the finding. Output shapes differ
by routine: architecture/perf/security return a findings artifact; docs/dead-code/
deps may return a diff. **Never commit, push, or open a PR on your own** — stamp
the card, report, and stop.

After the run, append to the row: `last done` = today, `last finding` = one line
(with repo@sha where relevant). If it was blocked, or the current model could not
do it, set `retry-after` to a month out instead of pretending it passed. That is
how the card remembers what was too hard and re-offers it later.

Also note in the finding whether the outcome was `gold` (found something) or
`clean` (nothing) — the ledger doubles as a yield log, so ceremonies can be
retired after a few cycles.

## Routine table

| routine | cost | due after | procedure |
|---|---|---|---|
| architecture | deep | 45d | Zoom out on the chosen repo: read AGENTS/README/docs and the module map; ask "is this still the right shape?" Name one structural mismatch, its evidence, and the smallest move. Findings artifact, no commit. |
| docs-drift | cheap | 14d | Check README/AGENTS/docs commands, paths, and claims against what actually exists; report mismatches with line refs. |
| dead-code | normal | 30d | Run the repo's dead-code tooling (vulture/ts-prune/etc.) or grep; triage hits into real vs. entry-point/serialization false positives; propose a minimal diff for the confirmed ones. |
| dependencies | cheap | 30d | Stale or vulnerable deps, unused deps, lockfile confusion; rank by risk. Read-only. |
| tests | normal | 21d | Find flaky/tautological tests or missing invariants; fix root causes, not retries. Root-cause only. |
| memory-vs-disk | cheap | 30d | Check memory/wiki/ledger entries that cite paths, commands, or repos that no longer exist; report stale links. |
| security | normal | 60d | Re-read SECURITY/AGENTS threat model against the current surface: secrets, permissions, injected config. Flag drift. |
| perf | deep | 45d | Pick one measurable target (CI p90, bundle size, page load); profile, change, and verify against the target. |
| experiments | normal | 45d | Find shipped or abandoned feature flags/experiments past their date; propose inlining or removal. |

Notes:

- `docs-drift` and other deterministic guards may already run unattended (e.g.
  bf-tax-automation's in-repo `make doctor`, which covers the 13 drift guards
  plus ty/complexity/dead-code measurements). If a routine is covered by such a
  check, record it as such rather than redoing it by hand.
- For bf-tax, a card row picks up `make doctor`'s work order rather than
  re-running the scan. (Its former machine-local launchd route was retired
  2026-12-24.)
- A routine that has returned `clean` three times in a row is a candidate to
  retire; say so when it is picked.
