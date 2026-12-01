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

## Rollout

1. On each host, inspect any existing `~/.config/rex/init.lua`. If it is unmanaged, back it up and move it aside before switching; Home Manager refuses to overwrite it. Keep custom actions you still use. The Mac entry point preserves the project-todos action and loads the local `rex-extensions` collection if installed. Linux uses the worktree bindings only.
2. Switch the intended Home Manager profile. Check `rex config check` and then run `rex config reload` on **that host**. Inspect `rex keymap` to confirm the bindings. The vendored module has its own directory, so no existing `~/.config/rex/rex-worktrunk` clone is overwritten.
3. Try the shortcuts in a disposable repo before using the removal picker on real work. Existing worktrees and the Rex session registry do not need to be migrated.

The native picker is maintained here under `dotfiles-worktrunk/`, derived from [`haxybaxy/rex-worktrunk` at `88a17ef`](https://github.com/haxybaxy/rex-worktrunk/tree/88a17ef6d4d3c252edde86cae1c7b1153bcd3fc5) plus the local native-picker changes. The upstream MIT license is included. Check changes with `nix develop .#ci -c just check-rex`.
