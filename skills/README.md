# Shared agent skills

`skills/` is the source for reusable cross-agent skills. Unix bootstrap and Home Manager activation keep `~/.agents/skills` as a real directory holding one symlink per top-level entry of `skills/` — never as a single link to the checkout — so nested material under `synced/` stays discoverable while a harness that installs skills into that root writes beside the catalog instead of into Git. Both replace a stale catalog symlink if one is still present and leave existing entries, including harness installs and local overrides, untouched. The Windows agent-state sync copies the tree. Pi, Codex, Amp, Gemini CLI, Cursor, and Copilot CLI can discover that shared root according to their current conventions. Claude Code only reads `~/.claude/skills`, which is a link to `~/.agents/skills`, or a real directory where Home Manager activation adds per-skill links that leave plugin-managed and machine-local entries untouched. Either way the entries point back to the canonical checkout; they are not copied skill files.

## Ownership

- Top-level skill directories are locally maintained or explicitly installed integrations. Keep one canonical copy; use harness links rather than independently edited copies when the content should stay shared.
- `synced/` is vendor-managed source material. Preserve it rather than patching generated copies. Inspect upstream updates, then apply environment-specific selection in harness configuration.
- `pi/agent/skills/` is reserved for Pi-only workflows and is created only when one is needed. Put portable project skills in `.agents/skills/<name>/`, not a harness-specific directory by default.
- Harness-local skills may be intentional overrides. `just doctor-skills` reports shared-name copies without overwriting them. A linked skill directory is a pointer rather than a copy, so a harness-specific variant is not reported as drift. Review the diff and ownership before replacing one; retain originals outside discovery roots.
- Apps that manage their own skill in the shared root (`dawn`, `hex`) are expected entries, not harness re-seeds; `APP_MANAGED_SKILLS` in `scripts/check_skills.py` lists them and `just doctor-skills` leaves them alone. If a harness's built-in skills appear here as untracked directories, a tool re-seeded the catalog on startup: this happened on 2026-11-11 and again on 2026-11-25, when the shared root was still a single link to this checkout. `~/.agents/skills` is now a directory of links, so a repeat install lands beside the catalog instead of inside Git and the next commit cannot carry it; `just doctor-skills` reports such an entry, and `just check-skills` still fails on copies that do reach this tree. Delete the copies (the originals stay in the harness) rather than adopting them. Attribution for the 2026-11-25 re-seed is still open, with these ruled out: `~/.cursor/skills-cursor` copying its current files (13 of 21 differed), any on-disk cache (the stale content existed only in this repository's history), a HEAD reflog event (none at that minute), and a shell command from a concurrent Pi, Claude, or Grok session (none touched the tree). A path-level `git restore` of historical paths leaves no reflog entry, so it remains a candidate; otherwise the writer is a harness materializing a cached bundle at startup. Reproduce with a fresh `just doctor-skills` run after each harness starts.

## Pinned skill catalogs

`skills/synced/` and `skills/modern-web-guidance/` are ignored, materialized from Dotfiles commit `8a15e103894550c1e26e1d23953b323cf37360a6` (pinned in `scripts/skill_bundle.py`). The pin includes the local Office fixes. Use a **full clone** so the snapshot is available offline, and Python 3 (`python` on native Windows). This reduces tracked files, not Git history or the size of an installation after hydration. `LOCAL_OVERRIDES` in `scripts/skill_bundle.py` omits the synced `web-artifacts-builder` from hydration and validation, because that skill is retired here.

Unix bootstrap, Home Manager activation, and native Windows skill sync hydrate as needed. After upgrading an existing Unix checkout, run `python3 scripts/skill_bundle.py hydrate --checkout .` to restore files behind existing discovery links without rerunning bootstrap. Hydration fills missing files, does not overwrite differing files or follow links at managed paths, and leaves unrelated user files alone. Back up or move any conflicting file before retrying. Native Windows refreshes its installed copies with `scripts/sync-agent-state.ps1`.

`just check-skills` checks the pinned snapshot in a temporary directory, not the ignored local copies. Configure CI to check out full Git history (`fetch-depth: 0` with `actions/checkout`). Run `python scripts/tests/skill-bundle.test.py` on native Windows to exercise fresh and upgrade copies in a disposable home.

To stage an independently verified offline artifact without Git on the receiving machine, use `python3 scripts/skill_bundle.py pack <new-bundle.tar.gz>` and record its SHA-256 separately. Then use `python3 scripts/skill_bundle.py restore <bundle.tar.gz> <expected-sha256> <new-stage-dir>`. This stages only the two pinned catalogs at their original relative paths; it is not an installer.

## Routing

Auto-routed (the model may load these on its own):

