---
tags: [skill-creator]
max_turns: 10
timeout_seconds: 180
allowed_tools: [Read, Glob, Grep, Skill]
---

Our feature tests use real sleeps, Date.now(), waitFor polling, data-testid selectors, and 30-second custom timeouts. Every flaky fix raises the timeout, and we are adding more tests next sprint. What should we change? Read-only advice please.
