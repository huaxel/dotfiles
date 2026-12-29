---
name: prose
description: "Edit or write prose. Modes: edit (default) makes the smallest cut of filler, vague claims, and canned phrasing while keeping the author's voice; strict applies a sentence-level contract of literal, plain, fully explicit language; voice drafts or revises in Juan's voice for a given recipient and language."
license: MIT
disable-model-invocation: true
---

# Prose

Pick one mode from the first argument or the request, then read its file and follow it.

| Mode | Use for | Procedure |
|---|---|---|
| `edit` (default) | Tightening an existing draft without changing its voice | [edit](references/edit.md) |
| `strict` | Writing or checking text against the strict natural-language rules | [strict](references/strict.md) |
| `voice` | Drafting or revising in Juan's voice when explicitly asked | [voice](references/voice.md) |

Do not combine them by default: `edit` leaves good lines alone, `strict` changes every sentence that breaks a rule, and `voice` writes in Juan's own voice.

See [source notes](UPSTREAM.md) for attribution.