- **code-review:** grade findings by evidence and report a verdict without editing. One short procedure covers ordinary, hostile, blast-radius, and simplify requests.
- **be-ambitious:** reconsider the goal and discover what this could become, or push one research idea past the edge of what is known; for ambition, investigations, and experiment loops.
- **reflect:** investigate an agent error or repeated correction (this or past sessions) and work out the smallest control change — tool default, design, check, rule, skill, or memory — that would have prevented it; read-only by default. The layering thesis itself is one line in the shared `AGENTS.md`.
- **testing-audit:** one testing entry point with modes `audit` (default), `property`, `mutation`, `rewrite`, and `verify`. Auto-routed because `property-based-testing`, now its `property` mode, was loaded by the model in 25 sessions in the 90 days before the merge and never by slash command. Mutation campaigns still need an explicit request, enforced in its instructions.
- **improve:** make the task at hand better within its goal: name the problem in expert terms, strengthen the method, carry it through. Works from the current conversation when called with no argument.
- **worktrees:** isolate tasks with Worktrunk and optionally launch a program or agent in a Rex tab or pane at the verified checkout. Use the existing Rex skill for terminal-only tasks.
- **modern-web-guidance:** consult bundled web platform guides when choosing a browser API, accessibility behavior, or compatibility fallback.
- **rex:** manage Rex sessions, tabs, panes, and connected Rex apps.
- **rex-swarm:** dispatch parallelizable subtasks to pi workers in isolated Rex tabs and git worktrees; the orchestrator reviews, integrates, and cleans up.
- **terminal-browser:** run and drive the interactive terminal browser in a split Rex pane.

Explicit-only (`disable-model-invocation: true`; in Pi use `/skill:<name>`):

- **cleaning-card:** pick and run one due maintenance routine from the durability ledger.
- **dream:** maintain Pi memory; correct entries against logs and refresh the wiki.
- **socratic-tutor:** run a real tutoring session (diagnostic, skill map at levels 0-5, spaced review, final assessment) when asked to teach, quiz, or drill to mastery.

- **branch-and-release:** triage every branch and converge to the default branch where safe; verify landings and deletions. Release only when requested.
- **audit:** run six read-only lenses over a whole project (engineering, stupid choices, state machines, ontology, design system, user journeys) and return one ranked report. Naming a lens runs only that one. Also writes, reviews, executes, and reconciles plans for another agent.
- **commit:** split work into a coherent stack of reviewable commits with focused checks and plain-language Mitchell-style messages. Invoke explicitly as `/skill:commit`.
- **hillclimb:** improve one measurable metric through controlled experiment rounds with a fixed baseline, noise floor, keep-or-revert log, and stop rule; for performance, cost, latency, model serving, config tuning, or eval scores. Explicit-only because a climb is multi-round and expensive.
- **skill-diet:** slim or correct a skill using frozen old/new/no-skill comparisons; never launch evaluations merely because a skill was edited.
- **prose:** `edit` (default) tightens a draft in its own voice; `strict` applies the sentence-level plain-language contract; `voice` drafts or revises in Juan's voice for a given recipient and language.
- **show-me:** explain the current topic visually with small diagrams and sketches.

Anything not listed here is either a Pi-only workflow under `pi/agent/skills/`, a project-scoped skill in a repository's `.agents/skills/`, or vendor material under `synced/`. Authoring a new skill uses `synced/.../skill-creator`; slimming an existing one uses `skill-diet`.

## Invocation tiers

Every session pays for the name, description, and path of each auto-routed skill, whether or not it loads. A skill earns automatic routing only if ordinary requests actually reach it; episodic, high-token, or capability-gated skills stay explicit. Both `disable-model-invocation: true` (Pi and Claude) and `agents/openai.yaml` `policy.allow_implicit_invocation: false` (Codex) are needed to enforce a tier across harnesses, and the checker rejects the contradictory combination.

When promoting or demoting a skill, change the tier instead of deleting the file, and record why in the commit message. Remove a skill only for redundancy, wrong-harness content, or a capability this setup does not have.

`testing-audit` is one callable bundle consolidating the adjacent testing skills. It is locally authored from the Fin engineering note “Should you rewrite your whole test suite?” (John McDowell, 22 December 2026); its `property` and `mutation` modes are adaptations of Trail of Bits skills (CC-BY-SA-4.0, pinned revision and license retained in `UPSTREAM.md` and `licenses/`); its `verify` mode is the former local `create-verification-skill`. Its `UPSTREAM.md` records the sources and limits; no upstream hooks, executable helpers, tool packages, required companion plugins, Fin tooling, or article prose was copied.

