# Pi Roam parity with the Pi TUI

Pi Roam shares the TUI's instructions, skills, credentials and some model files,
but it cannot load TUI extension packages directly. The parity layer is split
between local Roam plugins under `config/pi/plugins/` and shared config files
under `pi/agent/`.

## Runtime layout

- Roam config: `~/.config/pi`
- Roam shared plugins: `~/.config/pi/plugins/` — Home Manager links every
  directory under `~/dotfiles/config/pi/plugins/` out of the checkout
- Roam default Pi data: `~/Library/Application Support/Pi/pis/default` on
  macOS, `~/.local/share/pi/pis/default` on Linux
- The default Pi's model/MCP config lives under `~/.config/pi/server/default/`
  and `~/.config/pi/mcp.json`; the dev Pi mirrors the TUI models under
  `~/.config/pi/server/dev/models.json`
- `~/.local/bin/pi-roam` on macOS is the tracked CLI launcher (`bin/pi-roam`):
  it runs the Pi Roam app's bundled runtime, else hands off to another
  `pi-roam` on PATH. On Linux the Pi Roam CLI install owns that path — a link
  into `~/.local/share/pi/install/current` — and Home Manager does not claim
  it, because a symlink there would collide at activation and the tracked
  launcher would only hand off to itself
- The worker environment has `PI_CODING_AGENT_DIR=~/dotfiles/pi/agent`

## Local plugins

| Roam plugin | Source | Purpose |
|---|---|---|
| `local.antigravity` | `config/pi/plugins/antigravity` | Antigravity CLI provider |
| `local.append-system` | `config/pi/plugins/append-system` | Adds `APPEND_SYSTEM.md` to Roam session prompts |
| `local.blended` | `config/pi/plugins/blended-providers` | Virtual pooled model with quota-aware sticky routing including the Vibe ACP candidate; `blended_status` tool |
| `local.claude-code` | `config/pi/plugins/claude-code` | Claude Code CLI provider |
| `local.context-extras` | `config/pi/plugins/context-extras` | `projection_note` working notes, manual projection fold/scope/unfold/state, and AGENTS.md duplicate removal |
| `local.git-guard` | `config/pi/plugins/git-guard` | Blocks `git commit --no-verify` and keeps editors non-interactive |
| `local.go-on` | `config/pi/plugins/go-on` | Go-on auto mode, `/go-on-mode`, `go_on` tool |
| `local.graphs` | `config/pi/plugins/graphs` | `mpl_render` matplotlib charts |
| `local.llama-servers` | `config/pi/plugins/llama-servers` | Llama.cpp router providers from `pi/agent/llama-servers.json` |
| `local.memory` | `config/pi/plugins/memory` | Memory tools, scratchpad, daily logs, qmd search, prompt context |
| `local.opendesign` | `config/pi/plugins/opendesign` | OpenDesign Router provider with live catalog discovery |
| `local.tailnet-host` | `config/pi/plugins/tailnet-host` | Tailnet Serve host plugin for Pi Roam |
| `local.todos` | `config/pi/plugins/todos` | Shared project todo tools (local filesystem, plus remote session ExecutionEnv storage) |
| `local.usage` | `config/pi/plugins/usage` | `provider_usage` quota tool backed by the vendored 0.9.0 usage fetcher (OpenDesign, Vercel, Vibe/Mistral, Antigravity, Fireworks, RouterPlus and the existing providers); `Usage` app page with provider cards and refresh, plus a chat composer footer showing the current provider's quota windows |
| `local.vibe` | `config/pi/plugins/vibe` | Mistral Vibe ACP provider |
| `local.web` | `config/pi/plugins/web` | `web_search` (including `includeContent`), `fetch_content` (HTML, raw, PDF text, images, answer, Firecrawl fallback, GitHub repo clone, GitHub issue/PR, YouTube transcripts), `get_search_content`, and `source_check` tools |
| `local.worksheets` | `projects/pi-extensions/pi-roam-worksheets` | Markdown worksheets in the repository whose saved revisions steer the session's agent |

## Shared config

Home Manager declares the shared Roam config in `home/common.nix` for every
host, matching the TUI's tracked `pi/agent/` setup:

- `~/.config/pi/AGENTS.md` mirrors `~/dotfiles/AGENTS.md`
- `~/.config/pi/mcp.json` is generated from `pi/agent/mcp.json` with absolute
  command paths (Roam does not expand `~` or environment variables)
