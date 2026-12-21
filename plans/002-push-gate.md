# Plan 002: Run a real check subset on every push

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md` — unless a reviewer dispatched you and told you they
> maintain the index.
>
> **Drift check (run first)**: `git diff --stat ce657b5..HEAD -- .githooks/pre-push justfile`
> If either file changed since this plan was written, compare the "Current
> state" excerpts against the live files before proceeding; on a mismatch,
> treat it as a STOP condition.

## Status

- **Priority**: P1
- **Effort**: S
- **Risk**: MED — a push gate that is too slow or too broad gets bypassed by habit, which is worse than none. The subset below is bounded and measured.
- **Depends on**: `plans/001-honest-ts-gate.md` (a gate that cannot fail should not be wired into a push gate first)
- **Category**: dx
- **Planned at**: commit `ce657b5`, 2026-11-25
- **Issue**: (omit — not published)

## Why this matters

Nothing runs the test suite automatically. The commit hook runs
`just check-precommit`, which covers shell syntax, unencrypted secrets, merge
conflict markers, Nushell parsing and (when installed) gitleaks — it does not
run a single test. The pre-push hook only runs git-lfs. There is no CI in this
repository: `config/ci/.github/workflows/ci.yml` is a template that
`just project-init-ci` installs into *other* projects.

So `just ci` (21 checks, 28 test files) runs when a human remembers. A commit
that breaks a Pi extension test, a PowerShell profile, or the skill catalog
lands and is pushed; the failure surfaces later, on another machine or after a
pull.

The fix is the cheap half of the same idea: run the fast, hermetic,
high-signal subset before a push, so the full suite is a convenience rather
than the only line of defense. Measured on this host at `ce657b5`:
`check-precommit` 1s, `check-skills` 8s, `test-pi-extensions` 9s, `check-sh`
19s, plus `check-windows` and `check-ts` — roughly a minute total.

## Current state

`.githooks/pre-push` is three lines, and `core.hooksPath` is set to `.githooks`
(the commit hook directory). Exact content:

```sh
#!/bin/sh
command -v git-lfs >/dev/null 2>&1 || { printf >&2 "\n%s\n\n" "This repository is configured for Git LFS but 'git-lfs' was not found on your path. If you no longer wish to use Git LFS, remove this hook by deleting the 'pre-push' file in the hooks directory (set by 'core.hookspath'; usually '.git/hooks')."; exit 2; }
git lfs pre-push "$@"
```

The commit hook calls the fast gate by name — this is the pattern to follow
(`.githooks/pre-commit:20`):

```sh
    if ! just check-precommit 2>&1; then
        echo "❌ Pre-commit checks failed. Fix the issues above or use --no-verify to skip."
        exit 1
    fi