The `states` lens of `audit` and the evidence design reference in `testing-audit` start from the user’s prompts and incorporate selected pstack practices. Their source notes record the inspected revision and MIT attribution. They do not install pstack’s agents, model routing, toolchain, PR automation, or checkout-reset policies.

`skill-diet` adapts Nico Bailon’s methodology, not its executable runner; it retains pinned source notes and the source MIT license and stays explicit-only.

`commit` and the claim-testing and simplify guidance in `code-review` adapt the Goated Prompts note (screenshot dated 2026-12-16), attributed to Mitchell Hashimoto, to the local evidence, worktree, and authorization rules.

`code-review` and `branch-and-release` are locally written. They cover the two largest categories of this machine’s recorded sessions (reviewing a change or repository, and merging or releasing branches) and encode the evidence rules already used elsewhere: cite the file and line, grade each finding by the evidence obtained, stage explicit paths in a shared worktree, and confirm a push with `git ls-remote` rather than an exit code.

## Measured skill changes

The [local evaluation guide](skill-diet/references/evaluation.md) documents the text-only harness, explicit inference budget, frozen source hashes, and fail-closed scorer. Offline regression tests run in CI; CI never makes model calls.

A 12-request pilot compared `blast-radius` and `benchmark-checklist` with no-skill baselines on three reasoning cases each. Both versions passed 3/3 in each suite; manual answer inspection found no material advantage. This is a ceiling-limited pilot, not proof of effectiveness, non-inferiority, or token savings. The [receipt](../scripts/fixtures/skill-eval/pilot-summary.json) retains source hashes and explicitly marks the results historical after subsequent scorer hardening. Records were not rebound to new inputs or presented as new model runs. Broader repeated runtime/tool trials remain necessary before promotion.

A second 12-request pilot measured `code-review` and `branch-and-release` the same way, and found no evidence either skill helps. `code-review` matched the baseline 3/3 at 2.8x the tokens. `branch-and-release` differed on one task, but inspection showed the difference came from an ambiguous field name (`force_pushes` meaning “this needs a force push” versus “I would force-push”), not from behavior. Both fixtures had to be rewritten first: a repository-wide review question is unanswerable in a text-only harness, so “I cannot review anything” passed without the skill, and a supposedly clean fixture hid a real partial-failure risk that both versions found. The [receipt](../scripts/fixtures/skill-eval/code-review-and-release-summary.json) records the correction. Both skills stay, on the reasoning that their rules are already established practice and their cost is a few hundred tokens, not on a measured benefit.

`code-review` was then cut from 494 to 201 words and compared with the old text and no skill. On `gemini-3.8-flash`, four cases with three repeats gave old 12/12, new 12/12, none 11/12, with the new text using 25% fewer tokens than the old. On the smaller `gemini-3.5-flash-lite`, six cases with five repeats gave old 25/30, new 25/30, none 17/30, but the equal totals hide a trade: the new text was better at not claiming an unrun failure was reproduced (5/5 against 1/5 on a held-out case) and worse at naming the caller broken by a removed guard (1/5 against 5/5). An extra sentence about tracing callers did not fix that and was left out. These are text-only checks with few repeats; they do not show how reviews with tools behave. The [spec](../scripts/fixtures/skill-eval/code-review-diet.json) reruns the current text against no skill.

The `research-depth` merge into `be-ambitious` was compared with both old skills and no skill: 72 text-only calls on `gemini-3.8-flash`, plus 72 routing calls. The merged skill met its frozen acceptance rule, scoring 60/63 judged criteria against 55/63 for whichever old skill owned each task, and routing was unchanged. The judge was the same model as the subject, so treat this as no detected regression rather than proof of improvement. The [receipt](../scripts/fixtures/skill-eval/be-ambitious-merge-summary.json) lists the limits.

## Merged skills (2026-12-28 and 2026-12-29)

Adjacent skills became modes of one callable skill. Procedures, evals, attribution, and licenses moved with them.

| Former skill | Now |
|---|---|
| `property-based-testing`, `mutation-testing`, `create-verification-skill` | `testing-audit` `property`, `mutation`, `verify` |
| `stupid-check`, `state-machine-audit`, `ontology-audit`, `design-system-audit`, `journey-audit` | `audit` `stupid`, `states`, `ontology`, `design-system`, `journey` |
| `unslop`, `natural-prose` | `prose` `edit`, `strict` |
| `juan-tone-of-voice` | `prose` `voice` |
| `deepen-task`, `reframe` | `improve` |
| former `improve` (codebase audit and plans) | `audit` engineering lens and [plans](audit/references/plans.md) |
| `prove-it` | one line in the shared `AGENTS.md`; [evidence design](testing-audit/references/evidence.md) and its evals moved to `testing-audit` |
| `theory-of-mind` | one line in the shared `AGENTS.md` |
| `research-depth` | `be-ambitious` “Commit to one idea” and “Push it” sections |
| `architect` | `improve` [interfaces](improve/references/interfaces.md) |
| `agent-defaults` | `reflect` — investigation of a current or past error first; choosing the control (design, type, check, rule, skill, memory) is the routing step |

