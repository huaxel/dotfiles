# Rex worktrees

Home Manager installs the same native Worktrunk picker on Macbook, Framearch, Arch WSL, and NixOS WSL. The picker finds repos under `~/projects` and also offers `~/dotfiles` directly. New branches start from the current `HEAD` in the selected checkout.

| Shortcut | Action |
| --- | --- |
| `Ctrl+B G` | Switch or create in the focused terminal’s repo |
| `Ctrl+B P` | Pick a project, then a worktree |
| `Ctrl+B D` | Remove a worktree after confirming its path |
| `Ctrl+B R` | Rename the Rex session |
| `Ctrl+B Ctrl+B` | Send `Ctrl+B` to the terminal |

The remove picker never runs project hooks or passes force flags. Worktrunk refuses dirty checkouts. It can remove a **clean** unmerged checkout, but keeps its branch. For operations that need project hooks, use interactive `wt remove` in the terminal and review the hook prompts. Removing a worktree from the terminal does not automatically close its Rex session.

## Session restore

Rex restores panes and layouts on its own, but a program inside a pane comes back
only when a resume rule trusts its command **and** the shell Rex started reaches its
first prompt. The shell matters here: where the login shell is `/bin/bash` and
`home/common.nix` makes interactive bash `exec nu`, the bash Rex launched is gone
before it ever prompts. Every saved program then comes back as a plain shell, and the
server log says so:

```
terminal: saved program did not start because the shell did not read its startup
files ... program=pi shell=bash hint="a Ctrl-C may have stopped the startup files, or
one of them exited or replaced bash"
```

The fix is the account's login shell, not a client preference: on macOS, Rex restores
panes using `dscl . -read /Users/<user> UserShell` and ignores both the server's `$SHELL`
and **Settings → Terminal → Shell → Startup Command** after a server restart. Make sure
the Nix-profile Nushell is in `/etc/shells`, switch the login shell, and restart the Rex
server:

```sh
chsh -s /Users/<user>/.nix-profile/bin/nu
```

Rex then restores panes with `shell=nu` via `nu --login --execute` (`job.nu`), which
still loads `env.nu`, `config.nu`, and `login.nu` before running the saved program. Leave
the client **Startup Command** empty. Note that `sshd` runs `$SHELL -c` for
non-interactive remote commands, so scripts that SSH into the Mac with POSIX syntax or
unquoted `~` expansion should wrap the remote command in `bash -lc '...'` (as
`pi/agent/harness-mining/mine.sh` does); `scp`, `sftp`, and `rsync` are unaffected.

Check it with `rex do resume_doctor quiet=true --json` (the `rex-extensions` action):
every pane should report `resumes` with a rule, and `fixes` should be empty. The rules
live in this repo's `init.lua` in both variants: `resume.trust.pi_local` covers Pi started
with `--agent-dir`/`--session-dir`, and `resume.trust.just_local` uses `detect` because
`just` never reports a resume command.

## Rollout

1. On each host, inspect any existing `~/.config/rex/init.lua`. If it is unmanaged, back it up and move it aside before switching; Home Manager refuses to overwrite it. Keep custom actions you still use. The Mac entry point preserves the project-todos action and loads the local `rex-extensions` collection if installed. Linux uses the worktree bindings only.
2. Switch the intended Home Manager profile. Check `rex config check` and then run `rex config reload` on **that host**. Inspect `rex keymap` to confirm the bindings. The vendored module has its own directory, so no existing `~/.config/rex/rex-worktrunk` clone is overwritten.
3. Try the shortcuts in a disposable repo before using the removal picker on real work. Existing worktrees and the Rex session registry do not need to be migrated.

The native picker is maintained here under `dotfiles-worktrunk/`, derived from [`haxybaxy/rex-worktrunk` at `88a17ef`](https://github.com/haxybaxy/rex-worktrunk/tree/88a17ef6d4d3c252edde86cae1c7b1153bcd3fc5) plus the local native-picker changes. The upstream MIT license is included. Check changes with `nix develop .#ci -c just check-rex`.