```

`just ci` (`justfile:45`) is the full list:
`check-agents check-pi-settings check-qmd check-skills check-memory
check-desktop check-sh check-ts test-pi-extensions check-recovery
check-windows check-nixos-wsl check-macos check-secrets check-secret-history
check-gitignore check-templates check-brewfile check-nu check-env-parity
check-nix`.

Several of those are host- or platform-specific (`check-nix` needs `nix`,
`check-macos` asserts macOS layout, `check-nixos-wsl` needs `wsl.exe`) and
would make a push gate useless on a machine that lacks them. Do not put them
in the push subset.

Verified on this host at `ce657b5` (re-verify in step 1): `check-precommit`,
`check-sh`, `check-skills`, `test-pi-extensions`, `check-windows` and
`check-ts` all exit 0, total ≈ 40–60s.

Note for honesty: `test-pi-extensions` prints
`⚠️ no Pi agent installed — skipping pi package tests` and reports
`skipped=3` on this machine — it exercises part of its suite only. That is a
known limitation of the local environment, not something this plan fixes.

## Commands you will need

| Purpose | Command | Expected on success |
|---|---|---|
| Candidate subset | `just check-push` | exit 0 (recipe does not exist yet — created here) |
| Individual recipes | `just check-sh`, `just check-ts`, `just test-pi-extensions`, `just check-windows`, `just check-skills`, `just check-precommit` | exit 0 |
| Hook syntax | `sh -n .githooks/pre-push` | exit 0, no output |
| Repo state | `git status --porcelain` | only intended files changed |

## Scope

**In scope** (the only files you should modify):
- `.githooks/pre-push`
- `justfile` (add one recipe, `check-push`)

**Out of scope** (do NOT touch):
- `.githooks/pre-commit` — its "fast subset at commit" design is deliberate and
  this plan does not change it.
- `config/ci/.github/workflows/ci.yml` and `just project-init-ci` — installing
  real CI is a separate decision (see `plans/README.md`, direction notes).
- Any recipe that requires `nix`, `wsl.exe`, or a macOS host — they belong in
  `just ci`, not in a cross-host push gate.
- Do not add `git push` automation, remotes, or network calls.

## Git workflow

- Branch: `advisor/002-push-gate`
- Commit style: `area: lowercase imperative summary` plus a body explaining the
  why (see `git log -3` for the house style).
- Do NOT push or open a PR unless the operator instructed it. (Ironically, this
  plan's own gate will run the first time a human pushes it.)

## Steps

### Step 1: Re-verify the subset on the current tree

```bash
for r in check-precommit check-sh check-ts test-pi-extensions check-windows check-skills; do
  just "$r" >/dev/null 2>&1; echo "$r exit=$?"
done
```

**Verify**: six lines, every one `exit=0`. If any is non-zero, STOP — a red
push gate must not be installed; report which recipe fails.

### Step 2: Add the `check-push` recipe

Put it immediately above `check-precommit` in `justfile` so the two gate
recipes stay adjacent. Match the surrounding style (a short `#` comment above,
recipes as `name: deps`):

```make
# The subset of `just ci` that runs on every push (.githooks/pre-push).
# Hermetic and cross-host: no network, no secrets, no nix/wsl/macOS.
# Keep the total under about 90 seconds, or people will bypass it.
check-push: check-precommit check-sh check-ts test-pi-extensions check-windows check-skills
    @echo "  ✅ push checks passed"
```

**Verify**: `just --list | grep -A0 check-push` → the recipe is listed, and
`just check-push` → exit 0, ending with `✅ push checks passed`.

### Step 3: Wire it into the push hook, keeping git-lfs intact

Rewrite `.githooks/pre-push` so the checks run first and the LFS handling stays
exactly as it is — the LFS lines receive `"$@"` from git and must remain the
last thing the hook does. Preserve the `#!/bin/sh` shebang and the `printf >&2`
style already used in the file:

```sh
#!/bin/sh
# Fast, hermetic subset of the full gate. Bypass with SKIP_PUSH_CHECKS=1 when
# you know the failure is pre-existing or unrelated.
if [ "${SKIP_PUSH_CHECKS:-0}" != "1" ]; then
    if command -v just >/dev/null 2>&1; then
        if ! just check-push; then
            printf >&2 '\n%s\n\n' "❌ push checks failed — fix them, or SKIP_PUSH_CHECKS=1 git push to bypass."
            exit 1
        fi
    else
        printf >&2 '\n%s\n\n' "⚠️  just not installed — skipping push checks"
    fi
fi
<the two existing git-lfs lines, unchanged>
```

