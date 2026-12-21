# Goal: move the Mac as far into Darwin Nix as possible

Working goal, not a one-time migration. Each increment either moves a piece of
the Mac from Homebrew/manual scripts into Nix, or removes an upstream blocker so
the next piece can move. Update the tables below whenever something lands or a
gap is confirmed; do not let this doc describe an older machine than the one we
actually run.

Related: [Nix/Home Manager migration](nix-migration.md) (how the current setup
works), [Hosts](hosts.md), [Repository map](repository-map.md).

## North star

On `macbook` (`juan@macbook`, aarch64-darwin):

- `nix-darwin` owns the system layer: macOS defaults, launchd/system services,
  `/etc/nix/nix.conf`, users, and declarative Homebrew/MAS state.
- Home Manager (already the owner of `~/.config` and the CLI toolchain) owns the
  user environment; Nix owns every CLI tool and every `.app` it can legitimately
  own.
- Homebrew shrinks to what genuinely cannot be owned by Nix: installer casks
  that write to `/Library` / kexts / system extensions, App Store receipts, and
  self-updaters whose code identity must stay stable.
- `macos/defaults.sh` and most of `bootstrap.sh` become thin or disappear.

## Invariants (do not regress)

- One owner per command. A brew formula and a Nix package for the same binary
  is a duplicate, not a fallback: in an interactive zsh `/opt/homebrew/bin`
  precedes `~/.nix-profile/bin`, so the brew copy silently wins. Enforced by
  `just check-macos` and `just doctor`.
- `bootstrap.sh` still works from a bare Mac. Homebrew is installed only for
  GUI casks; the bootstrap installs Nix and fetches `git`/`age`/`sops`/`just`/
  `mas` as ephemeral Nix tools (the `SKIP_NIX_HOME` opt-out falls back to brew
  for those tools).
- Moving a casks `.app` must not reset its macOS TCC grants (Accessibility,
  Screen Recording). Do not nix-own an app that has to be patched/re-signed
  unless we also solve stable code identity.
- Machine-local state stays local: OAuth, caches, application databases.

## Working copies

Upstream checkouts live in `~/projects/oss-repos/` (full clones unless noted):
`nix-darwin`, `home-manager`, `nix`, `nix-homebrew`, and `nixpkgs` (blobless,
shallow `--depth=1` clone; deepen with `git fetch --unshallow --filter=blob:none`
when history is needed).

## Status snapshot (2026-12-21)

| Layer | Current owner | Remaining outside Nix |
|---|---|---|
| User config / CLI | Home Manager (`home/common.nix`, `home/darwin-packages.nix`) | 0 brew formulae, 3 `mas` apps |
| System layer | **active** on macbook (`system-3`, `/run/current-system`); `darwinConfigurations.macbook` owns defaults, declarative Homebrew/MAS, launchd, and integrated Home Manager (`useUserPackages = false`) | bootstrap now calls `just darwin-switch` on macbook; `macos/defaults.sh` remains only as SKIP_NIX_HOME / failed-switch fallback |
| GUI apps | Homebrew casks (~35) + 2 Nix-owned (`iina`, `localsend`) | installer casks, MAS apps, self-updaters, slow nixpkgs tracking |
| Nix daemon / bootstrap | scripted installer in `bootstrap.sh`; bootstrap tools fetched as ephemeral Nix builds; manual `nix.conf` copy; `nix.enable = false` keeps nix-darwin away from the existing daemon | no brew formulae; `mas` apps still App Store receipts |

## Workstreams

Status: `next` (do now), `verify` (looks already migratable), `upstream`
(needs a contribution), `blocked` (upstream dependency), `local` (repo work),
`done`.

### W1 — System layer: adopt nix-darwin

Add `nix-darwin` to `flake.nix` as a `darwinConfigurations.macbook` (or a home
module where possible), then port `macos/defaults.sh` key by key. Contribute
missing coverage upstream to nix-darwin instead of keeping local `activation`
shell for default-shaped settings.

