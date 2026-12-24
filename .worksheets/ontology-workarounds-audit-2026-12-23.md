# Ontology workaround audit — dotfiles

- Audited: `/home/juan/dotfiles` at `9597dc2f` plus the working tree (staged Pi plugin/npm edits and the untracked `image-offload` extension/script).
- Scope: tracked first-party code in `home/`, `nixos*/`, `pi/agent/` (extensions, prompts, tracked config, npm patch sources), `config/`, `config-linux/`, `config/nushell/`, `scripts/`, `bin/`, `skills/dream/scripts/`, `justfile`, `.gitattributes`, `docs/`. Untracked `pi/agent/extensions/image-offload.ts` + `scripts/pi-image-offload.py` were read.
- Excluded: `node_modules`, `pi/agent/install` (downloaded releases), `pi/agent/sessions` and `pi/agent/git` (machine/runtime state), `skills/synced` and `skills/modern-web-guidance` (pinned vendor snapshots), `config/pi/plugins/graphs/lib/mpl` and fetcher internals (vendored payloads; only the duplicated fetcher copy is counted), `secrets/*.enc` (opaque ciphertext).
- Method (rounds, not trust):
  1. **Named-workaround sweep** over first-party source: `workaround`, `compat`, `legacy`, `fallback`, `shim`, `shadow`, `in sync`, `must match`, `sentinel`, `alias`, `normalize`, `slug`.
  2. **Structural-read of high-value seams**: settings/config filters, session tooling, skill tooling, Windows deployment, provider/quota plugins, memory identity scripts, launcher scripts.
  3. **Boundary sweep**: tests and docs that state the rule the code compensates for; git history was not swept for this audit.
- Output is an inventory of *sites*, not a bug list. Some are deliberate, asserted policies; those are marked. The word "workaround" is rarely used by the code itself; the classification is this audit's.

## The one gap underneath

The repository is a **multi-host, multi-harness deployment and agent-state layer**, but the things it deploys are not first-class objects. A "machine", "project", "session", "skill", "provider quota", "tool name", "instruction file", or "config value" is a **string, filename, path, symlink, or copied file** whose meaning is fixed separately by each consumer (Nix, Home Manager, Windows, Pi, Pi Roam, Claude Code, Codex, Vibe, Antigravity, llama.cpp, Git, Nushell, sops, memory MCP). Where two consumers disagree, code reconciles, shadows, renames, copies, renders, or syncs.

The seams below are where that reconciliation lives. Highest-cost seams: A (shared/machine-local settings in one file), C (session identity spread over path/filename/header), H (provider/model identity inferred from strings and live probes), and L (path-derived project memory identity retrofitted with a registry).

---

## A. One tracked `settings.json` is both shared repo config and per-machine mutable state

Pi writes machine-local fields through the Home Manager symlink; Git must not see them, yet the machine must keep them across every rewrite.

| Site | What the code does instead |
| --- | --- |
| `home/common.nix:171-183` | Registers clean + smudge filters for `pi/agent/settings.json`; smudge re-applies a gitignored overlay on checkout/pull/rebase. |
| `.gitattributes:19` | Marks `pi/agent/settings.json` with `filter=strip-pi-machine-config`. |
| `scripts/strip-pi-machine-config.mjs:3-11, 28-58` | Clean filter deletes `deviceId`, `lastChangelogVersion`, `defaultProvider/Model`, changelog maps and non-registry `packages` entries; comment admits it "only subtracts, it cannot put the entry back." |
| `scripts/pi-settings-merge.mjs:4-28, 38-39, 70-88` | Separate ignored `settings.local.json` overlay; merges local paths back and implements the smudge side; `--check` catches loss. |
| `home/common.nix:444-450` | Home Manager symlinks `~/.pi/agent/settings.json` to the tracked checkout file ("not a complete profile mirror"). |
| `scripts/deploy-secrets.sh:102-110` | Fallback host mirrors `settings.json` (and `auth.json`) into `~/.pi/agent` with symlink-or-copy; same cleanup caveat. |
| `justfile:263-275` | Two recipes: manual `pi-settings-merge` repair and `check-pi-settings` gate for overlay drift. |
| `pi/agent/settings.json:1-26` | The tracked file itself carries `enabledModels` (machine/provider-specific list), `lastChangelogVersion`, null default fields, and package entries. |

