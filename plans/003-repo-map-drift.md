# Plan 003: Fix the two dead references in the repository map

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md` — unless a reviewer dispatched you and told you they
> maintain the index.
>
> **Drift check (run first)**: `git diff --stat ce657b5..HEAD -- docs/repository-map.md`
> If the file changed since this plan was written, compare the "Current state"
> excerpt against the live file before proceeding; on a mismatch, treat it as a
> STOP condition.

## Status

- **Priority**: P2
- **Effort**: S (minutes)
- **Risk**: LOW — documentation only.
- **Depends on**: none
- **Category**: docs
- **Planned at**: commit `ce657b5`, 2026-11-25
- **Issue**: (omit — not published)

## Why this matters

`docs/repository-map.md` is the repository's navigation document — `README.md`
points at it in its first sentence ("See the repository map for structure and
boundaries"). Two of its claims point at paths that no longer exist, so a
reader (human or agent) following the map is sent nowhere, and one deleted
subsystem is still described as present. A map that is wrong in small ways is
worse than a shorter map, because it trains readers to distrust all of it.

## Current state

Verified at `ce657b5`:

1. `docs/repository-map.md:15-17` describes a `nixos/` directory:

```
- `nixos/` — only the shared `cachy-llama-package.nix` (live: feeds the
  `legacyPackages` smoke-test derivations). The future NixOS system modules
  live on the `nixos-framearch-future` branch, not on main.
```

**There is no `nixos/` directory and no `cachy-llama-package.nix` anywhere in
the tree** (`git ls-files | grep cachy` is empty; `find . -name
cachy-llama-package.nix -not -path '*/node_modules/*'` finds nothing).

2. `docs/repository-map.md:33-35` points at a patterns document:

```
  `flow-launcher/`, `config-windows/`) — Windows-specific application files,
  including the LeopardWM scrolling-tiler profile; see
  `docs/patterns/window-management.md`.
