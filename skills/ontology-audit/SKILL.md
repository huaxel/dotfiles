---
name: ontology-audit
description: "Find and enumerate code that compensates for a mismatch in what a thing is: identity reconstructed from strings/paths/filenames, one fact with two authorities, compatibility shims, copies kept in sync, sentinels for absence. Use when explicitly asked to audit workarounds, compatibility layers, or an underlying ontology issue. Not for ordinary code review, bug hunts, or style cleanup."
disable-model-invocation: true
---

# Ontology Audit

Find the places where code works around a mismatch between what the system **is** and what its representation permits. This is a read-only inventory unless implementation is requested.

## 1. Name the model and the mismatch

State what the domain objects are (a session, machine, provider, quota bucket, skill, user, file) and where their identity should be held. An ontological workaround is not any complexity or defensive code: it is code that **compensates for a missing or wrong type, identity, relationship, or authority** — recovering identity on demand, keeping two truths aligned, translating between incompatible representations, inventing a stand-in, or encoding absence/ownership in a sentinel or side file.

Do not count:
- ordinary validation, hardening, or error handling;
- domain rules that happen to be complex;
- third-party/vendored code unless the user's code duplicates its definition to work around it;
- parsing a format the code owns. Binary/layout parsing counts only when it duplicates another authority's definition.

## 2. Sweep in rounds, not one grep

Scope the codebase first; exclude dependency, build, runtime-state, and vendor directories and say what was excluded. Read the current working tree, not only HEAD.

1. **Named-workaround sweep** (comment-anchored, high signal): `workaround`, `compat`, `legacy`, `fallback`, `shim`, `shadow`, `mirror`, `keep in sync`, `must match`, `sentinel`, `placeholder`, `alias`, `normalize`, `slug`, `canonical`, `guess`, `best-effort`, `in sync`.
2. **Structural sweep** for the classes:
   - identity computed from a string/path/filename (split, slug, hash, path parse, case-fold, name translation map);
   - two representations of one fact, with sync/copy/merge/conflict code or a test asserting equality;
   - absence encoded as a value (`''`, `0`, `-1`, `'unknown'`, `null` vs missing) and defaulting/coercion;
   - namespace flattening, renaming, collision handling, sanitization;
   - wrappers/launchers resolving which physical provider or module a name means;
   - sidecar locks, owner fields, TTLs, stale-steal, conflict copies;
   - foreign formats rendered into another tool's encoding;
   - migration/provenance headers, legacy views, retired scopes.
3. **Boundary sweep**: CLIs, deploy/platform scripts, tests, package patches, config files, and docs that state the rule the code compensates for.

## 3. Verify and group

Read each candidate's callers, tests, and comments before counting it. Drop false positives. Group sites by the **underlying gap**, not by symptom or directory: one group per missing entity/identity/authority, with a table of `site (path:line)` and what the code does instead.

For each group state:
- what is actually being represented (the true entities);
- how they are represented instead (strings, paths, copies, sentinels);
- the compensation sites with file:line;
- whether it is deliberate/asserted, accidental/drifting, or a known risk, citing the test or comment;
- the cost if the compensation is wrong.

## 4. Completeness passes

Ask different questions rather than re-grepping:
- **Retirement:** does every shim have a delete condition or tidy-up check? Is there a migration path?
- **Coverage:** would a test or gate fail if the compensation were wrong? Which claims are unpinned?
- **History:** did the gap already cause an incident or commit? (Use git log only when authorized and useful.)

## 5. Report

Start with the one gap underneath, then the grouped inventory, then a short ordered remediation list (smallest fix that removes a wrong answer). State scope, method, and limits explicitly; never imply exhaustive coverage. Do not edit code, commit, or publish unless asked.