Deliberate and tested (`scripts/tests/pi-settings-merge.test.mjs`); the underlying issue remains one file with two owners.

## B. One instruction document has many harness filenames, and one AGENTS.md arrives through several paths

Each harness requires its own global filename; the same physical file is reachable through multiple paths and is loaded twice.

| Site | What the code does instead |
| --- | --- |
| `scripts/agent_setup.py:15-23, 31-49` | Maps one shared `AGENTS.md` onto `.codex/AGENTS.md`, `.claude/CLAUDE.md`, `.pi/agent/AGENTS.md`; checks `same_file` and warns that Codex's `AGENTS.override.md` can mask the baseline. |
| `home/common.nix:349-384` | Home Manager creates out-of-store symlinks for each harness entrypoint, including `~/.config/pi/AGENTS.md` for Pi Roam; per-skill `~/.claude/skills` links are added only when absent. |
| `docs/repository-map.md:51-56` | Documents that `AGENTS.override.md` can mask the baseline and that the settings alias is not a full profile mirror. |
| `pi/agent/extensions/context-file-dedup.ts:4-24` | Pi deduplicates by path spelling, not physical file; extension `realpathSync`s and drops identical content reached through another spelling. |
| `config/pi/plugins/context-extras/lib/dedup.ts:8-52` | Same realpath+content rule reimplemented for Pi Roam's AGENTS.md sections (explicitly "matching the TUI `context-file-dedup` extension"). |
| `config/pi/plugins/context-extras/worker.ts:1-30, 272-353` | Mounts the Roam-side dedup tool; duplicate removal is per-request, never edits the session. |

## C. Session identity lives in a filename, a header id, an absolute path, a project directory, and platform case

Pi addresses sessions differently at each layer, so the fleet sync/lineage tools reconstruct joins with symlinks, id checks, and conflict copies.

| Site | What the code does instead |
| --- | --- |
| `scripts/pi-sessions-link-legacy.py:1-18, 55-60, 76-134` | Pi 1.10 lists only flat direct children while older sessions sit under `--<cwd>--/`; script creates relative symlinks in flat root, and resolves colliding filenames by comparing header id (renames with `<timestamp>_<header-id>`). |
| `scripts/pi-sessions-lineage.py:1-17, 35-45, 68-105, 126-140` | Pi joins session tree by absolute `parentSession` paths; script recreates missing in-home parent paths as symlinks, refuses paths outside `$HOME` (e.g. macOS `/Users/...`), and only links when filename id and header id agree. |
| `scripts/pi_sessions_lib.py:52-65, 138-140, 158-178` | Hardcoded fleet `HOSTS` table (hub/ssh/rex roles + paths); `session_uuids()` reads ids from filenames because file bytes legitimately differ and macOS folds case. |
| `scripts/pi-sessions-sync.py:592-610, 700-745` | Sync pairs paths by case-folded identity on case-insensitive hosts, renames conflicting replica copies to `<file>.conflict-<host>`, keeps hub canonical; hub lock is a sidecar file. |
| `scripts/pi-sessions-status.py:49-70, 105-115` | `--verify-uuids` checks the hub is a superset id-for-id; hub ownership is decided by host label/path identity, not just the tree existing (every Linux replica has the same path). |
| `docs/pi-sessions.md:80-97, 123-126, 186-189, 338-340` | Documents the same rules: divergence copies, header-id-only duplicates, legacy symlinks, path-based lineage, case-fold pairing. |
| `pi/agent/extensions/session-rename.ts:1-8, 251-300, 309-315, 326-343, 407-415` | One conversation has three names (Pi session, Rex tab label, Rex session label); startup renames the Rex tab only if it still carries the generated `Window <id>` default. |
| `pi/agent/harness-mining/report.mjs:74-93, 624-626` | Session corpora duplicate conversations across runtime/dotfiles roots; report dedupes by header id, choosing the record with more messages. |
| `pi/agent/harness-mining/extract.mjs:338-355` | Distinct roots can share a basename, so record filenames embed the whole root path prefix. |

## D. Image bytes are inline base64 in a text transcript; a content-addressed side store and markers stand in

