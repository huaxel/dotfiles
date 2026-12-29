# Repository map

This repository is a personal, multi-platform dotfiles and agent-tool workspace.
Keep deployment paths stable; organize new material under the matching area below.

## Deployment and machine configuration

- `flake.nix`, `flake.lock`, `home/`, and `nix.conf` — Home Manager profiles
  and Unix user configuration.
- `scripts/deploy-windows.ps1` — native Windows configuration links and
  generated files; Scoop remains the package manager. Windows Terminal
  settings and the PowerShell profiles are merged/generated rather than
  linked so machine-local state is never overwritten.
- `scripts/deploy-secrets.*` — platform-specific sops/age secret materialization.
- `nixos/winx/` — the system modules for `nixosConfigurations.winx`.
  The flake pins the WSL module and integrates `home/winx.nix`.
  See [Hosts](hosts.md) for builds, switches, and rollback.
- `darwin/` — nix-darwin system modules for `darwinConfigurations.maca`
  (macOS defaults, launchd, Homebrew casks/MAS, integrated Home Manager). See
  [Darwin Nix goal](darwin-nix-goal.md).
- `config/` — shared Unix application configuration deployed to `~/.config`
  (includes `config/nushell/` — env.nu/config.nu/login.nu for the Nushell
  shell, managed with `just nushell-setup` / `just nu-health`).
  Exception: `config/ci/` is repo-consumed tooling (runner setup + workflow
  template invoked by justfile), not a deployed `~/.config/ci`.
- `config-linux/` — Linux-only Wayland, launcher, inference, and XKB configuration.
- `config-macos/` — macOS-only configuration (Rex, OmniWM, the Alfred
  workflow snapshot under `alfred/`, and Switchblade proto packs under
  `switchblade/`).
- Windows roots (`powershell/`, `windows-terminal/`, `autohotkey/`,
  `flow-launcher/`, `config-windows/`) — Windows-specific application files,
  including the LeopardWM scrolling-tiler profile.
- `config-windows/gitconfig` — Windows Git settings and identity placeholders,
  rendered by `scripts/deploy-windows.ps1`. Unix Git settings live in
  `home/common.nix`.
- Root dotfiles (`ssh_config`) — sources consumed by Home Manager and Windows
  deployment.
- `secrets/` — encrypted inputs only; plaintext and decrypted files stay local.

## Executables and maintenance

- `bootstrap.sh`, `bootstrap.ps1` — first-machine setup.
- `bin/` — small user-facing helper commands that can be installed on `PATH`.
- `scripts/` — workstation backup/restore and platform integration scripts
  (includes `setup-nushell.sh` and `nu-health.sh` for Nushell integration
  generation and health checks). Homelab deployment assets live in the private
  `~/projects/homelab` repository.
- `etc/` — system-level files that are installed explicitly, not by Home Manager.
- `justfile` — local CI, testing, and maintenance entry points.

## Agent tooling and packages

- `AGENTS.md` — shared cross-agent defaults. Home Manager links it to
  `~/.codex/AGENTS.md`, `~/.claude/CLAUDE.md`, and `~/.pi/agent/AGENTS.md`;
  Pi's canonical `pi/agent/AGENTS.md` also points here. Pi-specific additions
  stay in `pi/agent/APPEND_SYSTEM.md`, also linked into the fallback profile.
  Project-local instructions still apply. Nondefault Codex/Claude config roots
  remain unmanaged; Codex's global `AGENTS.override.md` can mask the baseline.
- `bin/pi` — tracked Unix entrypoint, deployed as `~/.local/bin/pi`. It selects
  `pi/agent/` when `PI_CODING_AGENT_DIR` is unset, including reset environments,
  while preserving explicit profile/session overrides. It uses the existing
  managed release selected by `pi/agent/install/current-version`; neither
  generated `pi/agent/bin/pi` nor downloaded release files are patched. Node
  comes from the existing installer runtime or PATH, without a new
  installation. Nushell restores the owned entrypoint ahead of generated ones.
  Native Windows retains its generated `.cmd` launcher.

- `scripts/agent_setup.py` — `just doctor-agents` checks the local links without
  inference or writes. `python3 scripts/agent_setup.py apply` applies only those
  five entrypoints, retaining replaced files/symlinks under
  `~/.local/state/dotfiles/agent-backups/`. It refuses directory collisions;
  this is a targeted local rollout, not a Home Manager profile activation.
  Normal declarative deployment is `just nix-switch <profile>`; use a fresh
  shell afterward so the new PATH is selected. `just check-agents` runs isolated
  fixtures in CI without changing the real home or starting an agent.
- `pi/agent/` — tracked Pi configuration, extensions, skills, and package sources.
  The tracked `settings.json` is the source of truth. Home Manager also links it
  into `~/.pi/agent/settings.json` for clients bypassing the owned launcher;
  this alias alone is not a complete profile mirror. SDK callers bypassing the
  launcher must select the canonical agent directory themselves. The Windows
  deployment script handles native Windows state. Machine-local fields (`lastChangelogVersion`, `defaultProvider`, `defaultModel`) are
  stripped on commit by the `strip-pi-machine-config` git clean filter
  (`.gitattributes`), so pi writing them back through the symlink does not
  create git noise; local-path `packages` entries and `acp.agents` live in the
  gitignored `pi/agent/settings.local.json`. The same filter's smudge side
  re-applies that overlay whenever git rewrites the file (checkout, pull,
  rebase, stash apply), and `just pi-settings-merge` repairs it by hand;
  `just check-pi-settings` is the gate that catches drift.
  The same compat-symlink pattern is used for `auth.json`
  (ad-hoc after `/login`, since auth is gitignored per-machine).
- Pi package sources live in `~/projects/pi-extensions/` (one repository per
  package). The runtime consumes them from npm or pinned Git sources; tree-local
  extensions live in `pi/agent/extensions/`. The private `pi-context-bundle` Git
  pin owns compaction, recall, and `/restart`. Hosts need non-interactive GitHub
  SSH access to fetch it. Standalone VCC and Transparent Compact are not loaded.
  Restart code and tests live in the bundle repository. Request projection is
  not loaded by default; `pi-context-projection` is a separate opt-in package.
- `skills/` — reusable skills shared by agents and projects. See
  [`skills/README.md`](../skills/README.md) for ownership, harness selection,
  and catalog verification.

## Documentation and investigations

- `README.md` — installation, workstation bootstrap, backup/restore, and secrets guide.
- Homelab operations and machine inventory — private `huaxel/homelab` repository.
- `docs/` — host inventory, migration runbooks, browser handoff, the
  [Darwin Nix goal](darwin-nix-goal.md) backlog, and
  [`pi-sessions.md`](pi-sessions.md) (the canonical Pi session tree across machines).

## Local-only directories

These are machine state, not portable configuration. Do not clean them with a
repository-wide delete unless you have reviewed their contents first:

- `node_modules/` — npm workspace install.
- `pi/agent/` runtime caches and sessions — generated by Pi.
- `prime-agent` (external, at `$HOME/prime-agent`) — runtime agent tooling; not in this repo.
- `.worksheets/.history/` — local worksheet event log. Visible Markdown
  worksheets may be tracked.

## Cleanup rules

1. Prefer deleting stale backups and generated files over moving deployment
   sources.
2. Before moving a file, update the relevant Home Manager module or deployment
   script, README links, and any package manifests that reference it.
3. Keep machine-specific values in the host module or decrypted
   `~/.config/environment.d/99-environment.conf`.
4. Keep secrets encrypted in git and never add plaintext credentials.
