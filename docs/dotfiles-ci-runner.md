# Gate CI for `dotfiles`: the fram runner vs. NixCI

Implemented in the working tree: `.github/workflows/ci.yml`, `.github/actionlint.yaml`,
and the runner unit in `nixos/fram/actions-runners.nix`. Not committed, and the
runner is not registered yet, so the workflow is currently inert.

## Verdict

Use the runner this host already runs. NixCI would cover **1 of the 29 checks**
in `just ci-core` (`check-nix`); the existing GitHub Actions runner infrastructure
in `nixos/fram/` covers all 29 with one job and no gate rewrite.

```
29 gate recipes ──► `nix develop .#ci -c just ci-public` ──► one workflow job
```

## 1. What already exists

| Piece | Where | State |
|---|---|---|
| `ci-runners.slice` (MemoryHigh 28G / MemoryMax 36G), jobs at `OOMScoreAdjust=500` | `nixos/fram/actions-runners.nix:102-115` | active |
| Persistent runners for `huaxel/ai-job-search-private`, `huaxel/belpolsim`, `huaxel/nursultan-web` | `nixos/fram/actions-runners.nix:117-184` | enabled, measured 2026-12-08 |
| Ephemeral JIT controller for `huaxel/tenderpad` (`aanbestedingen-ephemeral` label) | `nixos/fram/runner-controller.nix` | disabled by default; needs 3 root-owned inputs, ~24 GiB MemAvailable |
| Pinned toolchain for the gate, incl. `git`, `gitleaks`, `powershell`, `worktrunk` | `flake.nix:248-292` (`devShells.ci`) | used by `just ci` today |
| `just ci-public` = `ci-core`, no SOPS key needed | `justfile:111` | exists |

The gate is already designed to be runnable without a personal environment:
`ci-public` exists precisely to be the secret-free subset, and the `ci` devShell
carries every tool the recipes look for. That is what makes a runner cheap here —
no rewriting, no new derivations.

## 2. Coverage

| | fram runner + `just ci-public` | NixCI (hosted or self-hosted) |
|---|---|---|
| `check-nix` (`nix flake check --all-systems`) | yes | yes |
| the other 28 recipes | yes, as-is | no — not flake outputs |
| `just ci-secrets` | no by design | no |
| aarch64-darwin builds (`checks.aarch64-darwin.maca-system`) | no (eval only) | no |
| aarch64-linux builds (`juan@rasp`) | no (eval only) | hosted workers can, self-hosted worker could |

Neither option gains you Darwin or aarch64-linux coverage from fram. That stays
`just ci` on the machine in question — unchanged either way.

## 3. Why the 29 recipes are not `checks` derivations

Grouped by what they need; all are satisfied by `devShells.ci`, which is why one
job reproduces them exactly:

- **Pure script suites (22):** `check-qmd`, `check-mpl`, `check-plugin-copies`,
  `check-eventlog`, `check-desktop`, `check-sh`, `check-ts`, `check-pi-settings`,
  `check-pi-health`, `check-pi-sessions`, `check-pi-image-offload`,
  `check-recovery`, `check-git-sweep`, `check-nixos-switch`, `check-macos`
  (python half), `check-windows`, `check-secrets-structure`, `check-secret-history`,
  `check-gitignore`, `check-templates`, `check-skills`, `check-env-parity`.
- **Tool-dependent but shippable (3):** `check-nu` (needs `nu`), `test-pi-extensions`
  (needs an installed Pi agent under `pi/agent/install/releases/*`), `check-memory`
  (needs `python3`, runs 8 suites in parallel via `CHECK_MEMORY_SUITES`).
- **Git-history dependent (2):** `check-secret-history` (gitleaks
  `--log-opts=--branches --tags HEAD` → needs `fetch-depth: 0`),
  `check-gitignore` (`git ls-files -ci`).
- **Nix-dependent (2):** `check-nix` (`nix flake check --all-systems`, inherits the
  caller's `nix`), `check-nix-contract` (proves a missing `nix` cannot pass).
- **Secret-dependent (1, excluded):** `ci-secrets` only. `check-secrets-structure`
  is static (recipients + labels), so `ci-public` needs no key.

Hermeticity: the HOME-touching suites (`pi-sessions`, `codex-rex`, `git-sweep`,
`rex-worktrunk`, `shell-env-parity`, `deploy-secrets`, `secret-update`) build
fixtures in `tempfile.TemporaryDirectory()`; they do not read or write
`/home/juan`. Finishing this audit properly would mean running `ci-public` once as
a clean user, but the failure mode if I am wrong is a red job, not corrupted state.

## 4. Sketch — persistent runner for `huaxel/dotfiles`

Three changes, in this order. Nothing enabled until step 3.

**(a) Register the runner** (must precede the unit, or the service restart-loops
into `failed` after 5 tries in 300 s — `mkRunner` has no `ConditionPathExists`,
unlike the belpolsim unit):

```bash
mkdir -p ~/actions-runner-dotfiles && cd ~/actions-runner-dotfiles
# token: https://github.com/settings/personal-access-tokens/new is NOT needed —
# the repo settings page issues a one-hour runner registration token.
tar xf actions-runner-linux-x64-2.338.0.tar.gz   # reuse `just nixos-runner-artifacts` staging
./config.sh --url https://github.com/huaxel/dotfiles \
  --token <registration-token> --unattended \
  --labels dotfiles --name framearch-juan-dotfiles --work _work
```

**(b) Declare the unit** in `nixos/fram/actions-runners.nix`, beside the other three:

```nix
    "actions.runner.huaxel-dotfiles.framearch-juan-dotfiles" = mkRunner {
      repo = "huaxel/dotfiles";
      agent = "framearch-juan-dotfiles";
      dir = "/home/${user}/actions-runner-dotfiles";
    };
```

**(c) The workflow**, `.github/workflows/ci.yml`:

```yaml
name: ci
on:
  push:
    branches: [main]
  pull_request:
  workflow_dispatch:

concurrency:
  group: ci-${{ github.ref }}
  cancel-in-progress: true

jobs:
  gate:
    # `dotfiles` is the label set at registration; the three existing runners
    # keep the default self-hosted/linux/x64 set and belong to other repos, so
    # they cannot receive this job.
    runs-on: [self-hosted, dotfiles]
    timeout-minutes: 45
    steps:
      - uses: actions/checkout@v4
        with:
          # check-secret-history runs gitleaks over --branches --tags HEAD.
          fetch-depth: 0
      - name: Gate
        env:
          CI: "true"
        run: nix develop .#ci -c just ci-public
```

Notes, each one measured or read off the code rather than assumed:

- `nix develop .#ci` does **not** put `nix` on `PATH` itself (the `ci` devShell
  carries just/bun/deno/node/nu/pwsh/gitleaks/sops/shellcheck/tsc/wt, not nix).
  It inherits the caller's. Verified 2027-01-01: inside the shell, `nix` resolved
  to `/run/current-system/sw/bin/nix`, which `mkRunner`'s `runnerPath` includes.
  A runner with a narrower `PATH` makes `check-nix` fail loudly (`CI=true`), which
  is the intended contract, not a silent pass.
- No cache action needed: the runner shares fram's store and daemon root, so
  `nix flake check` mostly hits paths fram already built during its own switches,
  and `cache.nixos.org` covers the devShell.
- **If `huaxel/dotfiles` is public, self-hosted runners must not run fork PRs.**
  Add `if: github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository`
  to the job, or drop the `pull_request` trigger.

## 5. If you want NixCI instead

What it would actually take, for comparison:

- Zero config gets you `devShell`, `devShells`, `formatter`, `packages`, `checks` —
  i.e. `check-nix`'s job, roughly. `nix-ci.nix` would carry `systems`,
  `doNotBuild`, `shallow-clone = false` (the repo reads `self.revCount`), and a
  `cachix` or SSH `cache` block.
- `nixosConfigurations.{fram,winx,fram-vm,maca-aurora,...}` are **not** built by
  NixCI; each needs a `checks.<system>.<name>` wrapper. `checks` already covers
  `juan@fram|winx|maca|rasp|leno|acer` activation packages and
  `maca-system`, so the marginal gain is the six NixOS toplevels.
- Hosted workers cannot build `aarch64-darwin`; your `checks.aarch64-darwin`
  entries would evaluate or fail, not build.
- Cost: FOSS free only with your own workers (hosted 0.27 CHF/worker-hr);
  30 CHF/dev/month otherwise. Self-hosting the leader is enterprise-only and
  closed-source — a worker still has to be a registered VMs-on-fram deployment.
- Net: for one repository, NixCI replaces `check-nix` and adds a second,
  weaker CI alongside `just ci` unless the gate is ported to derivations.

## 5b. If you want EkaCI instead

[EkaCI](https://github.com/ekala-project/eka-ci) (AGPL-3.0-or-later, Rust, Ekala
project) is the one server that can run this gate *as written*, because its
`.ekaci/config.json` has a `checks` block that is not flake-output-shaped:

```json
{ "checks": { "gate": { "shell": "ci", "command": "just ci-public", "allow_network": false } } }
```

Read from the source, not from a landing page:

- A *check* runs an arbitrary command inside `devShells.<system>.<shell>` of the
  repo's `flake.nix` — so `shell: "ci"` is this repo's `devShells.ci`, the same
  one the local gate uses.
- The check's environment **is** the captured devShell environment: every variable
  from it, `PATH` included, and nothing else (`backend/sandbox/src/check/mod.rs`).
  A consequence specific to this repo: `nix` is on the check's `PATH` only if the
  devShell provides it, and `devShells.ci` does not — so `check-nix` would fail
  under `CI=true` exactly as it did on the runner until the workflow installed
  the agent.
- Sandbox: bubblewrap + landlock, no writes outside the checkout, `.git` read-only,
  no network by default (`allow_network` opens filtered internet only). That is
  stricter than the runner path, which runs as `juan` with `HOME=/home/juan`.
- `git clone` without `--depth`, so `check-secret-history`'s full-history gitleaks
  scan would see real history.
- `ekaci check run` executes the same checks locally, sandboxed (bwrap+pasta on
  Linux, Seatbelt on macOS) — the CI check and the local command would be one
  definition instead of two.
- Maturity, measured 2027-01-01: 69 stars, 5 forks, 6 open issues, last push
  2026-12-15, first release 2024-10-30. Forge coverage is GitHub for checks,
  skills and flake gates; GitLab and Gitea are marked experimental. Runs as
  `eka_ci_server` behind a TLS proxy with a GitHub App and webhook, or via its
  NixOS module; state is SQLite.
- Costs against the runner: a second always-on service, a GitHub App plus
  webhook secret, and one conflict this repo creates for itself — the gate's
  `check-ts` / `test-pi-extensions` need the Pi agent, which `ci-pi-agent` fetches
  from npm, and a sandboxed check has no network by default.

Net: EkaCI is the only alternative here that runs `just ci-public` instead of
reimplementing it, and its sandbox is a better fit for a gate that must not read
the host's live state. It is not a drop-in for the runner that now works; it is
the upgrade path if the runner's "runs as `juan` on fram" weakness becomes the
problem. Worth reading `ekaci check run` on its own merits even without deploying
the server.

## 6. Risks of the runner path

- **Store and disk growth.** CI builds land in fram's `/nix`. The `ci-runners`
  slice bounds memory only.
- **Contention with local work.** Unlimited `nix flake check` on the runner while a
  `nixos-switch` runs will contend for the store lock; `max-jobs` on the CI slice
  (`systemd.slices."ci-runners".sliceConfig.ManagedOOMPreference` is not the lever)
  or a per-job `--option max-jobs` in the workflow is the cheap throttle.
- **Machine-dependent results.** The job runs as `juan` with `HOME=/home/juan`, so
  a recipe that silently starts depending on fram's live state would still pass in
  CI. Mitigation is the same as today: recipes that need real state belong in
  `ci-secrets` or the doctor recipes, not `ci-core`.
- **Darwin/Windows coverage stays local** — already true, unchanged.

## 7. Status

Done and verified 2027-01-01:

- `.github/workflows/ci.yml` — `actionlint` clean against `.github/actionlint.yaml`
  (which declares the `dotfiles` label actionlint would otherwise call a typo).
- `nixos/fram/actions-runners.nix` — unit added. `nixosConfigurations.fram`
  evaluates, and the rendered unit carries both guards:
  `ConditionPathExists=[.runner,.credentials,.credentials_rsaparams]` plus
  mkRunner's `StartLimitIntervalSec=300 / StartLimitBurst=5`.
- `nix develop .#ci -c just ci` — green (29 recipes + `ci-secrets`).
- `CI=true nix develop .#ci -c just ci-public` — the workflow's exact command —
  exits 0. The one `❌` in its output is `check-nix-contract` simulating a
  missing `nix` to prove the gate fails loudly; that fixture passing is why the
  run is green.

The runner is registered as `framearch-juan-dotfiles` (labels
`self-hosted,Linux,X64,dotfiles`) and has run the job green: run
[53202915459](https://github.com/huaxel/dotfiles/actions/runs/53202915459),
`gate` in 30 s, all steps `✓`.

Running the gate off the workstation found three real defects, which is the
evidence that the job exercises the gate rather than shadowing it:

1. `check-pi-sessions` passed only on a machine that runs Pi — its fixtures
   pointed `--hub` at the ignored `pi/agent/sessions`. Fixed by giving the suite
   its own temporary hub (`8926ea76`).
2. `check-ts` / `test-pi-extensions` read the Pi agent from
   `pi/agent/install/releases/<v>/`, which is machine-local. Fixed by tracking
   `pi/agent/pi-version` and installing it in a `ci-pi-agent` step (`df1e8497`).
3. That step wrote `pi/agent/install/current-version` before creating the
   directory, so it exited 1 on a checkout with no install (`f9445bf1`).

## 8. The systemd handover

The listener now runs under systemd, and the first job it ran is the proof:
run [53206678113](https://github.com/huaxel/dotfiles/actions/runs/53206678113)
(`b0f3502c`) sat queued while the listener was hand-started, and completed
`success` in 76 s once the unit came up — its journal reads
`Job gate completed with result: Succeeded`. `gh api …/actions/runners` shows
`framearch-juan-dotfiles online`.

Getting there took two more defects, both invisible in the module and visible
within seconds of activating it:

| Defect | Symptom | Fix |
|---|---|---|
| `ExecStart` named `<dir>/runsvc.sh` | `status=127`, `bash: …/runsvc.sh: No such file or directory`, five restarts, then `failed`; the whole switch exited 4 | the tarball ships it at `bin/runsvc.sh` — `svc.sh install` is what copies it to the root, and these units are declared, not installed |
| `LD_LIBRARY_PATH` = ICU alone | abort in `GlobalizationMode`, "Couldn't find a valid ICU package" — which reads as an ICU fault and is not | `lib.makeLibraryPath [ icu zlib openssl krb5 stdenv.cc.cc.lib libunwind ]`; `ldd bin/Runner.Listener` reports 0 missing |

Both are in `mkRunner`, so they repaired the three existing units at the same
time. `b0f3502c`.

Two operational notes from doing it:

- A hand-started listener is self-erasing: `./run.sh` overwrites `env.sh` with the
  runner's own template, so the `LD_LIBRARY_PATH` exports people write there are
  gone on the next start and the listener core-dumps on the ICU assertion. Put
  the libraries in the unit, not in a shell file.
- `runsvc.sh` trusts a stale `.path` (an install-time PATH snapshot) when one
  exists. The directories here were populated by hand, so `.path` was deleted at
  handover — the unit's `PATH` is the one that applies.
- The switch ran a garbage collection (20,889 paths, 13.5 GiB) because
  `nixos-rebuild` was given a system with older generations to prune. Worth
  knowing before switching during a CI job.

Remaining:

1. The plugin half of `check-ts` needs a Pi Roam *runtime*; the npm tarball's
   typings differ from the app's, so in CI it warns and returns instead of
   typechecking `config/pi/plugins`. Documented in `scripts/typecheck-ts.mjs`.
