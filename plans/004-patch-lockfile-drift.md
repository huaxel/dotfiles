# Plan 004: Catch patch/lockfile drift offline before it reaches a machine

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md` — unless a reviewer dispatched you and told you they
> maintain the index.
>
> **Drift check (run first)**: `git diff --stat ce657b5..HEAD -- scripts/tests/pi-npm-patches.test.py pi/agent/npm/package-lock.json pi/agent/npm/patches`
> If any of those changed since this plan was written, compare the "Current
> state" excerpt against the live files before proceeding; on a mismatch,
> treat it as a STOP condition.

## Status

- **Priority**: P2
- **Effort**: S
- **Risk**: LOW — adds an assertion; it changes no runtime code and touches no
  dependency versions.
- **Depends on**: none
- **Category**: tests
- **Planned at**: commit `ce657b5`, 2026-11-25
- **Issue**: (omit — not published)

## Why this matters

`pi/agent/npm` carries one reviewed patch, `patches/pi-memory+0.4.2.patch`,
applied to `node_modules` after install. The patch filename encodes the exact
package version it was reviewed against. Meanwhile the dependency is declared
with a caret range (`"pi-memory": "^0.4.2"` in `pi/agent/npm/package.json:27`)
and `package-lock.json` is the most-edited file in the repository — 21 of the
last 120 commits touched it.

When a lock refresh moves `pi-memory` past 0.4.2, the patch still names 0.4.2.
`apply-patches.py` detects this loudly and refuses to apply, which is correct —
but only at install time, on a machine, after the lockfile commit has already
landed. `just ci` passes in between, because the only test that would notice is
gated behind an environment variable:

```
scripts/tests/pi-npm-patches.test.py:206
@unittest.skipUnless(os.environ.get('PI_PATCH_REHEARSE') == '1', 'network rehearsal is explicitly opt-in')
```

That network rehearsal should stay opt-in (it installs real packages). What is
missing is a *cheap, offline* assertion that the patches and the lockfile agree
about versions. That is what this plan adds.

## Current state

- `pi/agent/npm/patches/` contains exactly one file: `pi-memory+0.4.2.patch`.
- `pi/agent/npm/package.json:27` declares `"pi-memory": "^0.4.2"`.
- `pi/agent/npm/package-lock.json` resolves it under the modern `packages` key:

```json
"node_modules/pi-memory": {
  "version": "0.4.2",
  "resolved": "https://registry.npmjs.org/pi-memory/-/pi-memory-0.4.2.tgz",
  ...
}
```

- The test module already imports the patch tooling and exposes the helper this
  plan reuses (`scripts/tests/pi-npm-patches.test.py:14-17`):

```python
spec = importlib.util.spec_from_file_location('pi_patches', SOURCE/'apply-patches.py')
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)
```

- `helper.patch_identity(path)` (`pi/agent/npm/apply-patches.py:66-72`) returns
  `(package_name, version)` parsed from the patch filename and rejects
  unreviewed names, so the plan does not need its own filename parser:

```python
def patch_identity(path: Path) -> tuple[str, str]:
    match = re.fullmatch(r'(@[A-Za-z0-9_.-]+\+[A-Za-z0-9_.-]+|[A-Za-z0-9_.-]+)\+(\d+\.\d+\.\d+)\.patch', path.name)
    if not match or path.is_symlink():
        raise ValueError(f'unreviewed patch filename: {path.name}')
    return match[1].replace('+', '/'), match[2]
