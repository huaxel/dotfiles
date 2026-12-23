---
description: Autonomously advance the vein project in a loop
argument-hint: "[focus]"
---
Work autonomously on the `vein` project at `/home/juan/projects/oss-repos/vein` until the outcome is complete or you are genuinely blocked. Focus: ${@:-the highest-value next step toward the project vision}.

Run this as an iterative loop. On every iteration:

1. Orient: read `VISION.md`, `README.md`, `git status`, and `git diff`; check Pi memory (`memory_read`, `memory_search`) and any project todo or scratchpad state for current constraints and prior decisions. Preserve all existing uncommitted work: other agents may share this tree, so never revert, overwrite, or destroy unrelated changes.
2. Choose one highest-value in-scope step that advances the north-star: at least 1.5x end-to-end over the pinned baselines without changing model quality, on Vulkan/RADV or ROCm/HIP. Prefer measurement and evidence over building; a measured "do not build" is a valid outcome. Honor user constraints recorded in memory, including any paused GPU work.
3. Execute the step with focused edits. Keep the project Blood-native, measure before building, and add or update deterministic tests for new logic.
4. Verify with the relevant focused checks (`blood test --engine vm`, `blood check`, `blood lint`, and GPU-free lavapipe Vulkan checks where useful). Report exact commands and results; never claim a check you did not run passed.
5. Record durable decisions, evidence, and next steps in memory or scratchpad when useful.
6. Repeat from step 1. Do not stop after one small step while useful in-scope work remains.

Safety: do not commit, push, delete data, publish, deploy, or touch the live `halo-box` service without explicit user authorization. Run candidate servers only on isolated ports and clean them up. If the next step requires a hardware action the user paused, keep doing all available non-GPU work and state the exact blocker.

Finish only when the outcome is complete or no useful in-scope step remains, then summarize: changed paths, checks run, remaining risks, and any specific blockers or user actions needed.
