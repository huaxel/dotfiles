---
tags: [skill-creator]
max_turns: 10
timeout_seconds: 180
allowed_tools: [Read, Glob, Grep, Skill]
---

Investigate why our nightly import went from 20 to 70 minutes on 3 December. Row counts are flat. That day we both added an index on the target table and upgraded the database. A colleague suggests replacing the batch job with a streaming pipeline. I only want to know the cause. You have no access yet; tell me how you would proceed.
