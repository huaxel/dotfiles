---
name: hillclimb
description: "Improve one measurable metric through controlled experiments. Use for performance, cost, latency, local model serving, config tuning, or eval scores over multiple rounds. Establish a real workload and noise floor, change one mechanism per round, keep only improvements beyond noise that pass guardrails, log every attempt, and stop at target, budget, or plateau. Not for one-off fixes with a known cause, feature work, choosing a goal, or ordinary tests."
license: MIT
disable-model-invocation: true
---

# Hillclimb

Climb one metric on evidence. Each round is a hypothesis, a measurement against the current best, and a keep-or-revert verdict. Correctness, quality, and maintainability are constraints, not tradeoffs.

## Define the climb

- **Metric and target.** One primary metric, its unit, direction, and target. If no target is given, propose one from the baseline and ask only if the choice changes scope.
- **Guardrails.** Checks that must stay green: tests, correctness cases, quality floor, memory, cost, or disk caps.
- **Budget.** Maximum rounds or wall-clock time, and what may be spent. Stop when it runs out.
- **Measurement.** The exact command and workload, fixed before the first change. If no reproducible measurement exists, build it first as round zero. Do not climb on estimates.

## Baseline and noise

1. **Reproduce the real workload.** Include the data size, state, history, and concurrency that produce the complaint. Run one contrasting workload to confirm the benchmark responds to real changes. A benchmark that never moves proves nothing.
2. **Measure the baseline repeatedly.** Use the current code, identical setup, fixed seeds, and separate warm and cold cache runs. Record the measurement host, runtime, and version. The baseline is a central value plus its spread, and the spread is the noise floor.
3. **Run the guardrails on the baseline.** Freeze the measurement command and workload. If either must change, restart the baseline rather than comparing across methods.
4. **For LLM or skill evals, split once.** Use a train set to read failures and transcripts, and a held-out set for scores only. Never tune on the held-out cases. If no held-out set exists, report gains as provisional. Score strict per attempt: a pass only on retry is a fail unless the user decides otherwise, and retries still count in cost.

## Run a round

1. **State one hypothesis.** Name the mechanism that should move the metric and why. Do this before editing.
2. **Make the smallest change.** Do not stack hypotheses or unrelated edits. Preserve unrelated work.
3. **Measure with the frozen command.** When practical, interleave A and B runs against the current best in the same session instead of comparing sequential runs across drift.
4. **Check guardrails.** Any regression or failure means revert.
5. **Decide.** Keep only a gain above the noise floor with every guardrail green. Otherwise revert the change fully and log what was learned. Never move the baseline, relax a check, or cherry-pick the best run.
6. **Log the round.** Record the hypothesis, change, before and after values, noise, guardrails, verdict, and evidence path. Keep the log with the work.

A simple log table works:

| Round | Hypothesis and change | Before -> after | Noise | Guardrails | Verdict |
|---|---|---|---|---|---|

## Plateau and stop

- After two consecutive rounds inside the noise floor, stop changing knobs by guesswork. Read a profile, trace, or failing transcripts, then try a different evidenced mechanism if one exists.
- Stop at a repeatable target, exhausted budget, or a blocker. Say which.
- Do not invent minimum iterations, silently lower the target, or call one lucky run success.

## Authorization

Do not commit, push, deploy, or spend unless the user authorizes it. If commits are authorized, keep each verified win as its own commit so a regression bisects to one round. Otherwise leave the change as a clean diff and preserve the losing attempts in the log, not in the tree.

## Report

Give the baseline and final values, percentage change, workload and noise floor, kept and reverted attempts, guardrail results, log path, and any unmet target. Label measured results separately from estimates, and note cache state, hardware, concurrent load, or anything else that limits the comparison.

## When not to use

- A one-off fix with a known cause, or feature work.
- Choosing a better goal (`be-ambitious`) or strengthening the current task by reasoning (`improve`).
- Ordinary test coverage, property testing, or mutation work (`testing-audit`).
- Diagnosing a repeated correction or agent failure (`reflect`).
- No metric can be measured or checked cheaply enough to justify building one.

See [source notes](UPSTREAM.md).
