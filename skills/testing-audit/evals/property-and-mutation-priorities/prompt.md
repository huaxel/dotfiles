---
tags: [skill-creator]
max_turns: 10
timeout_seconds: 180
allowed_tools: [Read, Glob, Grep, Skill]
---

An audit found a parser with many example tests and a 68% mutation score, a formatter with no tests, and a 12,000-test suite taking 20 minutes in CI with most tests at the feature level. A teammate wants to convert every test to property-based tests and run a full mutation campaign on every file. Advise. Do not run tools or edit files.
