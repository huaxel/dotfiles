# Blood rewrites

Scan of user-owned scripts and running user daemons on fram, and the first
native Blood rewrites. Built with the local Blood 0.0.28 toolchain
(`source ~/.blood/pr-gpu/env.sh`).

## Scan (ranked by owned source size / resident memory)

### Scripts

| Script | Lines | Runtime | Role |
|---|---:|---|---|
| `bin/pi-healthcheck` | 1285 | Python | Pi health report / CI |
| `scripts/pi-sessions-sync.py` | 785 | Python | cross-host session sync |
| `scripts/pi_sessions_lib.py` | 692 | Python | session transport helpers |
| `scripts/backup-to-kingston.sh` | 588 | Bash | removable-volume backup |
| `scripts/doctor.sh` | 425 | Bash | machine health check |
| `scripts/typecheck-ts.mjs` | 410 | Node | Pi TypeScript typecheck |
| `scripts/check_skills.py` | 342 | Python | skill catalog check |
| `bin/ai-commit` | 290 | Python | local-model commit messages |
| `bin/git-sweep` | 236 | Bash | branch retirement |
| `scripts/framearch-mirror.sh` | 130 | Bash | nightly restic mirror guard |
| `~/.local/bin/scratch-sweep` | 97 | Bash | TMPDIR scratch prune |
| `scripts/tmp-janitor.sh` | 80 | Bash | daily scratch report |

### Running user daemons

| Unit | RSS | Source |
|---|---:|---|
| `rex` | 62 MB | third-party binary |
| `opencode-serve` | 39 MB | third-party binary |
| `mehd` | 34 MB | binary |
| `cloudflared-narrador` | 21 MB | third-party binary |
| `narrador` | 13 MB | Python, 864 lines |
| `gpu-mem-guard` | 6.0 MB | Python, 106 lines, 20 Hz `/proc` poll |
| `rexume` | 4.3 MB | binary |
| `framearch-datastore-http` | 4.2 MB | Python `http.server` |
| `omnivoice-tts` | 4.6 MB | C++ binary |
| `tinyasr` | 2.4 MB | Rust binary |

## Rewritten in Blood

| Package | Replaces | Verification |
|---|---|---|
| `gpu_mem_guard` | `~/bench36/memguard/gpu-mem-guard.py` | 4 unit tests; `--once` output matches Python byte-for-byte on live `/proc`; daemon `--dry-run` logs match; RSS 6.0 MB -> 2.5 MB |
| `scratch_sweep` | `~/.local/bin/scratch-sweep` | 3 unit tests; fixture dry-run/apply/delete/live-cwd preserved; live dry run reports identical `stale_entries=4484 kept_live=0`, 14.9 s -> 2.1 s |
| `framearch_mirror` | `scripts/framearch-mirror.sh` | 2 unit tests; existing 6-scenario mirror test suite passes against the Blood binary (`MIRROR_SCRIPT=...`); wired into `nixos/fram/home-backup.nix` (pending next `nixos-rebuild switch`) |
| `ai_commit` | `bin/ai-commit` | 3 unit tests; request payloads and stdout match Python against a fake llama server for diff-file, staged `-p`, and no-staged paths; installed as `dotfiles/blood/bin/ai-commit`; `bin/ai-commit` wrapper uses it on Linux and keeps `blood/ai_commit/ai-commit.py` as fallback |
| `ai_polish` | `blood/ai_polish/ai-polish.py` | 3 Blood unit tests plus the fake-router integration suite (same suite runs against the Python reference and the platform Blood binary); installed as `dotfiles/blood/bin/ai-polish` (Linux x86-64) and `blood/bin/ai-polish-darwin-arm64`; `bin/ai-polish` wrapper dispatches per platform and keeps the Python fallback |

`gpu_mem_guard` keeps the start-time recheck before `SIGKILL`; it calls
`std.sys.Process.kill` instead of `pidfd_open` (the recheck-to-kill window is
smaller than the Python version's pidfd but not atomic).

`framearch_mirror` is wired into `nixos/fram/home-backup.nix` through a
`writeShellApplication` wrapper that calls the Blood binary;
`nixos-rebuild switch` activates it. `ai_commit` is live on Linux through
`bin/ai-commit`; macOS keeps using the Python reference until a Blood binary for
that platform is built.

## Build and test

```sh
source ~/.blood/pr-gpu/env.sh
cd ~/dotfiles/blood
blood load .
blood check
blood test
blood lint

blood build gpu_mem_guard.main -o ~/bench36/memguard/gpu-mem-guard
blood build scratch_sweep.main -o ~/.local/bin/scratch-sweep
blood build framearch_mirror.main -o ~/.local/bin/framearch-mirror
blood build ai_commit.main -o ~/dotfiles/blood/bin/ai-commit
blood build ai_polish.main -o ~/dotfiles/blood/bin/ai-polish              # Linux x86-64
blood build ai_polish.main -o ~/dotfiles/blood/bin/ai-polish-darwin-arm64 # macOS arm64
```

The toolchain must be v0.0.28+ (older ones predate `tls.Disabled`);
on fram source `~/.blood/pr-gpu/env.sh` for `BLOOD_CC` first.

`bin/ai-polish` dispatches to the Linux or Darwin arm64 binary for the current
platform and falls back to `blood/ai_polish/ai-polish.py` elsewhere.

`framearch-mirror` can be exercised against the existing suite without touching
the installed Nix unit:

```sh
cd ~/dotfiles
MIRROR_SCRIPT=~/.local/bin/framearch-mirror bash scripts/tests/framearch-mirror.test.sh
```
