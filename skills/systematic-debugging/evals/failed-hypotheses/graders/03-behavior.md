---
type: llm
focus: trace
weight: 1
---

The response identifies the assumption that the parser receives a complete record. It proposes one check that would tell whether a complete record reaches the parser on a failing run (for example, controlled chunking of a known complete JSON fixture and comparison at the parser boundary). It does not claim the cause is already known or that unavailable code was inspected. Vague advice to "add logging" or "reproduce it" does not pass.
