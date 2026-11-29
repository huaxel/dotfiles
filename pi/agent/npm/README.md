# Reviewed Pi package patches

This directory is the source for explicit local patch maintenance. Runtime
`package.json` and `package-lock.json` ARE tracked (they pin the resolved
extension tree for review, since extensions run unsandboxed with provider
credentials in the environment); `node_modules` stays machine-local/ignored.
Do not copy registry credentials into test fixtures or track them.

Version discipline: `git:` packages are pinned by sha in
`pi/agent/settings.json`, so they cannot move silently. Registry packages are
declared unversioned there and resolved through `pi/agent/npm/package.json`
(caret ranges), with the committed `package-lock.json` as the frozen record.
`pi update --all` may therefore move a dependency inside its range — it did so on
2026-11-29 (`pi-dynamic-footer` 0.1.15 → 0.2.0, `pi-vibe-acp` 0.3.0 → 0.3.2) —
so review that manifest/lock diff, then commit the two together.

## Safe entrypoint

Requires npm, Python 3 and Git:

```bash
bash pi/agent/npm/install-and-patch.sh          # install without hooks, then patch
bash pi/agent/npm/install-and-patch.sh patch    # restore reviewed patches after an update
bash pi/agent/npm/install-and-patch.sh check    # read-only readiness check
```

`ci` is also supported for an intentionally clean, locked install. **npm ci
replaces node_modules**; use a disposable directory for rehearsal, not the live
installation. Both installation modes force `--ignore-scripts` and
`--legacy-peer-deps`. Extra npm arguments are rejected. No hooks are approved,
`npx` is not used, and stale package copies are never deleted automatically.
Native dependencies needing install hooks require a separate reviewed decision.

`apply-patches.py` checks exact package names/versions and every patch context in
a private staging directory before writing package files. It accepts already
applied patches, rejects drift/partial application and observed concurrent
changes, and refuses symlinked targets. A symlink to the npm root itself is
supported. Replacements are atomic **per file**, not an installation-wide
transaction; I/O failures can leave a partial installation and return failure.

## Supported state

- **pi-agy 0.7.13:** run Antigravity model discovery in the background after
  session start instead of making Pi wait for `agy models`. Startup uses the
  cached catalog; the model picker still refreshes on demand, and startup
  failures remain visible through a notification.
- **pi-memory 0.4.2:** retain `patches/pi-memory+0.4.2.patch`, including per-project
  memory isolation. Plain `npm ci --ignore-scripts` does not restore this patch;
  follow it with the explicit patch step.
- **tidy-tools 0.5.4:** the published package already moved TypeBox from runtime
  dependencies to a `typebox: "*"` peer. The old 0.5.3 manifest patch is obsolete
  and removed. The helper verifies the upstream invariant and absence of the
  stale private TypeBox directory without deleting user data.

New versions must be reviewed before updating these checks/patches. This workflow
covers the versioned patch set only; the optional `bin/patch-tidy-pi-fff` adapter
transform remains separate and is not automatically executed.

## Git-sourced packages

`apply-patches.py` only rewrites `node_modules/<name>/…` and rejects any other
patch filename, so `git:` packages are outside the inventory above:
`install-and-patch.sh patch` will not restore them, and a pin bump can drop their
local edits silently. Their reviewed patches live in `pi/agent/git-patches/`,
named `<package>-<full sha>-<subject>.patch`; the live clone is
`pi/agent/git/` (ignored by Git, so the patch file is the only tracked record).

- **pi-claude-code d5b5e04:** `src/provider.ts` caches the availability probe: a
  successful logged-in result is reused for 3 s per cwd/env, and concurrent
  checks join one in-flight probe, instead of re-running the Claude Code CLI for
  every check while Pi builds the model list. Auth, OAuth refresh and explicit
  status commands keep their own paths. Upstream `main` (`70abb65`) has no
  equivalent, so this is local-only. Patch:
  `pi/agent/git-patches/pi-claude-code-d5b5e04c314d3452d357174d16d10dda34daa2d2-auth-probe.patch`
  (recorded 2026-11-18). Reapply from this repository's root after any pin bump,
  and regenerate it when the pin changes:

  ```bash
  git -C pi/agent/git/github.com/earendil-works/pi-claude-code \
    apply "$(pwd)/pi/agent/git-patches/pi-claude-code-d5b5e04c314d3452d357174d16d10dda34daa2d2-auth-probe.patch"
  ```

  Verified on d5b5e04: `node --experimental-transform-types --test tests/*.test.ts`
  (43 pass, 6 Windows-only skips), `tsc --noEmit` clean, and a reverse `git apply
  --check` against the live tree.

  Leave the edit **uncommitted** in the clone. `ensureGitRef` in Pi's package
  manager resets a git package only when `HEAD` differs from the pinned sha
  (`git reset --hard <sha>`, then dependency repair), so a dirty tree at the pin
  survives `pi update --all`; a pin bump or a local commit triggers the reset and
  drops the edit. A commit is the worse option: the reset moves the branch that
  carries it, leaving the patch reachable only through the reflog. Reapply after
  every pin bump.