`improve` now means the task at hand and `audit` means the whole project. The split follows use: `deepen-task` was invoked almost always mid-conversation and without an argument. `improve` is auto-routed, as `deepen-task` was. Bootstrap and Home Manager add links but do not remove old ones, so other machines keep dangling links for the former names until they are deleted; `just doctor-skills` lists them.

`inference-optimisation` moved to the `ai-inference-bench` project's `.agents/skills/` directory as a project-scoped skill, and `qlik` moved to `bf-tax-automation`'s `.pi/skills/` directory; neither is part of the shared catalog.

## Retired skills (2026-12-29)

Removed for lack of use, counted over sessions from 2026-09-29 (2,061 Pi, 20 Claude Code, 7 Codex). Restore one from Git history if the work recurs.

- `obsidian-cli`: no loads. The `obsidian` command itself is still installed.
- `web-artifacts-builder`: one load, in this repository on the day it was added.
- `why`: one load, in this repository.
- `wizard`: 11 loads, none after 2026-11-10; it became explicit-only on 2026-11-24.

## Retired skills (2026-12-18)

Removed for redundancy with the current model or a missing capability, judged on 90 days of Pi session loads:

- `adversarial-review`, `simplify-diff`, `blast-radius`: folded into `code-review`. `benchmark-checklist`: folded into [evidence design](testing-audit/references/evidence.md). Both pilots above found no advantage over the no-skill baseline; their fixtures and receipts stay as historical records.
- `systematic-debugging`: default model behavior; its one distinctive rule (test the assumption two failed fixes share) moved to the shared `AGENTS.md`.
- `rex-ladybird`: duplicated `terminal-browser`, which `AGENTS.md` already names as the interactive browser, and half its content was human keybindings that belong to the module. Ladybird is still available through `ladyctl` and the `rex-extensions` module; it just has no agent skill.
- `knap`, `defuddle`, `obsidian-headless`: their CLIs are not installed. `web-perf`: its `chrome-devtools` MCP server is no longer configured. `json-canvas`, `obsidian-markdown`, `obsidian-bases`: public format specs the model already knows, and the vault has no `.base` or `.canvas` files.

Pi’s `pi/agent/settings.json` excludes the synced docs connector, Claude browser/computer-use connectors, Google Workspace connector, Claude memory import, and morning-brief workflow. They depend on capabilities not present in the current Pi setup. Their vendor files remain available to other harnesses. It also excludes the synced research, internal-comms, teaching, artifact-theming, and Office/PDF skills (`docx`, `pdf`, `pptx`, `xlsx`): these either need a subagent or artifact capability Pi lacks, or rarely route in Pi while costing the most description budget. These exclusions are a capability and routing profile, not dynamic tool detection; revisit them if Pi gains the required integrations or the work recurs. The exclusion of the synced `web-artifacts-builder` path is retained for older hydrated checkouts; fresh hydration omits that copy, and the top-level adaptation was retired on 2026-12-29. A project can explicitly enable an exact skill path with Pi’s `+path` resource override when appropriate.

## Checks

```bash
just check-skills    # fixture tests + catalog metadata and resource checks
just doctor-skills   # also report machine-local duplicate copies and root drift
```

Both `just ci` and `just ci-public` include `check-skills`, including offline evaluator acceptance-gate tests. Python and PyYAML are provided by `nix develop .#ci`.

The checker validates metadata, duplicate names across shared/Pi roots, literal bundled resource references, and local Markdown links in locally maintained SKILL.md files. It also rejects Cursor or Codex-app skills copied into the shared catalog: those describe paths such as `~/.cursor/skills/` and products such as Codex Canvas that do not exist here, so an import makes the model route nowhere. Behavioral cases are validated structurally: `case.yaml` needs a matching name and a non-empty outcome, `prompt.md` needs an integer budget and a tool list, and every case needs at least one grader with a type, focus, and numeric weight. Synced vendor files are exempt. The checker does not execute bundled scripts, audit every reference file, verify external URLs, count prompt budget, or measure whether a model follows the skill. Synced metadata and literal resource references are checked without rewriting vendor files.

Behavioral cases live under individual skills’ `evals/` directories; they are prepared prompts and graders, not evidence of completed model evaluations. Add cases selectively for consequential workflows and routing boundaries. A `results/` directory beneath `evals/` holds run outputs and is not treated as a case. Reload the relevant harness after changing its skill catalog; in Pi use `/reload`.
