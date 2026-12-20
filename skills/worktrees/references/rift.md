# Rift snapshot workspaces (experimental)

Worktrunk (`wt`) remains the default for branch-based parallel work. Rift
(`rift-snapshot`) is an optional snapshot workspace manager: a Rift workspace is a
copy-on-write copy of a working tree, including its own `.git`, not a linked Git
worktree. Use Rift only in a repository the user has explicitly initialized with
`rift init`, and never assume a Rift workspace and a `wt` worktree are interchangeable.

## Differences that change agent behavior

- **No shared Git refs.** Each Rift copy has its own `.git`. A branch or commit
  created inside a workspace is invisible to the source repository and to
  `git-sweep` until it is pushed to a remote and fetched in the source repo (or the
  user explicitly copies it). `git worktree list` in the source will not show Rift
  workspaces.
- **Detached HEAD snapshots.** `rift create` copies staged, unstaged and untracked
  state at detached HEAD. The Rex prototype attaches a branch named after the typed
  workspace name; when working with the `rift` CLI directly, create a branch
  explicitly (`git -C <workspace> switch -c <branch>`) before committing, and report
  whether uncommitted changes from the source were inherited.
- **Linked worktrees are rejected.** `rift init` / `rift create` refuse a linked Git
  worktree as a source. Creating from a main checkout while `wt` worktrees exist
  copies their `.git/worktrees` metadata into the copy. Do not mix Rift and `wt`
  checkouts in one repo without the user's decision and cleanup plan; remove `wt`
  checkouts first if migrating.
- **Layout.** Workspaces live beside the source repo at
  `<parent>/.rifts/<repo>/<name>` (for example `~/projects/.rifts/app/fix`). Derive
  paths from `rift create` stdout or `rift list`, never by guessing. Every copy of
  a repo sits directly in `<parent>/.rifts/<repo>/` — copies are not nested on
  disk — but Rift tracks creation lineage: `rift list` reports the copies created
  from the current one, and `rift ancestors` walks that lineage to the source root
  it ends with. `rift remove` therefore trashes the copies created from the chosen
  workspace as well as the workspace itself, even though their directories are
  siblings (verified: removing `outer` also removed `inner`, which
  `create` had put beside it). Every source root and workspace has a `.rift`
  marker file, and `rift init` writes `/.rift` into `.git/info/exclude` in the
  source and in each copy, so the marker does not appear in `git status`.
- **Removal is not deletion.** `rift remove` moves the subtree to
  `<parent>/.rifts/<repo>/.trash/<ulid>-<name>`, where it keeps occupying disk;
  only `rift gc` frees it, and the Rex actions never run `gc`. Deleting a parent
  tree with `rm -rf` instead leaves its entry in the registry at
  `$XDG_DATA_HOME/rift/rift.sqlite`, which the next `rift gc` reports and clears.
- **Filtered copies.** Rift omits regenerable artifacts such as `node_modules`,
  `target`, virtualenvs and build caches while keeping manifests and lockfiles;
  plan setup (`--no-hooks` unattended, reviewed post-create commands explicitly).
  A **tracked** file under an omitted directory (`dist/`, `build/`, `target/`,
  `coverage/`, caches) is missing from the copy and from its index, so
  `git status` shows a deletion even though the user changed nothing: committing
  records that removal, and merging the branch deletes the file in the source
  repository. Restore it first (`git -C <workspace> checkout -- <path>`), or
  create the workspace with `--copy-all` when the repo tracks those paths.

## Platform support

- **Installation.** `rift` is packaged in this repository as `pkgs/rift.nix`
  (pinned `rift-snapshot` version and npm integrity hash) and installed through
  `home.packages`, so it is on PATH on macbook, framearch and nixos-wsl. That
  derivation maps darwin-arm64, darwin-x64 and linux-x64; the tarball also
  carries a Windows prebuild this repository does not use. Profiles on other
  systems (liedelpi, aarch64-linux) do not get it rather than failing to
  evaluate. Do not install it with `bun install -g` alongside the package: two
  copies on PATH is how a stale `rift` gets invoked.