```

- The module runs in `just test-pi-extensions` (`justfile:252-256`), which is
  part of `just ci` and of the push subset from plan 002.
- Existing test style to match: `unittest.TestCase` classes with `setUp`,
  `self.addCleanup`, and plain `self.assertEqual`/`assertIn` messages —
  see `PatchTests` (`scripts/tests/pi-npm-patches.test.py:29`) and
  `PublishedInstallTests` (`:207`).

## Commands you will need

| Purpose | Command | Expected on success |
|---|---|---|
| The test module | `python3 scripts/tests/pi-npm-patches.test.py` | all tests pass |
| The recipe that runs it | `just test-pi-extensions` | exit 0 |
| Full gate | `just ci` | exit 0 |
| Repo state | `git status --porcelain` | only intended files changed |

## Scope

**In scope** (the only file you should modify):
- `scripts/tests/pi-npm-patches.test.py` (add one test class)

**Out of scope** (do NOT touch):
- `pi/agent/npm/package-lock.json`, `pi/agent/npm/package.json` — this plan
  detects drift, it does not resolve it. If the assertion fails on the current
  tree, that is a finding to report, not something to "fix" by bumping a
  version.
- `pi/agent/npm/patches/*.patch` — never edit or rename a reviewed patch.
- `pi/agent/npm/apply-patches.py` — the helper is reused as-is. If its
  signature differs from the excerpt, STOP.
- The `PI_PATCH_REHEARSE` network rehearsal — keep it opt-in exactly as it is.

## Git workflow

- Branch: `advisor/004-patch-lockfile-drift`
- Commit style: `tests: <lowercase imperative summary>` plus a body explaining
  the failure mode.
- Do NOT push or open a PR unless the operator instructed it.

## Steps

### Step 1: Record the current baseline

```bash
python3 scripts/tests/pi-npm-patches.test.py 2>&1 | tail -5
python3 - <<'PY'
import json, pathlib
lock = json.loads(pathlib.Path('pi/agent/npm/package-lock.json').read_text())
print('pi-memory locked at', lock['packages']['node_modules/pi-memory']['version'])
print('patches:', [p.name for p in pathlib.Path('pi/agent/npm/patches').glob('*.patch')])
PY
```

**Verify**: the test module passes; the printed locked version is `0.4.2` and
the patch list is `['pi-memory+0.4.2.patch']`. If the versions already differ,
STOP — the repo is already broken in the way this plan detects, and the
maintainer needs to know before you add the gate.

### Step 2: Add the offline consistency test

Append a new class to `scripts/tests/pi-npm-patches.test.py`, immediately
before the `if __name__ == '__main__':` block (`:247`). It must read files
only — no `npm`, no network, no subprocess.

Required behaviour:
1. Enumerate `SOURCE/'patches'/*.patch`.
2. For each, `name, version = helper.patch_identity(patch)`.
3. Load `SOURCE/'package-lock.json'` and read
   `packages[f'node_modules/{name}']['version']`. If the key is absent, fail
   with a message naming the package — an uninstalled patched package is drift
   too.
4. Assert the two versions are equal, with a failure message that tells the
   reader exactly what to do:
   `"patch pi-memory+0.4.2.patch targets 0.4.2 but package-lock.json resolves 0.5.0 — re-review the patch against the new version, or pin the dependency"`.
5. Also assert each patched package is still declared in `package.json`
   (`dependencies` or `devDependencies`), so a renamed or dropped dependency is
   caught by name rather than only by version.
6. Do not skip silently when the patches directory is empty; the existing
   loader raises on that, which is the desired behaviour.

**Verify**: `python3 scripts/tests/pi-npm-patches.test.py 2>&1 | tail -3` → all
pass, and the new test is counted. `grep -c "class PatchLockfileTests"` (or
whatever you name it) → `1`.

### Step 3: Prove the test actually fails on drift

Create a throwaway patch file with a wrong version in the same directory, run
the test, expect a failure, then delete it:

```bash
cp pi/agent/npm/patches/pi-memory+0.4.2.patch "pi/agent/npm/patches/pi-memory+9.9.9.patch"
python3 scripts/tests/pi-npm-patches.test.py 2>&1 | tail -5   # must FAIL
rm "pi/agent/npm/patches/pi-memory+9.9.9.patch"
python3 scripts/tests/pi-npm-patches.test.py 2>&1 | tail -3   # must PASS
```

**Verify**: the middle run fails with a message naming `pi-memory` and the two
versions; the final run passes; `git status --porcelain pi/agent/npm/patches`
is empty.

If the drift run passes, the assertion is not wired to the parsed version —
fix it before proceeding.

### Step 4: Confirm it runs inside the gate

**Verify**: `just test-pi-extensions` → exit 0, and `just ci` → exit 0.

## Test plan

- The new class *is* the test; step 3 is its negative proof.
- Model the class on `PublishedInstallTests` (`:207`) for structure and on
  `PatchTests` (`:29`) for how paths under `pi/agent/npm` are addressed.
- Do not add network access. If you find yourself importing `subprocess` for
  anything other than what the file already does, you have left the plan.

## Done criteria

ALL must hold:

- [ ] `python3 scripts/tests/pi-npm-patches.test.py` exits 0 with the new test present
- [ ] A `pi-memory+9.9.9.patch` temp file makes the suite fail with a version-mismatch message, and removing it restores exit 0 (step 3)
- [ ] `just test-pi-extensions` exits 0
- [ ] `just ci` exits 0
- [ ] `git status --porcelain` shows only `scripts/tests/pi-npm-patches.test.py` (+ `plans/README.md`)
- [ ] No dependency file (`package.json`, `package-lock.json`) is modified
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- The current lockfile version and the patch version already disagree (the repo
  is broken in the way this plan detects — report, do not "fix").
- `helper.patch_identity` does not exist or has a different signature.
- The lockfile uses the legacy top-level `dependencies` shape instead of
  `packages` (the lookup key in step 2 would be wrong) — report the shape.
- Making the test pass would require editing a patch or a dependency version.

## Maintenance notes

- This catches version drift, not content drift: if upstream ships a *same
  version* republish whose context no longer matches, only the opt-in rehearsal
  (`PI_PATCH_REHEARSE=1`) notices. Run that manually after any deliberate
  lockfile refresh — plan 002's push gate will not.
- When adding a second patch, its filename must follow `name+version.patch`;
  `patch_identity` rejects anything else and this test will surface that
  immediately.
- A reviewer should confirm the failure message names both versions and the
  remediation, because this error will be read at 1am by whoever's install just
  broke.
- If the dependency is ever pinned exactly (`"pi-memory": "0.4.2"`), this test
  becomes redundant but harmless — keep it, since pins get relaxed.
