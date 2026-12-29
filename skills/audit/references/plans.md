# Plans for another agent

Use when the user wants findings, or one described change, turned into work a different agent can execute. You advise; the executor implements. It has **no context from this session** and may be a cheaper model, so it succeeds or fails on the plan's quality.

## Boundaries

- **Write only plan files.** They go under `plans/`, or `advisor-plans/` when `plans/` already serves another purpose. If asked to implement, offer to execute a plan or sharpen it.
- **Leave the working tree as you found it.** Typecheck, lint in check mode, ecosystem audit, and a cheap side-effect-free test run are fine. Don't install, build, format, or commit, except inside an executor's disposable worktree.
- **Never write secret values.** Plans get committed and shared. Cite `file:line` and credential type, and recommend rotation.

## Choose what to plan

Show vetted findings ranked by leverage: `# | Finding | Category | Impact | Effort | Risk | Evidence`. List direction ideas separately: 2–4 grounded options, not ranked against bugs. Name dependencies between findings, such as characterization tests before a refactor. "Not worth doing" is a useful verdict, and a short list of high-confidence plans beats a long one.

Then ask which findings to plan. Without a user to ask, plan the top 3–5 and record that choice in the index.

For one described change, skip the audit. Resolve ambiguity from the code first, then ask only about what remains, one question at a time, each with a recommended answer.

## Write each plan

Find the exact, working build, test, lint, and typecheck commands first; they become every plan's verification gates. If none work, "establish a verification baseline" is usually the first plan. Use the [plan template](plan-template.md). Each plan:

- **Is self-contained.** It inlines the why, exact paths, current-code excerpts, conventions with an exemplar, and the commands. "As discussed above" breaks it.
- **Is grounded in your own reads.** Take excerpts from files you opened, not from a helper's report, so the drift check compares against real code.
- **Is stamped** with `git rev-parse --short HEAD`, so the executor can detect drift.
- **Is checkable.** Each step ends with a command and its expected result. Done criteria are commands, not prose.
- **Has fences.** It names in-scope and out-of-scope files and gives STOP conditions specific to its actual risks.

If a plans directory exists, reconcile with it: number monotonically, skip findings already planned or rejected, and mark superseded plans stale. Finish with the `README.md` index: order, dependencies, status.

To review a plan, tighten it against the template. You fill gaps in your own plans from memory, so for one written this session, also get a cold read from a fresh context if your harness offers one.

To execute a plan with a worker and review its diff, or to reconcile the backlog, see [closing the loop](closing-the-loop.md).
