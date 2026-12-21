# Plan 001: Make the TypeScript gate report honestly and fail on real errors

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md` — unless a reviewer dispatched you and told you they
> maintain the index.
>
> **Drift check (run first)**: `git diff --stat ce657b5..HEAD -- justfile`
> If `justfile` changed since this plan was written, compare the "Current
> state" excerpt against the live recipe before proceeding; on a mismatch,
> treat it as a STOP condition.

## Status

- **Priority**: P1
- **Effort**: S
- **Risk**: MED — the gate may start failing on files that pass today; step 4 handles that case explicitly rather than by loosening the rule again.
- **Depends on**: none
- **Category**: tests
- **Planned at**: commit `ce657b5`, 2026-11-25
- **Issue**: (omit — not published)

## Why this matters

`just check-ts` is supposed to be the type gate for the Pi extensions, and
`just ci` reports "✅ All TypeScript files pass" after running it. It cannot
currently fail on a type error: the last-resort fallback shells out to
`deno eval`, which strips types and never type-checks, and then greps only for
the string `SyntaxError`. Any other diagnostic — a type error, a missing
module, a crashed tool — is treated as success.

The cost is not theoretical: a type error in an extension ships green. It also
blocks wiring the suite into CI (plan 002), because a gate that cannot fail is
worse than no gate — it advertises safety it does not provide.

## Current state

`justfile` lines 156–201 hold the recipe. The relevant part:

```bash
# justfile:169-188
    for f in $all_files; do
        count=$((count + 1))
        # Strong check: full type-checking
        # Some files import pi-internal packages unavailable standalone,
        # so fall back gracefully to syntax-only validation.
        if deno check "$f" 2>/dev/null; then
            : # full type check passed
        else
            # Fall back: ensure at least syntax is valid
            if deno check --no-remote --no-npm "$f" 2>/dev/null; then
                : # remote-free type check passed
            else
                # Last resort: syntax-only check
                if deno eval "import 'file://$(realpath "$f")'" 2>&1 | grep -q 'SyntaxError'; then
                    echo "  ❌ $f has syntax errors"
                    deno eval "import 'file://$(realpath "$f")'" 2>&1 | sed 's/^/    /'
                    errors=$((errors + 1))
                    continue
                fi
            fi
        fi
```

Facts verified at `ce657b5` (re-verify in step 1, do not assume):

- `deno eval` does **not** type-check. A file containing
  `export function f(): number { return "x"; }` exits 0 under `deno eval`.
- All six first-party extensions fail `deno check` today, each with `TS2307`
  (`"'...' not a dependency"` — the `@earendil-works/pi-*` and `typebox`
  specifiers are not resolvable from `pi/agent/extensions/`, which has no
  `deno.json` and no adjacent `node_modules`), plus cascade codes
  (`TS2339 TS2345 TS2347 TS7006 TS7031 TS4112 TS7003`) that are *consequences*
  of the unresolved imports rather than independent defects.
- Therefore every file currently takes the "unchecked" path, and the recipe
  still prints `✅ All TypeScript files pass`.
- `pi/agent/npm/node_modules` **does** contain `@earendil-works` and `typebox`;
  resolving them is a separate follow-up (see Maintenance notes), out of scope
  here.

Conventions: recipes are inline bash (`#!/usr/bin/env bash`) with an
`errors` counter and a final `exit 1` when it is non-zero — see `check-sh`
(`justfile:123-152`) for the pattern to match.

## Commands you will need

| Purpose | Command | Expected on success |
|---|---|---|
| The gate under change | `just check-ts` | exit 0, prints a summary line |
| Whole gate | `just ci` | exit 0 (may skip nix-dependent steps on this host) |
| Deno present? | `deno --version` | prints a version |
| Repo state | `git status --porcelain` | shows only files you intentionally changed |

## Scope

**In scope** (the only file you should modify):
- `justfile` (the `check-ts` recipe only)

**Out of scope** (do NOT touch, even though they look related):
- Any `*.ts` source under `pi/agent/extensions/` — this plan changes the gate,
  not the code it checks. Do not "fix" the `TS2307` imports here.
- `pi/agent/npm/**` — adding a `deno.json` or import map is the follow-up in
  Maintenance notes, not this plan.
- `check-sh`, `check-nu`, `check-ts`'s sibling recipes — their
  "skip when the tool is missing" behavior is deliberate and mitigated by
  `just ci-strict`.
- Making `deno lint` blocking. It reports existing warnings; flipping it here
  would make the gate red for reasons unrelated to this plan.

## Git workflow

- Branch: `advisor/001-honest-ts-gate`
- Commit style matches the repo, e.g. `powershell: cache expanded tool init
  instead of re-running it` — `area: lowercase imperative summary`, body
  explaining the why.
- Do NOT push or open a PR unless the operator instructed it.

## Steps

### Step 1: Record the real baseline before changing anything

Run the current gate and capture the per-file deno output so you know what the
new classification must handle. Use a scratch directory outside the repo:

```bash
deno --version
for f in $(find pi/agent/extensions -type f -name '*.ts' | sort); do
  out=$(deno check "$f" 2>&1); rc=$?
  printf '%s rc=%s codes=[%s]\n' "$f" "$rc" \
    "$(printf '%s' "$out" | grep -oE 'TS[0-9]{4}' | sort -u | tr '\n' ' ')"
done
```

**Verify**: every file reports `rc=1` and `codes=[TS2307 ...]`. Record the
output. If any file reports `rc=0`, note it — that file is genuinely
type-checkable today and must end up in the "checked" bucket in step 2.