| Site | What the code does instead |
| --- | --- |
| `pi/agent/extensions/image-offload.ts:6-15, 36-47, 97-125, 146-170, 178-244` | Pi stores `ImageContent` as full base64 in session JSONL; extension moves bytes to `<sessions>/pi-images/<sha256>.<ext>` and leaves a text marker, rehydrating it on every LLM request (when model accepts images). Marker is a special string inside ordinary text content. |
| `scripts/pi-image-offload.py:1-16, 32-44, 99-120, 141-180, 183-230` | Offline rewriter for existing JSONL; reimplements marker regex, MIME/extension map, base64 validation and blob store; comment line 44 says "Keep these in sync" with the TS extension. |
| `justfile:282-284, 298-316` | Gate runs `scripts/pi-image-offload.test.py` beside Pi session tests; recipe documents the rewrite and live-session skip. |
| `docs/pi-sessions.md:135-160` | Size/audit policy: sessions are deliberately never compressed/pruned; image store is carried by the same sync. |

## E. Host identity is hostname/kernel + a marker file + duplicated host tables, not a machine object

| Site | What the code does instead |
| --- | --- |
| `justfile:1112-1190` | `nix-switch <profile>` treats profile keys as host keys; reads `~/.config/host-profile` marker and refuses another key; otherwise matches `uname`/WSL probe via a hardcoded profile→OS/arch table. History comment: wrong key on framearch stopped `rex.service` on 2026-12-05. |
| `scripts/nixos-switch-target.sh:1-27` | Selects NixOS target from `host:kernel_lower` string match; explicitly refuses `framearch-juan` under WSL and unknown host/kernel. |
| `flake.nix:88, 102, 354, 379`; `nixos/framearch/home-juan.nix:24-26`; `nixos/macbook-aurora/home-juan.nix:13-15` | Profiles write `~/.config/host-profile` as plain text; marker is both guard and status. |
| `home/common.nix:40-44, 352-354` | Home path/username differs by platform (`/Users/juan` on Darwin, `/home/juan` on Linux; Linux account `juan` vs remote `pi-agent`), embedded into symlink targets. |
| `config/nushell/env.nu:12-19, 91-99` | Normalizes Windows `USERPROFILE` into `HOME` before deriving paths; branches on `hostname -s == nixos-wsl` for `ATOM_DATA_ROOT` because Nu cannot read Home Manager session vars. |
| `scripts/doctor.sh:73-82, 97-198` | Suggests switch profile from `hostname -s`; checks command ownership by resolving brew symlinks to Cellar/opt formula names and comparing `~/.local/bin` names against Nix profile. |
| `scripts/pi_sessions_lib.py:52-65`; `docs/hosts.md:8-27`; `docs/pi-sessions.md:11-18`; `flake.nix` profiles | Same fleet inventory repeated in code table, hosts doc, session doc, and flake outputs; each adds its own role/transport attributes. |
| `scripts/update-secret.py:47-54` | Defines `home()` as `$HOME` first because `Path.home()` ignores it on Windows (reads `USERPROFILE`); two definitions of "home" across runtime/library. |

## F. Skills have one canonical directory but many harness discovery roots, plus pinned vendor copies

| Site | What the code does instead |
| --- | --- |
| `skills/README.md:3, 11, 15-19` | `~/.agents/skills` was briefly a single symlink into the checkout; harnesses re-seeded built-ins *through* it into Git. Now a real directory of per-skill links; native Windows sync copies the tree; synced catalogs are hydrated from a pinned commit with one promoted override. |
| `home/common.nix:355-373` | Activation hydrates skills then adds symlinks for each `skills/*/SKILL.md` into `~/.claude/skills` only when the target does not already exist (preserves harness/plugin/local entries). |
| `scripts/skill_bundle.py:16-20, 63-79, 102-120, 156-162` | Pinned catalog commit, `LOCAL_OVERRIDES` excludes promoted `web-artifacts-builder`; hydration merges only absent/identical paths and refuses foreign differing files or symlinks. |
| `scripts/check_skills.py:239-315` | Reports copies that drifted, distinguishes links from copies, treats non-symlink entries in `~/.agents/skills` as harness imports ("outside Git by design"), and accepts either immediate or resolved link target as inside catalog because the catalog may itself link out. |
| `pi/agent/extensions/skills-drift.ts:8-52` | At session start, warns about non-symlink entries in `~/.agents/skills`; the notice says harnesses installed them and they sit outside Git. |
| `scripts/sync-agent-state.ps1:1-41` | Native Windows has no symlink guarantee: copies `skills` and `extensions` into target dirs (skips when roots resolve equal). |
| `skills/README.md:7-10`; `scripts/check_skills.py:134-160` | Skill identity is directory name; duplicate names across shared/Pi roots and stale vendor copies are checked by string/filename conventions rather than an explicit ownership field. |