- `~/.config/pi/skills/agy` exposes the `pi-agy` package's `agy-delegate`
  skill to Pi Roam (the TUI package loads it through its package resources)
- `~/.config/pi/server/default/models.json` and
  `~/.config/pi/server/dev/models.json` mirror `pi/agent/models.json`
- `~/.config/pi/server/default/pi.json` is tracked at
  `config/pi/server/default/pi.json`. It declares the
  `git:github.com/rcarmo/pi-roam-plugins` source and enables 32
  `rcarmo.*` plugins (all except the `rcarmo.sample` demo); the file
  applies live and the list is identical on every host
- `~/.config/pi/plugins/<name>` links each tracked plugin from
  `config/pi/plugins/<name>` out of the checkout; the external
  `pi-roam-worksheets` repo is linked as `worksheets` when present
- `pi/agent/llama-servers.json` configures local and Tailnet llama.cpp routers
- `pi/agent/blended-providers.json` configures blended pools

## Known differences from the TUI

- `cache-guard`: Roam already defaults prompt-cache warming to on and exposes
  cache retention/warm settings per provider. The TUI's warning notifications
  (model switch, thinking-level change, idle gap) are not ported because Roam
  has no corresponding user-facing hook surface.
- `pi-web-access`: `local.web` ports `web_search` (Exa/Brave/Firecrawl/DuckDuckGo,
  including `includeContent`), `fetch_content` readable/raw/answer/PDF text,
  GitHub repository shallow-clone and GitHub issue/PR extraction modes,
  `get_search_content`, `source_check`, Firecrawl page fallback, and YouTube
  caption transcripts; the remaining TUI search-provider zoo, interactive curator, and video
  visual/frame analysis are not ported.
- `pi-dynamic-footer` and `pi-tidy-tools`: TUI-only rendering features. Quota
  data is available through `/usage`, `provider_usage`, the `Usage` app, and
  the chat composer footer chip/meter; Roam draws its own transcript and
  composer, so tidy-tools styling has no equivalent.
- `pi-go-on` keyboard shortcuts and compaction-before-nudge: the manual
  `/go-on` nudge and `/go-on-mode` auto bursts are available through
  `local.go-on`; global keyboard chords and compaction hooks have no Pi Roam
  equivalent.
- `pi-context-bundle` restart/projection helpers: Roam's native context tools
  cover conversation search, read and handoff, and `local.context-extras`
  provides `projection_note`, manual `projection_fold`, `projection_unfold`,
  `projection_scope`, and `projection_state`, plus the optional approximate
  context gauge; `/handoff` maps restart-style summaries to Pi Roam's native
  context handoff, while full age/cache-gated projection, reviewed new-session
  restart and parent lookup do not map directly.
- `pi-memory` exit summaries: automatic TUI session-exit summaries are not
  available without a session-exit hook; `/memory-summary` provides a manual
  summary into today's daily log.
- `context-file-dedup`: Pi 1.12 deduplicates context files by realpath in its
  loader, so the TUI extension was removed. Roam's built-in reader only
  deduplicates folders, so `local.context-extras` keeps a request hook that
  deduplicates physically identical AGENTS.md sections by realpath and content.
- `skills-drift`: shared-root drift is checked by `just doctor-skills`
  (`scripts/check_skills.py --local`), not a runtime prompt; app-managed skills
  (`dawn`, `hex`) and local override symlinks are expected.
- `pi-todos`: local sessions retain the existing Git ignore visibility and lock behavior; remote SSH/Radius sessions use an ExecutionEnv-backed store for todo files (git-ignore warnings skipped remotely).
- MCP OAuth sign-in for `cloudflare-builds`, `motherduck` and `superlogical`
  remains user-gated.

## Git and Nix notes

- Nix flakes only see files tracked by Git. New plugin or prompt files used by
  Home Manager must be committed or staged (`git add`), not merely left
  untracked; `git add -N` makes `git stash` / rebase autostash fail with
  `Entry ... not uptodate. Cannot merge.`. Stage new files normally instead.
- `home/common.nix` declares the Roam plugin links and shared
  instructions/models/mcp/skills config for every host; host modules add only
  machine-specific config.
- Verify after changes:
  - `pi-roam plugin list`
  - `pi-roam config check`
  - `nix build --no-link .#homeConfigurations."juan@maca".activationPackage`
