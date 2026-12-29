---
name: audit
description: "Audit a codebase or product through five lenses in one pass and return one ranked report: stupid choices, implicit state machines, ontology mismatches, design-system drift, and user journeys. Name a lens to run only that one. Read-only unless asked to fix. For tests use testing-audit; for a diff use code-review."
license: MIT
disable-model-invocation: true
---

# Audit

Run every lens that applies, then give one combined report. If the user names one or more lenses, run only those. Treat any other argument as the scope, such as a directory, feature, or flow.

| Lens | Question | Procedure |
|---|---|---|
| Stupid choices | What is the dumbest thing here, and what could be 10x better? | [stupid](references/stupid.md) |
| State machines | Which state machines exist without being named, and where do they break? | [states](references/states.md) |
| Ontology | Which code compensates for a wrong type, identity, or authority? | [ontology](references/ontology.md) |
| Design system | Which UI patterns repeat without a shared component? | [design-system](references/design-system.md) |
| User journeys | Where does a new user get stuck in one real flow? | [journey](references/journey.md) |

## Run

1. **Scope once.** Read the project instructions, `git status`, entrypoints, and layout, and reuse that for every lens. In a large repository, choose the areas that matter most and say what you left out.
2. **Decide which lenses apply.** Skip the design system lens when there is no UI. A CLI or API still has user journeys. Give a one-line reason for each skipped lens.
3. **Read and follow the procedure for every lens that applies.** Do not answer a lens from its name alone. Follow its method and evidence rules, but save the reporting for the combined report.
4. **Walk one journey for real** if the product can run safely in isolation. If it cannot, trace the journey from source and label it as not exercised.

Every lens is read-only unless the user asks for changes.

## Report

For a single lens, use the report format in its procedure. Otherwise:

1. **Verdict:** the most important finding across all lenses, in one sentence with its evidence.
2. **Findings:** one list ranked by consequence, not grouped by lens. Give each its lens, `path:line` or observed step, impact, smallest fix, and whether it is confirmed or inferred. When several lenses hit the same cause, merge them into one finding and name each lens; that overlap is a strong signal.
3. **Per lens:** one line each with the result, including "nothing significant" or "skipped" and why. Do not pad a lens that found nothing.
4. **Coverage:** what you did not inspect or run.
5. **First step:** the one change to make first.

See [source notes](UPSTREAM.md) for attribution.