Behaviour required: a failing check aborts the push (exit 1); a missing `just`
warns and continues (matches the commit hook's existing tolerance); the LFS
guard and `git lfs pre-push "$@"` are untouched.

**Verify**: `sh -n .githooks/pre-push` → exit 0. Then
`grep -c "git lfs pre-push" .githooks/pre-push` → `1`.

### Step 4: Prove the hook actually runs the checks (without pushing)

The hook cannot be exercised end-to-end without a `git push`, and you must not
push. Prove the two branches directly instead:

1. **Bypass branch.** Run the hook body with the bypass set and `git lfs`
   stubbed out, so nothing reaches a remote: prepend a temporary directory to
   `PATH` containing an executable `git-lfs` that just prints
   `LFS STUB: $*`, then run
   `SKIP_PUSH_CHECKS=1 sh .githooks/pre-push origin example.invalid`.
2. **Failure branch.** Add a file with a shell syntax error anywhere matched by
   `check-sh` (e.g. a scratch `zz-gate-probe.sh` at the repo root containing
   `if [`), confirm `just check-sh` fails, then run
   `sh .githooks/pre-push origin example.invalid` with the same stub on `PATH`.

**Verify**: (1) prints the bypass notice and `LFS STUB:`, exit 0; (2) prints
`❌ push checks failed` and the `SKIP_PUSH_CHECKS=1` hint, exit 1, and does
**not** reach the LFS stub. Delete the scratch file and the stub directory,
then confirm `just check-sh` exits 0 again.

Note `git-lfs` must be stubbed for these runs: the real hook passes its
arguments to `git lfs pre-push`, which fails outside a real push and would
confuse the result.

### Step 5: Final state check

**Verify**:
- `just check-push` → exit 0
- `SKIP_PUSH_CHECKS=1 git commit --allow-empty -m "test: hook bypass"` runs the
  *commit* hook only; do not push. Drop that commit afterwards with
  `git reset --soft HEAD~1` (this only un-commits an empty commit you just
  made; it does not touch anyone else's work).

## Test plan

- No unit harness exists for git hooks in this repo. The procedured proofs in
  steps 1–5 are the test.
- Optional strengthening (allowed, not required): add a `scripts/tests/`
  Python test that asserts `.githooks/pre-push` references `check-push` and
  that `just --list` contains the recipe — model it on
  `scripts/tests/windows-wsl-config.test.py`, which reads files and calls
  `require(condition, message)`. If you add it, wire it into `check-windows` or
  a similarly cheap recipe and keep it offline.

## Done criteria

ALL must hold:

- [ ] `just --list` contains `check-push`
- [ ] `just check-push` exits 0
- [ ] `sh -n .githooks/pre-push` exits 0
- [ ] `grep -c "git lfs pre-push" .githooks/pre-push` returns `1`
- [ ] `grep -c "SKIP_PUSH_CHECKS" .githooks/pre-push` returns at least `1`
- [ ] A deliberately failing recipe makes the hook exit 1 (step 4), and that
      scratch change is reverted
- [ ] `just ci` still exits 0
- [ ] `git status --porcelain` shows only `.githooks/pre-push`, `justfile`, and
      `plans/README.md`
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- Any recipe in the subset fails at step 1 (do not install a red gate, and do
  not "fix" someone else's failing test in this plan).
- `.githooks/pre-push` does not match the "Current state" content.
- `core.hooksPath` is not `.githooks` (`git config core.hooksPath`) — the hook
  would silently never run, and that needs a decision, not a workaround.
- The subset takes longer than ~2 minutes on this host. Report the timings
  rather than trimming the subset yourself; which checks matter is the
  maintainer's call.

## Maintenance notes

- This is the cheap half of CI. If the maintainer later installs the workflow
  template (`just project-init-ci`), `check-push` stays useful for offline
  machines, and neither should duplicate the other's logic — the recipe is the
  single definition of "the push subset".
- A reviewer should scrutinise: the LFS lines are byte-identical to before, the
  bypass requires an explicit env var (not a flag users hit by accident), and
  no `nix`/`wsl`/`macos` recipe crept into the subset.
- If the suite grows, prefer adding a recipe to `check-push` over making it
  `just ci`; a push gate that needs a Nix daemon will be bypassed.
- `test-pi-extensions` partially skips on machines without a Pi agent. That is
  environmental, not a defect in this plan.