- **macOS (APFS)** works. **Linux needs btrfs, or a filesystem with working
  reflinks (XFS).** On ext4, initialisation refuses with `copy-on-write cloning
  unavailable` and leaves the repository untouched, because Rift has no
  plain-copy fallback (verified on the ext4 NixOS WSL2 sidecar). Windows has no
  copy strategy at all. Check the filesystem before promising a workspace:
  `rift` commands otherwise fail at `init`, not later.
- **`rift init` rewrites the source directory.** On btrfs the repository
  directory becomes a subvolume (staging subvolume, reflink copy, rename, delete
  of the original), so a snapshot or backup of the parent filesystem no longer
  holds the repository as ordinary files. Decide this per repository and keep it
  off shared trees such as `~/dotfiles`.
- **`rift init` swaps the directory under the caller.** A shell that stood
  inside the repository reports `Unable to read current working directory` for
  every later command, so run `rift init` from the parent directory.

## CLI details

- `create` takes the source repository as a positional argument; there is no
  `--from` flag.
- There is no `--version` subcommand. Use `rift --help` for the command list.
- A workspace branch reaches the source repository without any remote:
  `git -C <workspace> push <path-to-source> HEAD:refs/heads/<branch>`, after
  which `git worktree add`, `wt` and `git-sweep` can see it. The Rex action
  `rift_export` (`rex do rift_export path=… [branch=…]`) runs exactly that push and
  verifies the source now has the ref. A copy created from another copy exports
  into the top-level source — the last line of `rift ancestors`, never the copy it
  was created from. It refuses rather than guesses: uncommitted
  work (commits move, not the working tree), tracked files the copy filter left out
  (restore with `checkout -- .`), a source branch that is not an ancestor of the
  commit (fast-forward yes, rewrite never), any branch a worktree of the source has
  checked out — git refuses to update those, so the refusal names the worktree to
  switch away or, when its directory is gone, `git worktree prune` — and a push that
  reports success without moving the ref. A copy on Rift's detached
  HEAD has no branch name to export as, so pass `branch=`, or run
  `git -C <workspace> switch -c <name>` first.

## Safe operations

- Inspect the source root and workspace tree first (`rift list`, and `rift ancestors`
  from a workspace). Prefer the Rex actions `rift`, `rift_project`, `rift_remove`,
  `rift_export`, and `rift_go` when available; they use `--no-hooks`, attach branches
  inside newly created copies, and track sessions in
  `$XDG_STATE_HOME/rex-rift/sessions`.
- In delegated work, commit on the task branch inside the workspace, then push it to
  the remote from that workspace and tell the user/source repo to fetch it; the
  local variant is `rift_export`, which pushes into the source repo and needs no
  remote. Do not
  claim work landed in the source repository until the commit is reachable there.
- Removing a workspace is `rift remove --no-hooks <path>` (moves the selected subtree
  to Rift trash; `rift gc` permanently deletes trash and is never run
  automatically). Before removal, confirm the user authorized it and verify every
  workspace in the subtree has no uncommitted changes (ignoring only an untracked
  `.rift` marker) and that its HEAD and every local branch tip commit exists in the
  source repository (`git -C <source> cat-file -e <sha>^{commit}`). Refuse when dirty
  or when commits/branch tips are absent, and report the refusal instead of bypassing
  it: the missing commits are fixed by `rift_export`, not by force-removal.
  Distinguish the two kinds of dirtiness: files missing from the working tree are
  usually Rift's copy filter (restore them with `git -C <workspace> checkout -- .`;
  commit only a deletion you made on purpose), while a modification is real work
  (stash it). The Rex action also refuses when the chosen workspace's own subtree is
  deeper than its 16-level audit, because `rift remove` would trash descendants
  nobody checked — a deep branch elsewhere in the source does not block removing a
  different workspace.
- Branch cleanup still belongs to Git. `git-sweep -C <source>` sees only refs in the
  source repository, so push/fetch first and reconcile branches there; never delete
  branches inside a Rift copy as a shortcut.

## OpenCode integration

Rift's OpenCode V2 plugin (`opencode plugin add 'github:anomalyco/rift#v0.0.13::path:plugins/opencode'`
in the upstream README) exposes workspace creation to OpenCode after `rift init`.
Treat that as an optional integration, not a replacement for Worktrunk safety checks.
