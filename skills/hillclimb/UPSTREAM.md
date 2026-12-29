# Source notes

Locally authored from a review of public hillclimb skills and eval guides. No upstream text, scripts, agents, or tool packages were copied or installed.

Inspected during design:

- Anthropic, `anthropics/skills` — `claude-api/shared/evals/eval-hillclimb.md` (`/claude-api hillclimb`): train/held-out discipline, baseline prerequisites, transcript reading, budget, and test-set delta.
- `0x7067/pstack` and `backnotprop/pstack` hillclimb: controlled metric loop, workload sensitivity, noise, frozen method, per-round log, and plateaus.
- `yeachan-heo/oh-my-claudecode` hillclimb: one hypothesis per round, one commit per verified win, fixed baseline command, and decision trail.
- `edonadei/caliper` `hillclimb-skill`: skill-eval train/held-out split, noise floor, and strict keep/revert.
- `steve-cooks/hillclimb`, `wondelai/skills` hillclimb, and `jonmumm/skills` hillclimb: artifact quality loops, frozen scorecards, and independent judging. Those judge-panel mechanics are intentionally left out of this first local version.

The local version follows this repository's authorization and worktree rules: commits, pushes, deployment, and spending need explicit user approval.
