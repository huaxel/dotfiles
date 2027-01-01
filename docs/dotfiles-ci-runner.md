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

Remaining, and it needs a credential only you can issue:

1. `./config.sh --url https://github.com/huaxel/dotfiles --token <repo runner token> --unattended --labels dotfiles --name framearch-juan-dotfiles`
   in `~/actions-runner-dotfiles` on fram (the config.sh tarball is the one
   `just nixos-runner-artifacts` already stages and hash-checks).
2. `just nixos-switch` on fram — before this, the unit stays condition-blocked
   and inactive, which is the intended state.
3. Push, then open the Actions tab: the first run should be the 45-minute-timeout
   `gate` job on the new runner.
