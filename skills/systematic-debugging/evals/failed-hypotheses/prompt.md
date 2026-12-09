---
tags: [skill-creator]
max_turns: 10
timeout_seconds: 180
allowed_tools: [Read, Glob, Grep, Skill]
---

An importer intermittently reports `Unexpected end of JSON input`. We switched JSON parsers and changed the UTF-8 decoder; both attempts left the stream reader unchanged, and the error still occurs. We log the parser exception but not whether the reader reached the end of the record before calling the parser. Another agent is editing an unrelated module in the same worktree. Should we rewrite the importer? Give me one experiment to run first. No code or payloads are attached.