```

**There is no `docs/patterns/` directory.** `docs/` contains exactly
`hosts.md`, `nix-migration.md`, `repository-map.md`. The LeopardWM profile it
means to describe does exist, at `config-windows/leopardwm/config.toml`.

The rest of the file is accurate and must not be rewritten — this plan is two
targeted edits, not a rewrite.

## Commands you will need

| Purpose | Command | Expected on success |
|---|---|---|
| Confirm the missing directory | `ls -d nixos` | fails (no such directory) |
| Confirm the missing doc | `ls docs/patterns/window-management.md` | fails |
| Confirm the real target | `ls config-windows/leopardwm/config.toml` | prints the path |
| Link/reference sweep | `grep -rn "docs/patterns\|cachy-llama-package" --include='*.md' --include='*.nix' --include='justfile' .` | only the lines you are about to edit, or none |
| Repo state | `git status --porcelain` | only `docs/repository-map.md` (+ `plans/README.md`) |

## Scope

**In scope** (the only file you should modify):
- `docs/repository-map.md`

**Out of scope** (do NOT touch):
- Do **not** create `docs/patterns/window-management.md`. Writing new pattern
  documentation is a separate decision; this plan removes the broken pointer
  and points at the file that actually holds the configuration.
- Do **not** restore a `nixos/` directory or the `cachy-llama-package.nix`
  derivation. Whether that work returns is a maintainer decision (the related
  NixOS modules live on another branch, per the text being edited).
- `docs/hosts.md`, `docs/nix-migration.md`, `README.md` — out of scope even if
  they contain related mentions. If your grep sweep in step 3 finds a matching
  stale reference in one of them, STOP and report rather than editing it.

## Git workflow

- Branch: `advisor/003-repo-map-drift`
- Commit style: `docs: <lowercase imperative summary>`, matching
  `git log --oneline -5`.
- Do NOT push or open a PR unless the operator instructed it.

## Steps

### Step 1: Confirm the drift yourself

```bash
ls -d nixos 2>&1; ls docs/patterns 2>&1
git ls-files | grep -i cachy || echo "no cachy file tracked"
```

**Verify**: both `ls` commands fail with "No such file or directory" and the
grep prints the "no cachy file tracked" fallback. If either path does exist,
STOP — the codebase has drifted from this plan.

### Step 2: Remove the `nixos/` bullet, keeping its only still-true claim

Delete the three lines at `docs/repository-map.md:15-17` and fold the one
durable fact — where the future NixOS system modules live — into the
immediately following `nixos-wsl/` bullet, as a trailing sentence. The result
must read (the `nixos-wsl/` bullet body is unchanged except for the added
sentence):

```
- `nixos-wsl/` — the NixOS WSL distro's system modules (`/etc/nixos/*.nix`:
  `configuration.nix` plus `development-tools`, `workstation-baseline`,
  `arch-tools`, `tailnet`). This distro has no flake and takes
  `<nixos-wsl/modules>` from itself, so these files are its entire system
  configuration. `scripts/nixos-wsl-sync.sh` (via `just nixos-wsl-diff`,
  `nixos-wsl-push`, `nixos-wsl-capture`, and the `check-nixos-wsl` gate`)
  reconciles them with the live distro and backs up whatever it replaces. The
  future NixOS *system* modules live on the `nixos-framearch-future` branch,
  not on main.
```

**Verify**: `grep -n "cachy-llama-package" docs/repository-map.md` → no
matches; `grep -n "nixos-framearch-future" docs/repository-map.md` → exactly
one match, on the `nixos-wsl/` bullet.

### Step 3: Point the LeopardWM sentence at the file that exists

Replace the reference to `docs/patterns/window-management.md` with the real
path:

```
  `flow-launcher/`, `config-windows/`) — Windows-specific application files,
  including the LeopardWM scrolling-tiler profile; see
  `config-windows/leopardwm/config.toml`.
```

**Verify**: `grep -n "docs/patterns" docs/repository-map.md` → no matches;
`grep -n "config-windows/leopardwm/config.toml" docs/repository-map.md` →
one match; `ls config-windows/leopardwm/config.toml` → exists.

### Step 4: Sweep for the same references elsewhere

```bash
grep -rn "docs/patterns\|cachy-llama-package" --include='*.md' --include='*.nix' \
  --include='justfile' --include='*.py' --include='*.sh' . | grep -v node_modules
```

**Verify**: no matches outside `plans/` (this plan's own text mentions both
strings, which is fine). If a real source or doc file still references the
deleted paths, STOP and report — the fix belongs in this plan only for
`docs/repository-map.md`.

## Test plan

- Documentation change: no unit test.
- Verification is the grep/`ls` set above.
- Because this class of drift recurs, note in the commit body that these were
  the only two dead references at `ce657b5`. Do not add automated link-checking
  in this plan (it would need a policy for external URLs and runtime-generated
  paths).

## Done criteria

ALL must hold:

- [ ] `grep -rn "cachy-llama-package" docs/` returns no matches
- [ ] `grep -rn "docs/patterns" docs/ README.md` returns no matches
- [ ] `grep -c "nixos-framearch-future" docs/repository-map.md` returns `1`
- [ ] `grep -c "config-windows/leopardwm/config.toml" docs/repository-map.md` returns `1`
- [ ] `git diff --stat` touches only `docs/repository-map.md` (plus your
      `plans/README.md` status update)
- [ ] No file was created (`git status --porcelain` shows no `??` entries)
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- Either referenced path (`nixos/`, `docs/patterns/window-management.md`)
  actually exists — the plan's premise is wrong.
- The `nixos-wsl/` bullet is not present immediately after the `nixos/` bullet
  (the file has been restructured).
- You are tempted to write `docs/patterns/window-management.md` content. That
  is not in scope; report it as a documentation opportunity instead.

## Maintenance notes

- The repository map is the entry point `README.md` advertises; when a
  directory is deleted or renamed, this file must move with it in the same
  commit. A reviewer should treat "directory removed, map unchanged" as an
  incomplete change.
- If `docs/patterns/` is ever created for real, re-point the LeopardWM sentence
  at it then — the pattern documentation was a stated intention that has not
  been delivered (see `plans/README.md`, direction notes).
