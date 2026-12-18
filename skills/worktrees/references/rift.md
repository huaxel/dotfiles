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
  paths from `rift create` stdout or `rift list`, never by guessing. `rift list`
  prints direct child workspaces; `rift ancestors` prints parents ending at the
  source root. Every source root and workspace has a `.rift` marker file, which is
  untracked unless ignored.
- **Filtered copies.** Rift omits regenerable artifacts such as `node_modules`,
  `target`, virtualenvs and build caches while keeping manifests and lockfiles;
  plan setup (`--no-hooks` unattended, reviewed post-create commands explicitly).
  Tracked files inside those filtered paths appear deleted in the copy.

## Safe operations

- Inspect the source root and workspace tree first (`rift list`, and `rift ancestors`
  from a workspace). Prefer the Rex actions `rift`, `rift_project`, `rift_remove`,
  and `rift_go` when available; they use `--no-hooks`, attach branches inside newly
  created copies, and track sessions in `$XDG_STATE_HOME/rex-rift/sessions`.
- In delegated work, commit on the task branch inside the workspace, then push it to
  the remote from that workspace and tell the user/source repo to fetch it. Do not
  claim work landed in the source repository until the commit is reachable there.
- Removing a workspace is `rift remove --no-hooks <path>` (moves the selected subtree
  to Rift trash; `rift gc` permanently deletes trash and is never run
  automatically). Before removal, confirm the user authorized it and verify every
  workspace in the subtree has no uncommitted changes (ignoring only an untracked
  `.rift` marker) and that its HEAD and every local branch tip commit exists in the
  source repository (`git -C <source> cat-file -e <sha>^{commit}`). Refuse when dirty
  or when commits/branch tips are absent; report the refusal instead of bypassing it.
- Branch cleanup still belongs to Git. `git-sweep -C <source>` sees only refs in the
  source repository, so push/fetch first and reconcile branches there; never delete
  branches inside a Rift copy as a shortcut.

## OpenCode integration

Rift's OpenCode V2 plugin (`opencode plugin add 'github:anomalyco/rift#v0.0.13::path:plugins/opencode'`
in the upstream README) exposes workspace creation to OpenCode after `rift init`.
Treat that as an optional integration, not a replacement for Worktrunk safety checks.
