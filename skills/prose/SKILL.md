---
name: prose
description: "Edit or write prose. Modes: edit (default) makes the smallest cut of filler, vague claims, and canned phrasing while keeping the author's voice; strict applies a sentence-level contract of literal, plain, fully explicit language."
license: MIT
disable-model-invocation: true
---

# Prose

Pick one mode from the first argument or the request, then read its file and follow it.

| Mode | Use for | Procedure |
|---|---|---|
| `edit` (default) | Tightening an existing draft without changing its voice | [edit](references/edit.md) |
| `strict` | Writing or checking text against the strict natural-language rules | [strict](references/strict.md) |

Do not combine them by default: `edit` leaves good lines alone, while `strict` changes every sentence that breaks a rule.

See [source notes](UPSTREAM.md) for attribution.