### Step 2: Replace the fallback chain with a classified outcome

Rewrite the loop body so each file lands in exactly one of four states, and the
state is derived from deno's *output*, never from "the command failed":

| State | Test | Effect |
|---|---|---|
| `checked` | `deno check "$f"` exits 0 | count as checked |
| `unchecked` | output contains `TS2307` and no other `TS####` code | count as unchecked (imports not resolvable) |
| `partial` | output contains `TS2307` *and* other `TS####` codes | count as partial (cascade noise; not actionable) |
| `failed` | anything else: other codes without `TS2307`, or non-zero exit with no `TS####` code at all | `errors++` and print the output |

Keep the existing shell conventions: `$(...)` capture, `grep -E`, an `errors`
counter, and a final non-zero exit. Delete both `deno check --no-remote` and
the `deno eval` fallback — they are the defect.

Note the rule that matters most: **an unexplained non-zero exit is a failure,
not a pass.** A crashed or missing deno must never be reported as success.

### Step 3: Print an honest summary and make "nothing was checked" fail in CI

After the loop, print all four counts, for example:

```
  Checked 0, partial 6, unchecked 0, failed 0 TypeScript files
  ⚠️  0 files were fully type-checked (imports unresolved: see plan 001 notes)
```

Rules for the exit code:
- `failed > 0` → exit 1 (unchanged behavior for real failures).
- `CI=true` **and** `checked == 0` **and** `partial + unchecked > 0` → exit 1
  with a message saying the gate has no coverage because no file resolved its
  imports. This is the rule that makes CI honest: today CI would claim success
  with zero files actually checked.
- `lint_errors` stays a warning (`not blocking`), as now.

Do not change the `deno`-missing early-return at `justfile:159-163`.

**Verify**: `just check-ts` → exit 0 on this repo, and the summary reports
`Checked 0, partial 6` (per step 1). Then
`CI=true just check-ts` → **exit 1** with the no-coverage message. On this host
that is the correct outcome, and it is the proof the gate is no longer lying.

### Step 4: Prove each branch with a temporary fixture

Create a fixture **outside** `pi/agent/extensions` is not enough — the recipe
only scans that directory — so create a throwaway file inside it, verify, then
delete it:

1. `pi/agent/extensions/__gate-fixture__.ts` containing
   `export function f(): number { return "x"; }` (a real type error, resolvable
   imports).
   **Verify**: `just check-ts` → exit 1, output names the fixture file as
   failed. This is the behavior that does not exist today.
2. Delete the fixture.
   **Verify**: `just check-ts` → exit 0 again, and `git status --porcelain`
   shows no fixture.

If branch 1 does not fail, the classification is wrong — fix it before
proceeding.

### Step 5: Handle pre-existing failures

If step 4 passes but `just check-ts` still exits 1 on the six real files, that
means the classification is mis-sorting cascade errors. Re-read step 2's table
and correct the rule. Do **not** introduce an allowlist, and do not weaken the
rule back to "pass unless SyntaxError".

## Test plan

- The recipe has no unit-test harness; the fixture in step 4 is the regression
  test. Keep it as an executable procedure in this plan rather than code — the
  repo's `scripts/tests/` suite covers Python/Node helpers, not justfile
  recipes.
- Verification: `just check-ts` (exit 0 on this repo), `CI=true just check-ts`
  (exit 1 no-coverage), fixture present (exit 1), fixture absent (exit 0).
- Finally: `just ci` must still exit 0.

## Done criteria

ALL must hold:

- [ ] `grep -n "deno eval" justfile` returns no matches
- [ ] `grep -n "no-remote --no-npm" justfile` returns no matches
- [ ] `just check-ts` exits 0 and prints a summary with `checked`/`partial`/`unchecked`/`failed` counts
- [ ] `CI=true just check-ts` exits 1 with a no-coverage message (this repo's files do not resolve their imports)
- [ ] The step 4 fixture makes `just check-ts` exit 1, and deleting it restores exit 0
- [ ] `just ci` exits 0
- [ ] `git status --porcelain` shows only `justfile` and `plans/README.md` modified
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- The recipe at `justfile:156-201` does not match the excerpt (drift).
- `deno check` on a real extension reports `rc=0`, contradicting step 1's
  baseline (then the "unchecked" premise is wrong and the plan needs revision).
- Step 4's fixture does not produce a failure after a reasonable fix attempt.
- You feel the need to modify any `*.ts` file to make the gate pass — that is
  out of scope and means something else is wrong.

## Maintenance notes

- **The real payoff is a follow-up, deliberately not planned here:** the
  extensions cannot be type-checked because `@earendil-works/pi-*` and
  `typebox` do not resolve from `pi/agent/extensions/`. They *are* installed at
  `pi/agent/npm/node_modules/`, so a `deno.json` in `pi/agent/npm/` with
  `"nodeModulesDir": "auto"` and `npm:` specifiers (plus a committed
  `deno.lock`) would very likely make `deno check` resolve locally without
  network. That converts `partial 6` into real coverage. It needs a decision
  on lockfile ownership, so it is out of scope for this plan.
- A reviewer should check the four-state table is implemented literally, and
  that the `CI=true` no-coverage rule is present — without it the honest
  reporting regresses to a warning nobody reads.
- Plan 002 (run the gate on push) depends on this plan; do not wire that first.
- If `deno` later resolves the imports, `partial` should trend to zero and the
  `CI=true` rule then guards against re-introducing the blind spot.
