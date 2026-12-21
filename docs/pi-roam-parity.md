# Pi Roam parity with the Pi TUI

Pi Roam shares the TUI's instructions, skills, credentials and some model files,
but it cannot load TUI extension packages directly. The parity layer is split
between local Roam plugins under `config/pi/plugins/`, shared prompt templates
under `pi/agent/prompts/`, and shared config files under `pi/agent/`.

## Runtime layout

- Roam config: `~/.config/pi`
- Roam shared plugins: `~/.config/pi/plugins/` (symlinks or Home Manager links
  to `~/dotfiles/config/pi/plugins/`)
- Roam default Pi data: `~/.local/share/pi/pis/default`
- The default Pi's model/MCP config lives under `~/.config/pi/server/default/`
  and `~/.config/pi/mcp.json`
- The worker environment has `PI_CODING_AGENT_DIR=/home/juan/dotfiles/pi/agent`

## Local plugins

| Roam plugin | Source | Purpose |
|---|---|---|
| `local.antigravity` | `config/pi/plugins/antigravity` | Antigravity CLI provider |
| `local.append-system` | `config/pi/plugins/append-system` | Adds `APPEND_SYSTEM.md` to Roam session prompts |
| `local.blended` | `config/pi/plugins/blended-providers` | Virtual pooled model with quota-aware sticky routing including the Vibe ACP candidate |
| `local.claude-code` | `config/pi/plugins/claude-code` | Claude Code CLI provider |
| `local.context-extras` | `config/pi/plugins/context-extras` | `pin` constraints, `projection_note` working notes, manual projection fold/scope/unfold/state, and AGENTS.md duplicate removal |
| `local.git-guard` | `config/pi/plugins/git-guard` | Blocks `git commit --no-verify` and keeps editors non-interactive |
| `local.go-on` | `config/pi/plugins/go-on` | Go-on auto mode, `/go-on-mode`, `go_on` tool |
| `local.graphs` | `config/pi/plugins/graphs` | `mpl_render` matplotlib charts |
| `local.llama-servers` | `config/pi/plugins/llama-servers` | Llama.cpp router providers from `pi/agent/llama-servers.json` |
| `local.memory` | `config/pi/plugins/memory` | Memory tools, scratchpad, daily logs, qmd search, prompt context |
| `local.opendesign` | `config/pi/plugins/opendesign` | OpenDesign Router provider with live catalog discovery |
| `local.skills-drift` | `config/pi/plugins/skills-drift` | Prompt notice when non-symlink entries appear in `~/.agents/skills` |
| `local.tailnet-host` | `config/pi/plugins/tailnet-host` | Tailnet Serve host plugin for Pi Roam |
| `local.todos` | `config/pi/plugins/todos` | Shared project todo tools |
| `local.usage` | `config/pi/plugins/usage` | `provider_usage` quota tool with vendored usage fetcher plus Vercel, OpenDesign and Vibe quota adapters |
| `local.vibe` | `config/pi/plugins/vibe` | Mistral Vibe ACP provider |
| `local.web` | `config/pi/plugins/web` | `web_search` and `fetch_content` tools |

## Shared config and prompt templates

- `~/.config/pi/AGENTS.md` mirrors `~/dotfiles/AGENTS.md`
- `~/.config/pi/mcp.json` is generated from `pi/agent/mcp.json` with absolute
  command paths (Roam does not expand `~` or environment variables)
- `~/.config/pi/skills/agy` exposes the `pi-agy` package's `agy-delegate`
  skill to Pi Roam (the TUI package loads it through its package resources)
- `~/.config/pi/server/default/models.json` holds Roam's provider overrides;
  framearch models come from `local.llama-servers`
- `pi/agent/llama-servers.json` configures local and Tailnet llama.cpp routers
- `pi/agent/blended-providers.json` configures blended pools
- `pi/agent/prompts/go-on.md` provides `/go-on` using the exact `pi-go-on`
  continuation prompt
- `pi/agent/prompts/go-on-mode.md` provides `/go-on-mode [on|off]`, backed by
  `local.go-on`
- `pi/agent/prompts/usage.md` provides `/usage [provider]`, which asks the agent
  to call `provider_usage`

## Known differences from the TUI

- `cache-guard`: Roam already defaults prompt-cache warming to on and exposes
  cache retention/warm settings per provider. The TUI's warning notifications
  (model switch, thinking-level change, idle gap) are not ported because Roam
  has no corresponding user-facing hook surface.
- `pi-dynamic-footer` and `pi-tidy-tools`: TUI-only rendering features. Quota
  data is available through `/usage` and `provider_usage`; Roam draws its own
  transcript and composer.
- `pi-go-on` keyboard shortcuts and compaction-before-nudge: the manual
  `/go-on` nudge and `/go-on-mode` auto bursts are available through
  `local.go-on`; global keyboard chords and compaction hooks have no Pi Roam
  equivalent.
- `pi-context-bundle` restart/projection helpers: Roam's native context tools
  cover conversation search, read and handoff, and `local.context-extras`
  provides `pin`, `projection_note`, and manual `projection_fold`,
  `projection_unfold`, `projection_scope`, and `projection_state`; full age/
  cache-gated projection, gauge, restart and parent-lookup flows do not map
  directly.
- `pi-memory` exit summaries: depend on TUI session-exit hooks.
- `context-file-dedup`: ported in `local.context-extras` with a request hook
  that deduplicates physically identical AGENTS.md sections by realpath and
  content (Roam's built-in reader only deduplicates folders).
- `pi-todos`: operations use the Pi server machine's filesystem; remote
  SSH/Radius session todo storage needs an environment-aware version later.
- MCP OAuth sign-in for `cloudflare-builds`, `motherduck` and `superlogical`
  remains user-gated.

## Git and Nix notes

- Nix flakes only see files tracked by Git. New plugin or prompt files used by
  Home Manager must be committed or staged (`git add`), not merely left
  untracked; `git add -N` makes `git stash` / rebase autostash fail with
  `Entry ... not uptodate. Cannot merge.`. Stage new files normally instead.
- `home/framearch.nix` declares the Roam plugin links. `home/common.nix`
  declares the shared Roam instructions/models/mcp config and prompt templates.
- Verify after changes:
  - `pi-roam plugin list`
  - `pi-roam config check`
  - `nix build --no-link .#homeConfigurations."juan@framearch".activationPackage`