## G. Windows cannot represent the POSIX config as symlinks; deployment synthesizes links, junctions, copies, placeholders, and overlays

| Site | What the code does instead |
| --- | --- |
| `scripts/deploy-windows.ps1:8-11, 66-130` | Link-Config tries symlink, then directory junction, then file copy; compares file hashes so a copied file is recognized as current. |
| `scripts/deploy-windows.ps1:148-197` | Git identity `{{name}}`/`{{email}}` in `config-windows/gitconfig:2-3` are recovered from the newest `.gitconfig.dotfiles-backup-*` and substituted; if absent, the `[user]` section is removed. Starship hostname color placeholder is hard-substituted. |
| `scripts/deploy-windows.ps1:200-225` | PowerShell profile is generated as a stub that dot-sources tracked file because OneDrive redirects Documents; copy would break `$PSScriptRoot` and symlink causes sync churn. |
| `scripts/deploy-windows.ps1:337-380` | Windows Terminal settings are a tracked fragment deep-merged into live machine state (preserving keybindings/profiles), with a gitignored `windows-terminal/settings.local.json` overlay; profile order is matched by `name`; `$dotfilesOrder` is deployment metadata stripped before writing. |
| `scripts/deploy-windows.ps1:436-466` | `llama-models.ini` is preprocessed with fake mustache `{{#if (eq os "linux")}}` blocks and `{{ models_base_path }}` replaced by Windows HF cache path. |
| `scripts/sync-agent-state.ps1:8-41` | Copies skills/extensions; resolves source and target paths before copy to avoid copying a symlink onto itself. |
| `config/nushell/env.nu:12-19`; `scripts/update-secret.py:47-54` | Platform identity normalized at each boundary (`USERPROFILE`→`HOME`, `$HOME` vs library home). |
| `docs/hosts.md:112-133` | Documents symlink→junction→copy, generated stubs, overlay settings, lack of symlink privilege, and differing shell defaults per entry point. |

## H. Provider, model, and quota identity are inferred from strings, aliases, and live catalogs; alias maps are duplicated

