# Relocating checkouts

`~/.config/worktrunk/config.toml` sets
`worktree-path = "~/worktrees/{{ repo }}/{{ branch | sanitize }}"`. `wt` therefore
creates checkouts under `~/worktrees/<repo>/`, and `~/projects` stays a listing of
repositories only. Do not create sibling `~/projects/<repo>.<branch>` checkouts,
and do not assume a checkout sits next to its repository: derive paths from `wt`
output or `git worktree list`, never by appending a suffix to the repo path.
Preview moves with `wt step relocate --dry-run`. Create the destination parent
for any checkout you intend to move before running `wt step relocate`; Worktrunk
0.83.0 does not create it.

Moving a checkout can break references to its old absolute path. In a Python
virtualenv, editable installs, console-script shebangs, and activation scripts
can all retain that path. `uv sync --reinstall` repaired imports and console
scripts in a test but left activation pointing at the old checkout. From a
shell that isn't using the old environment, move `.venv` to an unused backup
path, then run `uv sync --locked` (if the project has a lockfile) or follow the
project's setup instructions. Verify an import, a console script, the activated
interpreter path, and a test run before discarding the backup.

Do not assume Node dependencies need reinstalling or that they always survive.
Test a project import and any generated executable directly before running the
package manager, which may repair the install on its own.
