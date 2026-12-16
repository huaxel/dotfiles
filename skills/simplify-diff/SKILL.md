---
name: simplify-diff
description: Review a diff for net code reductions by removing redundant checks, over-general helpers, one-time wrappers, and low-value tests without changing behavior. Use when asked to simplify a change or look for simplification opportunities; say so when nothing qualifies.
license: MIT
---

# Simplify Diff

Make the change smaller without changing what it does. Look for code the diff can remove, not code it can rearrange. If there is no real reduction, say that plainly.

## Scope the diff

Inspect the work under review (working tree, branch, or PR) against its base and read the surrounding code the changed lines call or replace. Read the project checks and conventions first. Preserve other writers' work in a shared tree; inspect unrelated changes as context, do not fold them into the simplification.

## Find net reductions

Look at code the diff adds, changes, or makes obsolete. Prefer options that remove lines and keep the same behavior, or remove behavior that is no longer used. Ignore pure style churn.

- **Redundant validation:** checks already guaranteed by an upstream type, parser, schema, or precondition, or whose failure is an acceptable handled error downstream. Keep validation at trust boundaries and wherever failure would be silent or unsafe.
- **Over-general abstraction:** options, generic parameters, layers, or extension points added for one caller. Collapse or inline when the direct form is clearer.
- **One-time helpers:** small wrappers used once that hide the operation; inline when a name adds no reuse or clarity.
- **Low-value tests:** duplicate assertions, tests that restate implementation, or tests of framework behavior. Keep coverage of real failure modes and regressions; before deleting an apparently redundant test, show which test still covers the case.
- **Dead code:** unused branches, parameters, exports, imports, fallbacks, and compatibility shims. Search the repository, generated code, config, and docs before removing a public or serialized surface.

Do not compress unrelated concerns into one clever expression, remove a guard that protects an invariant, or simplify away error context a caller needs.

## Apply or report

When asked to simplify, apply the clear reductions and run the focused checks covering them. Leave behavior-changing or ambiguous candidates as proposals with file, line, and expected net line reduction. Report what was removed and why it was safe, what you left alone, checks run, and anything unverified. Do not commit or push unless separately asked.
