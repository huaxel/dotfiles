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
- `macos/defaults.sh` is retired and most of `bootstrap.sh` becomes thin or disappears.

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
| User config / CLI | Home Manager (`home/common.nix`, `home/darwin-packages.nix`) | 0 brew formulae, 3 App Store apps via nix-darwin `programs.mas` |
| System layer | **active** on macbook (`system-8`, `/run/current-system`); `darwinConfigurations.macbook` owns defaults, declarative Homebrew/MAS/launchd, and integrated Home Manager (`useUserPackages = false`) | bootstrap calls `just darwin-switch` on macbook; `macos/defaults.sh` and the `SKIP_MACOS_DEFAULTS` fallback are deleted |
| GUI apps | Homebrew casks (27 declared; 1 undeclared extra, `anomaly-hex`; VLC and CodexBar casks uninstalled; sshfs-mac cask awaits removal after the next switch) + 6 Nix-owned apps (`iina`, `localsend`, `the-unarchiver`, `Transmission`, `VLC`, `CodexBar`) + 3 Nix-owned CLI casks + Nix `sshfs` (still needs macFUSE cask) | installer/kext/middleware casks, App Store receipts, self-updaters/TCC, slow or missing nixpkgs tracking |
| Nix daemon / bootstrap | nix-darwin owns `/etc/nix/nix.conf` (symlink to `/etc/static/nix/nix.conf`), the Nix daemon (Nix 2.36.1), and build users on macbook; scripted installer in `bootstrap.sh` still supplies the initial Nix on a fresh Mac; bootstrap tools fetched as ephemeral Nix builds | no brew formulae; `mas` apps still App Store receipts; fresh-Mac bootstrap E2E remains unperformed |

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
| Activate `darwinConfigurations.macbook` with `darwin-rebuild` | done | Activated on macbook (`system-8` currently at `/run/current-system`); `~/.nix-profile` and gpg-agent/sops-nix/OmniWM LaunchAgents verified. Use `just darwin-build` / `just darwin-switch` |
| Port `macos/defaults.sh` into `system.defaults` | done | `darwin/macbook.nix`: dedicated options, `CustomUserPreferences` for accent/highlight/TextEdit, `postActivation` for chflags + Finder/SystemUIServer restart. Replaces the retired `macos/defaults.sh` |
| Retire `macos/defaults.sh` and drop `SKIP_MACOS_DEFAULTS` path | done | Deleted `macos/defaults.sh`; removed the `SKIP_MACOS_DEFAULTS` toggle and bootstrap step; `just check-macos` now asserts the declarative `LSQuarantine = true` and `askForPasswordDelay = 0` values. A fresh-Mac bootstrap E2E run is still unperformed (no clean Mac available) |
| `nix.settings` owns `/etc/nix/nix.conf` | done | Activated 2026-12-21 as `system-6` (currently `system-8`): `/etc/nix/nix.conf` is a symlink to `/etc/static/nix/nix.conf`, the generated file has `experimental-features = nix-command flakes`, `build-users-group = nixbld`, `trusted-users = root`, `sandbox = false`, `max-jobs = auto`; the old file was backed up as `/etc/nix/nix.conf.before-nix-darwin`. `/Library/LaunchDaemons/org.nixos.nix-daemon.plist` runs `/bin/sh -c '/bin/wait4path /nix/store && exec /nix/store/...-nix-2.36.1/bin/nix-daemon'`; `launchctl` shows it running and `ps` shows Nix 2.36.1. `just check-nix` passes after activation; `/run/current-system/sw/bin/nix --version` is 2.36.1. `config/nushell/env.nu` removes inherited PATH duplicates and orders `~/.nix-profile/bin`, `/run/current-system/sw/bin` (Nix 2.36.1), then the legacy Nix profile; `config/nushell/config.nu` no longer re-prepends the legacy profile on macOS when the nix-darwin profile exists. Verified by loading both configs with Nu (`nix` resolves to 2.36.1) and with `just check-nu`; the config.nu fix deployed in `system-8`, and interactive Nushell now resolves `nix` 2.36.1 with `/run/current-system/sw/bin` ahead of the legacy profile |
| Upstream missing `system.defaults` keys / gaps | upstream | See verified gap list below |
| Declarative App Store apps (`mas`) | done | `darwin/macbook.nix` uses nix-darwin's `programs.mas` module with `enable = true` and the three app IDs; activation runs the Nix-provided `mas` as `primaryUser` without Homebrew. Signing into the App Store is still required for receipts. `homebrew.masApps` is removed; `config/Brewfile` retains the same `mas` entries as the fresh-Mac bootstrap fallback, and `just check-macos` enforces drift between them |
| Declarative `.pkg` installers | upstream | Local nix-darwin branch `pkg-installers` in `~/worktrees/nix-darwin/pkg-installers` (6 commits through `a47d8d9`): `system.pkgInstallers` installs `.pkg` payloads from Nix derivations during activation, tracks store path/version plus `pkgutil` receipts for idempotent skips, supports choice XML, pre/post hooks, reboot/approval notices, and opt-in `system.pkgInstallersCleanup` with persisted uninstall scripts. Fixture tests run the generated activation fragment with fake `installer`/`pkgutil`; `nix-fmt`, `activation-scripts`, and `system-pkg-installers` checks pass. Not pushed/PR not opened. Per-artifact package derivations still needed before migrating casks |
| Declarative Homebrew taps/casks | done | `darwin/macbook.nix` enables nix-darwin `homebrew` with the same 5 taps and 27 casks as `config/Brewfile`; activation applies it on first `darwin-rebuild switch` (Brewfile stays the bootstrap source until the script is retired); `just check-macos` enforces tap/cask parity and the `programs.mas.packages` match with Brewfile |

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
    new options + test case; all CI checks pass, mergeable, awaiting review.
  - No `TextEdit` defaults module — drafted on branch `add-textedit-defaults` in
    `~/projects/oss-repos/nix-darwin-textedit`, opened as
    [nix-darwin#1963](https://github.com/nix-darwin/nix-darwin/pull/1963)
    (new `modules/system/defaults/TextEdit.nix` + test/fixture; all CI checks
    pass, mergeable, awaiting review).
  - `system.defaults.LaunchServices.LSQuarantine` only writes a bool; it cannot
    delete the key (`defaults delete`), which the retired `defaults.sh` needed
    to return to the system default. Drafted on branch `defaults-delete` in
    `~/projects/oss-repos/nix-darwin-defaults-delete`: adds
    `system.defaults.deleteUserPreferences` and
    `system.defaults.deleteSystemPreferences` (non-fatal `defaults delete`
    before writes); all CI checks pass, committed locally as `b321489` on
    branch `defaults-delete`; not pushed or opened as a PR.
  - `chflags nohidden ~/Library` and `/Volumes` are not defaults writes and have
    no nix-darwin option. Drafted on branch `file-flags` in
    `~/projects/oss-repos/nix-darwin-file-flags`: adds `system.fileFlags`
    (skips nonexistent paths); all CI checks pass, committed locally as
    `ee89005` on branch `file-flags`; not pushed or opened as a PR.
  - nix-darwin restarts **Dock** when dock defaults change, but not Finder,
    ControlCenter, or SystemUIServer. Drafted on branch
    `restart-finder-systemuiserver` in
    `~/projects/oss-repos/nix-darwin-restart-ui`: restarts Finder when finder
    defaults change and ControlCenter/SystemUIServer for clock and control-center
    defaults; all CI checks pass, committed locally as `3cbf331` on branch
    `restart-finder-systemuiserver`; not pushed or opened as a PR.

### W2 — Brew-bound formulae → Nix

Verified against `nixpkgs-unstable` on `macbook` on 2026-12-21. Re-verify
before acting; nixpkgs moves.

| Formula | Status | What unblocks it |
|---|---|---|
| `julia` | done | Migrated to `julia-bin` in `home/darwin-packages.nix` and removed `brew "julia"`; added `julia-bin` → `julia` to `NIX_NAME_ALIASES` so a re-added brew line fails `just check-macos` |
| `hf` | done | Added `huggingface-cli` to `home/darwin-packages.nix` and removed `brew "hf"`. Pin provides 2.4.0 (brew was 2.8.0). Checked 2026-12-21: `nixos-unstable` is already at the locked rev `23bf3288`, so there is no newer pin to pull the 2.8.0 update yet |
| `gnu-typist` | dropped | Unused relic — removed from Brewfile; not migrated to Nix |
| `weasyprint` | dropped | Unused relic — removed from Brewfile and deleted the local nixpkgs draft branch; no tracked workflow uses it |
| `gnupg` | done | Added `gnupg` + `pinentry_mac` to `home/darwin-packages.nix`; `home/macbook.nix` enables `services.gpg-agent` (Home Manager writes the launchd plist and `gpg-agent.conf` with pinentry-mac). Removed `brew "gnupg"` |
| `php` | done | Migrated default CLI to nixpkgs `php86` 8.6.0; removed `brew "php"` |
| `php@8.3` | dropped | Unused relic: keg-only, no pecl packages, no composer projects, no services; removed from Brewfile |
| `colima` + `qemu` | done | Added `colima` 0.10.3 and `qemu` 11.1.2 to `home/darwin-packages.nix`; Nix colima wraps its own `lima-full`/`qemu` while VM disks in `~/.config/colima` stay user state. Removed both brew formulae. Verified 2026-12-21: `colima start` created/booted a VZ instance and `colima status` reported running; stopped afterwards |
| `age`, `git`, `sops` | done | Brewfile lines removed; bootstrap fetches them as ephemeral Nix tools and Home Manager owns them in the profile |
| Leftover brew leaves: `autoconf`, `libtool`, `opensc`, `softhsm` | done | Uninstalled; `brew leaves` is now empty and `just doctor` reports no Homebrew/Nix command shadowing |

### W3 — GUI apps (casks) → Nix

| Category | Status | Items |
|---|---|---|
| Fonts | done | `nerd-fonts.symbols-only` added to `home/darwin-packages.nix` (HM copies fonts to `~/Library/Fonts/HomeManager`); cask removed from Brewfile and the old cask uninstalled from the Mac |
| CLI casks | done | `claude-code`, `codex`, `copilot-cli` moved to `home/darwin-packages.nix` as `claude-code` (2.1.347), `codex` (0.177.4), `github-copilot-cli` (1.0.125); casks removed from `config/Brewfile` and `darwin/macbook.nix`; built in `just darwin-build` |
| Nix-owned apps | done | `iina`, `localsend`, `the-unarchiver` (4.3.9), Transmission via `transmission_4.override { enableMac = true; }` (4.1.5), VLC via `vlc-bin` (3.0.24 via a temporary override in `home/darwin-packages.nix`; pinned nixpkgs has 3.0.23, which carries a stale `plugins.dat` cache; upstream bump branch `vlc-bin-3.0.24` at `561e98d76` in `~/projects/oss-repos/nixpkgs-vlc-bin`, built + tested on aarch64-darwin, nixpkgs-vet passed, not pushed/PR not opened), and CodexBar 0.87.0 via a temporary `codexbar.overrideAttrs` in `home/darwin-packages.nix` that wraps `Contents/Helpers/CodexBarCLI` (pinned nixpkgs has 0.76.0 and the merged #581605 Darwin wrapper points at the app binary; fix branch `codexbar-wrap-cli` at `ac69c7732` in `~/projects/oss-repos/nixpkgs-codexbar-cli-fix` is not pushed/PR not opened). `vlc` was installed undeclared in Brewfile; both `vlc` and `codexbar` brew casks were uninstalled after the `system-6` switch (`brew list --cask` confirms neither remains; `/Applications` copies are absent). Home Manager links all six apps into `~/Applications/Home Manager Apps` and `~/.nix-profile/bin` provides `codexbar` (0.87.0) and `vlc`. `sshfs` 3.7.7 from nixpkgs replaces the `sshfs-mac` cask (it links `/usr/local/lib/libfuse3.4.dylib` from the macFUSE cask, which remains Homebrew for the kernel extension; uninstall the old brew cask after the next switch) |
| Slow / missing nixpkgs tracking | upstream | `itsycal` (pinned 0.15.12 vs brew 0.29.0; update prepared in `~/projects/oss-repos/nixpkgs-itsycal`, branch `itsycal-0.29.0`, commit `bdfd028bb` `itsycal: 0.15.12 -> 0.29.0`: adapts the moved source layout (`Prefs/`, `MoCode/`, `AppIcon.icon`, in-code main menu), rewrites the Sparkle/SMAppService patches, and replaces the macOS-27 `preferredImageVisibility` and macOS-26 `tintProminence` calls with runtime-guarded KVC setters so the UI behavior is preserved on newer macOS while compiling against nixpkgs SDK 14.4 and reporting `LSMinimumSystemVersion` 14.0. Built on aarch64-darwin, `CFBundleShortVersionString` 0.29.0, `codesign --verify --deep --strict` passed, nixfmt clean, nixpkgs-vet passed; not pushed/PR not opened); `jellyfin-media-player` (nixpkgs ships the `jellyfin-desktop` 2.1 pre-release rewrite, not the 1.12 app) |
| Self-updaters / TCC identity | upstream / blocked | `visual-studio-code`, `zed`, `obsidian`, `google-chrome`, `discord` exist in nixpkgs but need updater-free builds and stable signing so TCC grants survive; `obs` (33.0.3 matches; source build + camera/mic/screen-recording TCC) and `steam` (self-updating with privileged helper) stay Homebrew. Verified `(auto updates)` in `brew info --cask`: `hex`/`anomaly-hex` (brew 3.9.1 is a different GUI app from nixpkgs `hex` 0.7.1, a Rust hexdump CLI; `anomaly-hex` is the undeclared duplicate cask), `chatgpt`, `whatsapp` (`whatsapp-for-mac` exists in nixpkgs; bump prepared in `~/projects/oss-repos/nixpkgs-whatsapp`, branch `whatsapp-for-mac-27.1.19`, commit `3298b2587` `whatsapp-for-mac: 2.26.48.19 -> 2.27.1.19`; package URL uses the internal `2.27.1.19` version, App `CFBundleShortVersionString` is `27.1.19`; built on aarch64-darwin, codesign verify passed, nixfmt clean, nixpkgs-vet passed; not pushed/PR not opened), `iptvnator` (nixpkgs package is Linux-only 0.24.0; brew 0.26.0), `alfred`, `amp@beta`, `minecraft`, `llama-app`, `pearcleaner`, `scrawl`. `sysdata` is not auto-updating, but its license explicitly forbids redistribution and incorporation into another product, so it cannot be cached/packaged by nixpkgs; it stays a manual Homebrew tap cask; `tailscale-app` has an existing nixpkgs package `tailscale-gui` (1.104.7, which extracts `Tailscale.app` with its embedded `io.tailscale.ipn.macsys.network-extension.systemextension`); update prepared in `~/projects/oss-repos/nixpkgs-tailscale-gui`, branch `tailscale-gui-1.106.7`, commit `8bb308e76` `tailscale-gui: 1.104.7 -> 1.106.7`, built on aarch64-darwin, `tailscale version` and `CFBundleShortVersionString` 1.106.7, `codesign --verify --deep --strict` passed, `nixfmt` clean, `nixpkgs-vet` passed; not pushed/PR not opened. The cask stays Homebrew for now because its pkg installs receipt `com.tailscale.ipn.macsys` and `/usr/local/bin` artifacts, while moving a system-extension app into the Nix store requires re-approval of the network extension/TCC state and the app is an auto-updater |
| Installer / kext / middleware casks | blocked | `macfuse`, `displaylink`, `beid-token`, `logi-options+`, `microsoft-office` write to `/Library`, need approval, ship system extensions, or install eID middleware. They stay Homebrew until the local nix-darwin `pkg-installers` branch lands and their artifacts are packaged in nixpkgs; `sshfs-mac` is now Nix `sshfs` (still needs the `macfuse` cask). `beid-viewer` is the plain `.app` exception, and `beid-token` is a `.pkg` candidate for `system.pkgInstallers`: package prepared in `~/projects/oss-repos/nixpkgs-beid-viewer`, branch `beid-viewer-5.1.31` (commits `5a1fc7320`, `8b38ea296`, plus shared `maintainers: add huaxel` commit `0447a3c0c`), built on aarch64-darwin, `codesign --verify --deep --strict` and version check passed, `nixfmt` clean, `nixpkgs-vet` passed; not pushed/PR not opened. It still depends on the Homebrew `beid-token` middleware until that package is packaged and installed via `system.pkgInstallers`; `beid-token` package prepared in `~/projects/oss-repos/nixpkgs-beid-token`, branch `beid-token-5.0.26` (commits `b668ef74b` maintainer, `b0137dd3b` `beid-token: init at 5.0.26`), built on aarch64-darwin, signed/notarized pkg verified with `pkgutil --check-signature`, `nixfmt` clean, `nixpkgs-vet` passed; not pushed/PR not opened. Upstream pkg registers receipts `be.eid.middleware` and `be.eid.BEIDtoken.app`; its postinstall launches `/Applications/BEIDToken.app`, so the module entry needs a post-install hook to terminate it. Recorded cask uninstall actions include quitting `be.eid.BEIDtoken.app` and `be.fedict.BEIDToken.BEIDTokenApp`, then forgetting those two receipts plus `be.eid.BEIDtoken.app`. Both eID packages still require the `beid-token` middleware to be installed via `system.pkgInstallers`; `displaylink` package prepared in `~/projects/oss-repos/nixpkgs-displaylink-macos`, branch `displaylink-macos-18.0.13` (commits `063ad83ee` maintainer, `05323278e` `displaylink-macos: init at 18.0.13`), uses `requireFile` for the unfree EULA package, built on aarch64-darwin, signed/notarized pkg verified with `pkgutil --check-signature`, `nixfmt` clean, `nixpkgs-vet` passed; not pushed/PR not opened. Its pkg registers receipts `com.displaylink.displaylinkmanagerapp` and `com.displaylink.displaylinkloginscreenext`, installs launch agents/daemons, and requires a reboot. `macfuse` package prepared in `~/projects/oss-repos/nixpkgs-macfuse`, branch `macfuse-5.5.0` (commits `bca1cddb2` maintainer, `f7b2d5342` `macfuse: init at 5.5.0`), using `requireFile` because `License.rtf` clause 4 restricts redistribution/commercial use; extracts the APFS DMG with `_7zz` because `undmg` only handles HFS; built on aarch64-darwin, signed/notarized pkg verified with `pkgutil --check-signature`, `nixfmt` clean, `nixpkgs-vet` passed; not pushed/PR not opened. Its pkg registers receipts `io.macfuse.installer.components.core` and `io.macfuse.installer.components.preferencepane`, requires kernel/system-extension approval, and may require a reboot |
| App Store | done | Amphetamine, Connective Plugin, Flow are installed declaratively by nix-darwin `programs.mas` with Nix-owned `mas`; Homebrew is no longer involved, but App Store receipts still require an App Store sign-in; see W1 `mas` item |

### W4 — Upstream our own packages and patches

Carried in-repo today; each is a candidate nixpkgs/Home Manager PR.

| Repo file | Status | Upstream target |
|---|---|---|
| `pkgs/trufflehog.nix` | upstreamed | [nixpkgs PR #605546](https://github.com/NixOS/nixpkgs/pull/605546) replaces nixpkgs `wrapProgram --add-flags --no-update` with a shell wrapper that normalizes duplicate `--no-update` (leaves args after `--` alone). Open, all CI checks green and mergeable, awaiting review. Keep `pkgs/trufflehog.nix` locally until the pinned nixpkgs includes it |
| `pkgs/atuin.nix` | upstream | **Thread-pool wedge:** local patch matches upstream [atuinsh/atuin#4932](https://github.com/atuinsh/atuin/pull/4932) (author JROtto5; open, not merged). **Server request body limit:** local fix is prepared on branch `fix/server-max-request-size` in `~/projects/oss-repos/atuin` (`99c372fbe`, based on `origin/main` `f6749c7d7`; fork `huaxel/atuin` created, branch not pushed, PR not opened yet). Adds `max_request_size` (default `64MiB`, `0` = disabled) scoped to `POST /api/v0/record`, updates test `Settings` literals, adds unit + sync tests (over-2MiB upload, 413 over limit, 0-disabled). Verified: `cargo test -p atuin-server --lib --test sync` (65 + 17 pass), `cargo check -p atuin --tests` clean. Keep `pkgs/atuin.nix` until both patches land in a release |
| `pkgs/funes.nix` | upstream | Local nixpkgs draft in `~/projects/oss-repos/nixpkgs-agent-cli-tools`, branch `init-agent-cli-tools` (base `origin/master` `4490c38e1`), commit `4b1d98a76` `funes: init at 1.14.0` (`pkgs/by-name/fu/funes/package.nix`). `__structuredAttrs = true`, nixfmt clean, nixpkgs-vet passed. All three HF asset SHA-256s verified; builds + install check on aarch64-darwin; x86_64-linux/aarch64-linux evaluate. Adds `huaxel` to maintainer-list (`deb7cf860`). Not pushed, PR not opened |
| `pkgs/termctrl.nix`, `pkgs/browse.nix`, `pkgs/rift.nix` | upstream | Same nixpkgs worktree/branch as funes: commits `d484308e0` (`termctrl: init at 1.2.1`), `127b67e81` (`browse: init at 0.5.1`), `fa96d861c` (`rift: init at 0.0.13`) under `pkgs/by-name/{te/termctrl,br/browse,ri/rift}/package.nix`. `__structuredAttrs = true`, nixfmt clean, nixpkgs-vet passed; all build + install check on aarch64-darwin and evaluate on x86_64-linux (termctrl/browse/rift do not support aarch64-linux; rift omits x86_64-darwin because nixpkgs only supports aarch64-darwin). npm SRI hashes verified. Not pushed, PR not opened |
| `pkgs/codexbar-cli.nix` | upstream / local override | Upstream PR #581605 (merged 2026-12-21) bumps `codexbar` to 0.87.0 and adds Linux support, but its Darwin branch wraps `Contents/MacOS/CodexBar` as the `codexbar` CLI; the bundled CLI at `Contents/Helpers/CodexBarCLI` is what the Homebrew cask links (`codexbar --version` works there, while the main binary prints nothing). Fix prepared in `~/projects/oss-repos/nixpkgs-codexbar-cli-fix`, branch `codexbar-wrap-cli`, commit `ac69c7732` `codexbar: expose the bundled CLI on Darwin`: wraps `Helpers/CodexBarCLI`; built on aarch64-darwin, `codexbar --version` → `CodexBar 0.87.0`, nixfmt clean, nixpkgs-vet passed. Not pushed/PR not opened. Meanwhile `home/darwin-packages.nix` carries a temporary `codexbar.overrideAttrs` migration so the cask can be removed now; old `~/projects/oss-repos/nixpkgs-codexbar-cli` draft is obsolete; remove the override once the pinned nixpkgs advances |
| `home/darwin-packages.nix` notes | done | Verified 2026-12-21 against pinned nixpkgs: `poppler-utils` is a separate attr (26.11.0) and ImageMagick (7.1.2-37) still shells out to `gs`; the comments remain accurate, no upstream change needed |

### W5 — Nix itself and the bootstrap path on macOS

| Item | Status | Notes |
|---|---|---|
| Remove brew from the pre-Nix bootstrap | done | `bootstrap.sh` installs Nix before git/age steps and fetches `git`/`age`/`sops`/`just`/`mas` via `nix build --no-link` onto PATH; Brewfile is cask-only. `SKIP_NIX_HOME=1` keeps the brew fallback. Fresh-Mac end-to-end validation remains unperformed: no clean Mac available (2026-12-21) |
| Supported `nix upgrade-nix` on macOS | upstream | Currently release tarball + `nix-env -i` into `per-user/root/profile`, never `profiles/default` (encrypted APFS `/nix` volume) |
| `macos/defaults.sh` retire | done | Deleted; bootstrap has no macOS defaults fallback step |

### W6 — Home Manager launchd coverage

| Item | Status | Notes |
|---|---|---|
| `gpg-agent` launchd unit | done | Home Manager `services.gpg-agent` already supports Darwin via `launchd.agents.gpg-agent`; enabled in `home/macbook.nix` and verified in the generated generation (plist + `gpg-agent.conf`) |
| `ssh-agent` launchd unit | done | Home Manager `services.ssh-agent` already has a Darwin `launchd.agents.ssh-agent` branch; no upstream work needed |
| Any other systemd-only HM service used here | done | Audited Mac-reachable modules (`home/common.nix`, `home/darwin-packages.nix`, `home/macbook.nix`, `home/rex.nix`, `home/llama-cpp.nix`): only `services.gpg-agent` is enabled on Darwin; `systemd.user.services.atuin-daemon` is Linux-guarded; `systemd.user.sessionVariables` is not a service; framearch/NixOS-WSL host modules are not used on macbook; sops-nix has a Darwin launchd branch |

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
   limited to the blocked categories (installer/MAS/self-update).

Opening upstream issues/PRs is an explicit user action and needs a fresh
go-ahead each time; this doc only tracks what is worth doing.