| Site | What the code does instead |
| --- | --- |
| `config/pi/plugins/usage/usage-footer.tsx:14-58` | Matches current provider's usage row by lowercasing/stripping punctuation from label/name, then a hardcoded substring alias chain (`opencode`→`opencode-go`, `claude`\|`anthropic`→`claude`, …). Two names can collide after `norm`. |
| `config/pi/plugins/usage/worker.ts:23-55, 95-112` | Tool doc promises alias inputs; `EXTRA_PROVIDERS`/`EXTRA_ALIASES` map `vercel`→`vercel-ai-gateway`, and unknown provider falls through to the vendored fetcher's `detectProvider`. |
| `config/pi/plugins/usage/lib/quota.ts:28-60` | Normalizes key to lowercase and special-cases `vercel`/`opendesign`/`vibe`; Vibe quota falls back to Mistral quota. |
| `config/pi/plugins/usage/lib/fetcher/lib/provider/dispatch.js:17-52` | Vendored `PROVIDER_MAP` with ~30 aliases (`anthropic`→`claude`, `openai-codex`→`codex`, `supergrok`→`grok`, …); `detectProvider` trims/lowercases, with an unnormalized-key fallback. |
| `config/pi/plugins/usage/lib/fetcher/` vs `config/pi/plugins/blended-providers/lib/fetcher/` | Two identical tracked copies of the whole fetcher tree, each plugin carrying its own alias/provider map. |
| `config/pi/plugins/usage/lib/windows.ts:75-105` | Infers quota-window cycle length from human window labels (`"vibe"`/`"month"`/`"week"`/`"24h"`, …); explicit adapter `cycleMs` wins if present. |
| `config/pi/plugins/antigravity/lib/provider-models.ts:150-169, 216-239` | Converts vendor CLI/model ids into Pi ids by slugifying; notes distinct slugs can collide (`a.b` vs `a-b`), first-seen wins; groups effort tiers into one family entry with `--effort`. |
| `config/pi/plugins/antigravity/lib/inspect.ts:18-27, 60-107` | Alias matching is structural token containment, never literal model names; tierless families keep only one canonical alias (`medium`, `high`, … preference); catalog is per-workspace because `agy models` answers per directory. |
| `config/pi/plugins/antigravity/lib/args.ts:31-66, 82-90` | Default alias (`flash-medium`), legacy tier fallback, "no id is ever invented" error; stale catalog means alias fails rather than guessing. |
| `config/pi/plugins/antigravity/lib/doctor.ts:198-201` | Builds tier slugs by lowercasing + slugifying and stores both raw and slugified targets. |
| `config/pi/plugins/claude-code/lib/model-catalog.ts:20-110, 157-193` | Static fallback catalog + alias table; strips `[1m]` suffix for canonical id; `canonicalRoute()` resolves aliases; unknown models assume adaptive thinking = true; built-in Anthropic metadata overlaid onto discovered names. |
| `config/pi/plugins/claude-code/lib/provider.ts:71-101` | `claude-code-<profile>` provider id derived from profile name; subscription status reported as OAuth-shaped auth because Pi UI expects that shape. |
| `config/pi/plugins/vibe/lib/provider-models.ts:31-49` | Deliberately no static model catalog because Vibe renames/retires aliases between releases; only live ACP discovery (and Pi's cache) may name a model. |
| `config/pi/plugins/vibe/lib/provider-session.ts:42-57` | Persisted bridge state carries `sessionId`, `cwd`, `bridgeKey`, `launchKey` plus sync fingerprints, reconstructing conversation continuity separately from Pi's session. |
| `config/pi/plugins/llama-servers/lib/models.ts:18-50` | Derives context window and chat/embedding status from `status.args`, `meta.n_ctx`, tags, output modalities; default 128000 when all absent. |
| `config/pi/plugins/blended-providers/config.ts:7-13, 70-75`; `worker.ts:139-151`; `lib/policy.ts:34-37` | Candidate identity is `${provider}\0${model}`; pool config can set `quotaProvider` separate from the serving provider; `quotaMeter()` borrows another provider's quota; sticky choice keyed by candidateKey. |
| `config/pi/plugins/blended-providers/worker.ts:45-70` | Auth lookup tries env vars then `auth.json`, mapping provider name to key with two different key-name rules. |

## I. Tool names and schemas are projected into a different namespace with lossy sanitization

| Site | What the code does instead |
| --- | --- |
| `config/pi/plugins/antigravity/lib/provider-tools.ts:1-16, 57-127, 161-215` | Pi tool names sanitized into MCP-safe `[a-zA-Z0-9_-]{1,64}`; names colliding with bridge built-ins get `name_pi`/`name_pi2`; duplicate sanitized names first-seen wins; JSON schemas flattened (`allOf` merged, `oneOf` of object schemas collapsed, unserializable dropped). |
| `config/pi/plugins/antigravity/lib/provider-mcp-config.ts:82-112` | Per-process bridge/lean homes encode owner pid in directory names; stale cleanup parses pid from `bridge-<pid>` prefix and regex `lean-<6 alnum>`. |
| `pi/agent/mcp.json:3-8, 25-34` | MCP servers carry per-tool `toolExposure` mappings to `codemode` (`workers_builds_get_build_logs`, Colab tools); this is a config-level rename/route around the flattened tool namespace. |
| `home/common.nix:379-407` | Pi Roam reads `~/.config/pi/mcp.json`, which does not expand `~`/variables; Home Manager renders it from the one tracked TUI `mcp.json` via string replacement of `~/.local/bin/`. |
| `config/llama.cpp/sync-mcp-configs.py:115-139` | Canonical `mcp-servers.json` is emitted as a JSON-encoded string inside Web UI settings (llama.cpp stores MCP servers as a string) and separately as a reduced generic URL config; UI-only fields dropped for the generic client. |
| Scratchpad note, 2026-12-23 | A 53-character MCP tool name exceeded the 50-char identifier limit and caused every Claude-provider turn to fail; the `toolExposure` mapping avoids exposing it. This audit cites the mapping, not a runtime retest of that limit. |

## J. One command/module name has several physical providers; wrappers resolve identity at runtime

| Site | What the code does instead |
| --- | --- |
| `pi/agent/extensions/pi-resolve-hook.mjs:42-73` | Installs a module-resolution hook mapping `@earendil-works/pi-ai`, `/compat` and `pi-tui` import specifiers to dist files found by searching Pi's package roots; works around package `exports`/flat-install layout. |
| `bin/pi:1-82` | Resolves its own symlink chain (max 40), finds the managed release from `install/current-version`, falls back to another `pi` on `PATH` when no release exists, sets `PI_CODING_AGENT_DIR` only if unset, prepends a managed Node. |
| `bin/qmd:1-25` | Launcher points at Node CLI entry instead of package-manager Bun shim because Nix Bun cannot load host-built native addons; keeps upstream launcher intact. |
| `bin/codex-rex:1-25` | Injects `--no-daemon` into Codex args only when `REX_BLOCK` is set, because Rexume identifies panes by foreground process and Codex's shared daemon breaks that association. |
| `bin/patch-tidy-pi-fff:1-20` | Rewrites installed `@mobrienv/pi-tidy-tools` files to accept a symlinked npm root and lockfile v3 workspace-relative package paths; checks for already-patched markers by grep. |
| `scripts/doctor.sh:97-198` | Detects PATH shadowing: Homebrew formula symlinks resolved into Cellar/opt, `~/.local/bin` entries compared with Nix-provided command names; reports winner. |
| `config/nushell/config.nu:243-257`; `env.nu:40-86` | Re-prepends owned/unix entrypoints and Nix profile bins ahead of generated fallbacks; macOS orders Home Manager, nix-darwin, legacy installer, Homebrew in a bespoke sequence. |
| `scripts/agent_setup.py:15-23` | The agent entrypoint set itself is a fixed mapping of source files to harness-specific paths (see B). |

## K. File-system ownership and atomicity are reconstructed with sidecar locks, claims, and stale TTLs

| Site | What the code does instead |
| --- | --- |
| `config/pi/plugins/todos/store.ts:50-68, 417-487, 507-516` | Todos are Markdown files named `<8hex>.md`; id normalization accepts `TODO-`/`#` forms; ownership is an in-band `assigned_to_session` field, while concurrency is a sidecar `<id>.lock` file with pid/session/token, 30-minute TTL, and rename-before-unlink stale steal. |
| `config/pi/plugins/todos/lib/remote-store.ts:86-116` | Remote implementation re-derives locking using a lock *directory* with `owner.json`, same TTL and force rules, because remote file env has no native atomic open semantics it can rely on uniformly. |
| `config/pi/plugins/todos/worker.ts:39-65, 109-145` | `claim`/`release` are explicit tool actions over the same assignment field; session id (`api.conversationId`) is the owner identity. |
| `scripts/pi-sessions-sync.py:295-375, 502-575` | Fleet sync uses a sibling `.pi-sessions-sync.lock` with stale PID/host info, `--lock-timeout` and `--break-lock`, the same "lock as file convention" pattern. |

## L. Project memory identity was path-derived; a stable identity registry, migration, drift check, and generated wiki retrofit it

| Site | What the code does instead |
| --- | --- |
| `skills/dream/scripts/memory-wiki.py:1-17, 97-141, 144-151, 173-191` | Wiki was a third hand-written copy of memory (three writers, drift); now generated from project scopes. `legacy_views()` reproduces the old path-derived scope key (`label-sha12`) to suppress retired views when an explicit registry maps a checkout; colliding project labels fall back to full scope key; notes merge legacy views. |
| `skills/dream/scripts/memory-identity-drift.py:1-14, 55-63, 85-130` | Migration keeps old path-derived scopes because deletion is not migration; old live sessions keep writing there. Script compares entry markers (not bodies) and reports missing/diverged legacy entries for manual reconciliation. |
| `skills/dream/scripts/memory-migrate-identities.py:1-10, 34-42, 77-125, 130-150` | Builds additive migration from tarball snapshots; rejects conflicting versions of an entry/heading/task across scopes; adds `<!-- source-scope: ... -->` provenance headers; omits legacy INDEX views from canonical claims; writes `project-identities.json`. |
| `skills/dream/scripts/memory-mcp.py:91-98` | Memory MCP normalizes every exposed filename to POSIX because Windows backslash vs Unix slash would make one file look like two across synced hosts. |
| `pi/agent/npm/patches/pi-memory+0.4.2.patch:8-35, 61-76` | Local patch changes pi-memory from one global tree to per-Git-repository scopes, adds optional `project-identities.json` registry (stable project ID independent of path/remote), and documents that existing global files are not copied automatically. |
| `pi/agent/npm/README.md:1-40, 60-90` | Patch is re-applied after npm updates; git-sourced package patches live as `.patch` records because a committed clone edit would be reset on pin bump. |
| `skills/dream/scripts/memory-sync.sh`; `memory-import-machine.sh` | Git is transport; merge driver resolves INDEX conflicts; import script handles divergent existing machine memory explicitly rather than last-writer-wins. |

## M. Commands and prose arrive as untyped text; policy and structure are recovered by regex or model extraction

| Site | What the code does instead |
| --- | --- |
| `pi/agent/extensions/git-interceptor.ts:4-41` | Blocks `--no-verify` commits and prefixes `GIT_EDITOR`/`GIT_MERGE_AUTOEDIT` env by regex over the shell command string; comment admits it is "without pretending to be a shell parser". |
| `pi/agent/extensions/answer.ts:1-36, 91-97, 143-148, 284` | Questions are extracted from assistant prose as structured JSON by an LLM, then `parseJsonWithRepair`; chooses an extraction model via quota resolver with a static preference list; falls back across models. |
| `pi/agent/extensions/session-rename.ts:44-48, 119-230` | Manual/auto session names generated by an LLM with static `RENAME_MODEL_CANDIDATES` and a deterministic first-message-word fallback; name is max 60 chars, lowercase hyphenated. |

---

## What the repository's own gates pin

- **Pinned:** settings overlay merge/check (`just check-pi-settings`), skill metadata/duplicate/reference checks (`just check-skills`), session link/lineage/sync fixtures (`just check-pi-sessions`), image-offload test script (`justfile:282-284`), Windows deploy tests (`scripts/tests/windows-*.test.*`). Provider plugin tests exist in the npm workspace but were not rerun by this audit.
- **Deliberately unpinned/labeled risk:** the alias chain in `usage-footer.tsx` has no single shared identity source with the fetcher's `PROVIDER_MAP`; checks only exercise fixture providers. Host marker writes in `flake.nix` are separate literals from the `justfile` profile/platform table. Duplicate `usage/lib/fetcher` vs `blended-providers/lib/fetcher` will drift if one plugin is updated independently.

## Priority (smallest fix that removes a wrong answer)

1. **A:** keep the clean/smudge overlay (it works), but document/test the exact invariant the clean filter can subtract; short of upstream modeling machine-local fields separately, the overlay stays necessary.
2. **H:** unify provider alias maps into one registry module consumed by footer, worker, quota adapters and both plugin copies (or install one shared package); make window cycle an explicit adapter field instead of label inference where known.
3. **C:** make session header id the documented join key everywhere; treat filename/path payloads as hints. The existing `--verify-uuids` is the right shape; extend it to lineage checks rather than adding more path symlink repair.
4. **L:** keep the registry explicit; add a check that every active checkout is either unmapped (path scope) or maps to a canonical scope with no un-migrated legacy scope carrying unique entries (already partially in drift check).
5. **F/G/I:** treat link-vs-copy and name-projection tables as generated data where possible; keep current runtime fallbacks since Windows/POSIX constraints are real.

## Limits

- Did not run Git history archaeology, provider network probes, or the full `just ci`; inventory is static-read plus targeted existing code/tests.
- `scripts/pi-sessions-sync.py` lock helper behavior was skimmed for patterns, not exhaustively audited; line ranges cover the helper definitions and CLI flags.
- Untracked `image-offload` changes are new and may still be in flight; audit covers their current working-tree source.
- Vendored/fetched trees (`config/pi/plugins/*/lib/mpl`, full `lib/fetcher`, `skills/synced`, install/git clones) were excluded as third-party or machine state.