| Item | Status | Notes |
|---|---|---|
| Add `nix-darwin` input + `darwinConfigurations.macbook` | done | Locked at `b5cf18e` (nix-darwin 27.05); evaluates and builds the closure on aarch64-darwin. Exposed as `checks.aarch64-darwin.macbook-system` so `just ci` builds it on the Mac |
| Activate `darwinConfigurations.macbook` with `darwin-rebuild` | done | Activated on macbook: `system-3` at `/run/current-system`; `~/.nix-profile` and gpg-agent/sops-nix/OmniWM LaunchAgents verified. Use `just darwin-build` / `just darwin-switch` |
| Port `macos/defaults.sh` into `system.defaults` | done | `darwin/macbook.nix`: dedicated options, `CustomUserPreferences` for accent/highlight/TextEdit, `postActivation` for chflags + Finder/SystemUIServer restart |
| Retire `macos/defaults.sh` and drop `SKIP_MACOS_DEFAULTS` path | next | `bootstrap.sh` now calls `just darwin-switch` on macbook and skips `defaults.sh` when it succeeded; the script stays only for `SKIP_NIX_HOME=1` / failed-switch fallback. Delete after a fresh-Mac bootstrap run |
| `nix.settings` owns `/etc/nix/nix.conf` | blocked | Requires `nix.enable = true`, which replaces the scripted-installer Nix and daemon; keep off until that move is intended |
| Upstream missing `system.defaults` keys / gaps | upstream | See verified gap list below |
| Declarative App Store apps (`mas`) | upstream | `homebrew.masApps` is the only current path; `mas` CLI itself now comes from Nix during bootstrap |
| Declarative Homebrew taps/casks | done | `darwin/macbook.nix` enables nix-darwin `homebrew` with the same 5 taps, 34 casks, and 3 `masApps` as `config/Brewfile`; activation applies it on first `darwin-rebuild switch` (Brewfile stays the bootstrap source until the script is retired); `just check-macos` enforces taps/casks/masApps parity between the two |

Verified `macos/defaults.sh` diff against nix-darwin `b5cf18e` (2026-12-21):

- **Covered by dedicated options, no upstream work:** `NSGlobalDomain`
  interface style, key repeat, press-and-hold, keyboard UI mode, automatic
  substitutions, save/print panels, resize/animation, table size,
  `com.apple.mouse.tapBehavior`, `com.apple.springing.enabled`; Finder
  `AppleShowAllFiles`/`Extensions`, path/status bar, view style, search scope,
  folders-first, `_FXShowPosixPathInTitle`, extension warning, window target;
  desktopservices both `DSDontWrite*Stores`; `screencapture`
  location/type/disable-shadow; all dock keys; screensaver ask-for-password;
  trackpad `Clicking`/`TrackpadThreeFingerDrag` (nix-darwin writes both the
  AppleMultitouch and Bluetooth trackpad domains).
- **No dedicated option, expressible via `CustomUserPreferences`:**
  `NSGlobalDomain.AppleAccentColor`, `NSGlobalDomain.AppleHighlightColor`,
  `com.apple.TextEdit.{RichText,PlainTextEncoding,PlainTextEncodingForWrite}`.
- **Genuine upstream gaps:**
  - `NSGlobalDomain` has no `AppleAccentColor` / `AppleHighlightColor` options —
    small nix-darwin PR (add dedicated options instead of forcing
    `CustomUserPreferences`). Drafted locally on branch
    `add-accent-highlight-options` in `~/projects/oss-repos/nix-darwin`,
    opened as [nix-darwin#1962](https://github.com/nix-darwin/nix-darwin/pull/1962):
    new options + test case; `nix build
    .#checks.aarch64-darwin.system-defaults-write` and `nix-fmt` pass.
  - No `TextEdit` defaults module — drafted on branch `add-textedit-defaults` in
    `~/projects/oss-repos/nix-darwin-textedit`, opened as
    [nix-darwin#1963](https://github.com/nix-darwin/nix-darwin/pull/1963)
    (new `modules/system/defaults/TextEdit.nix` + test/fixture;
    `system-defaults-write` and `nix-fmt` pass).
  - `system.defaults.LaunchServices.LSQuarantine` only writes a bool; it cannot
    delete the key (`defaults delete`), which is what `defaults.sh` needs to
    return to the system default. Upstream support for key removal.
  - `chflags nohidden ~/Library` and `/Volumes` are not defaults writes and have
    no nix-darwin option — activation script locally or upstream option.
  - nix-darwin restarts **Dock** when dock defaults change, but not Finder or
    SystemUIServer; the script's `killall` loop needs an activation hook unless
    nix-darwin grows restart support.

### W2 — Brew-bound formulae → Nix

Verified against `nixpkgs-unstable` on `macbook` on 2026-12-21. Re-verify
before acting; nixpkgs moves.

| Formula | Status | What unblocks it |
|---|---|---|
| `julia` | done | Migrated to `julia-bin` in `home/darwin-packages.nix` and removed `brew "julia"`; added `julia-bin` → `julia` to `NIX_NAME_ALIASES` so a re-added brew line fails `just check-macos` |
| `hf` | done | Added `huggingface-cli` to `home/darwin-packages.nix` and removed `brew "hf"`. Pin provides 2.4.0 (brew was 2.8.0; nixpkgs master already 2.8.0), so the next nixpkgs bump refreshes it |
| `gnu-typist` | dropped | Unused relic — removed from Brewfile; not migrated to Nix |
| `weasyprint` | dropped | Unused relic — removed from Brewfile and deleted the local nixpkgs draft branch; no tracked workflow uses it |
| `gnupg` | done | Added `gnupg` + `pinentry_mac` to `home/darwin-packages.nix`; `home/macbook.nix` enables `services.gpg-agent` (Home Manager writes the launchd plist and `gpg-agent.conf` with pinentry-mac). Removed `brew "gnupg"` |
| `php` | done | Migrated default CLI to nixpkgs `php86` 8.6.0; removed `brew "php"` |
| `php@8.3` | dropped | Unused relic: keg-only, no pecl packages, no composer projects, no services; removed from Brewfile |
| `colima` + `qemu` | done | Added `colima` 0.10.3 and `qemu` 11.1.2 to `home/darwin-packages.nix`; Nix colima wraps its own `lima-full`/`qemu` while VM disks in `~/.config/colima` stay user state. Removed both brew formulae. Verify `colima start` after switching |
| `age`, `git`, `sops` | done | Brewfile lines removed; bootstrap fetches them as ephemeral Nix tools and Home Manager owns them in the profile |
| Leftover brew leaves: `autoconf`, `libtool`, `opensc`, `softhsm` | next | Installed on request, not in Brewfile, zero shell-history references; decide to uninstall or move to Nix |

### W3 — GUI apps (casks) → Nix

| Category | Status | Items |
|---|---|---|
| Fonts | done | `nerd-fonts.symbols-only` added to `home/darwin-packages.nix` (HM copies fonts to `~/Library/Fonts/HomeManager`); cask removed from Brewfile. Installed cask needs a one-time `brew uninstall --cask font-symbols-only-nerd-font` |
| Two Nix-owned apps | done | `iina`, `localsend` in `home/darwin-packages.nix` |
| Slow nixpkgs tracking | upstream | `itsycal` (nixpkgs 0.15.12 vs brew 0.29.0); missing: `codexbar` darwin, `hex`, `scrawl`, `sysdata`, `pearcleaner`, `iptvnator`, `llama-app`, `chatgpt`, `claude-code`, `copilot-cli`, `codex`, `amp@beta`, `alfred` |
| Self-updaters | upstream | `visual-studio-code`, `zed`, `obsidian`, `google-chrome`, `discord` exist in nixpkgs; need updater-free builds and stable signing so TCC grants survive |
| Installer / kext casks | blocked | `macfuse`, `displaylink`, `tailscale-app`, `beid-token`, `logi-options+`, `microsoft-office` write to `/Library`, need approval, or ship system extensions — stays Homebrew unless nix-darwin gains declarative pkg installers |
| App Store | blocked | Amphetamine, Connective Plugin, Flow — receipts only `mas` produces; see W1 `mas` item |

### W4 — Upstream our own packages and patches

Carried in-repo today; each is a candidate nixpkgs/Home Manager PR.

| Repo file | Status | Upstream target |
|---|---|---|
| `pkgs/trufflehog.nix` | draft | Branch `trufflehog-normalize-no-update` in `~/projects/oss-repos/nixpkgs`: replaces nixpkgs `wrapProgram --add-flags --no-update` with a shell wrapper that normalizes duplicate `--no-update` (leaves args after `--` alone). `pkgs.trufflehog` builds on aarch64-darwin (3.100.2) and wrapper argument test passes; uncommitted |
| `pkgs/atuin.nix` | upstream | atuin/nixpkgs: thread-capture pool wedge, server request body limit |
| `pkgs/funes.nix` | upstream | nixpkgs package |
| `pkgs/termctrl.nix`, `pkgs/browse.nix`, `pkgs/rift.nix` | upstream | nixpkgs prebuilt npm packages (darwin-arm64 + linux-x64) |
| `pkgs/codexbar-cli.nix` | upstream | add darwin prebuilt and drop it from the cask side |
| `home/darwin-packages.nix` notes | verify | `poppler-utils` attr naming, ImageMagick → `gs` shell-out; confirm still needed upstream |

### W5 — Nix itself and the bootstrap path on macOS

| Item | Status | Notes |
|---|---|---|
| Remove brew from the pre-Nix bootstrap | done | `bootstrap.sh` installs Nix before git/age steps and fetches `git`/`age`/`sops`/`just`/`mas` via `nix build --no-link` onto PATH; Brewfile is cask-only. `SKIP_NIX_HOME=1` keeps the brew fallback. Needs a fresh-Mac end-to-end validation |
| Supported `nix upgrade-nix` on macOS | upstream | Currently release tarball + `nix-env -i` into `per-user/root/profile`, never `profiles/default` (encrypted APFS `/nix` volume) |
| `macos/defaults.sh` retire | downstream | Follows W1 completeness |

### W6 — Home Manager launchd coverage

| Item | Status | Notes |
|---|---|---|
| `gpg-agent` launchd unit | done | Home Manager `services.gpg-agent` already supports Darwin via `launchd.agents.gpg-agent`; enabled in `home/macbook.nix` and verified in the generated generation (plist + `gpg-agent.conf`) |
| `ssh-agent` launchd unit | done | Home Manager `services.ssh-agent` already has a Darwin `launchd.agents.ssh-agent` branch; no upstream work needed |
| Any other systemd-only HM service used here | upstream | Audit `home/*.nix` for services that have no launchd backend |

## Incremental process

1. **Pick the top `next`/`verify` row.** Verify the current state first (is the
   package in the pinned nixpkgs? does nix-darwin already have the option?).
2. **Decide local vs upstream.** Generalizable gap → upstream contribution;
   machine-specific → repo change. If upstream is needed, record the blocker on
   the row rather than keeping an undocumented shim.
3. **Land the smallest step.** Local: `just check-macos` + `just nix-check
   juan@macbook` (and `just darwin-switch` on the Mac). Upstream:
   a focused PR with its own test/build evidence.
4. **Update this doc in the same change.** Move the row's status, fix the
   snapshot counts, and add newly discovered gaps.
5. **Repeat.** The goal is done when the "Remaining outside Nix" cells are
   limited to the blocked categories (installer/MAS/self-update) and
   `macos/defaults.sh` is retired.

Opening upstream issues/PRs is an explicit user action and needs a fresh
go-ahead each time; this doc only tracks what is worth doing.
