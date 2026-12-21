#!/usr/bin/env bash
set -euo pipefail

fixture=$(mktemp -d)
# Windows refuses to remove the directory the shell is still standing in.
trap 'cd / && rm -rf -- "$fixture"' EXIT
fixture=$(cd "$fixture" && pwd -P)
export HOME="$fixture/home" XDG_CONFIG_HOME="$fixture/config" XDG_STATE_HOME="$fixture/state"
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
git init --quiet -b main "$fixture/repo"
cd "$fixture/repo"
git config user.name Fixture
git config user.email fixture@example.com
mkdir .config
printf '[pre-remove]\nreview = "touch ../hook-ran"\n' > .config/wt.toml
git add .config/wt.toml
git commit --quiet -m base

remove_path() {
    wt remove --no-hooks --foreground --format=json -- "$1"
}

feature="$fixture/feature with spaces"
git worktree add --quiet -b feature "$feature"
printf 'unmerged content\n' > "$feature/feature.txt"
git -C "$feature" add feature.txt
git -C "$feature" commit --quiet -m feature
# Without hook suppression the unapproved hook blocks noninteractive removal.
if wt remove --foreground --format=json -- "$feature" </dev/null; then
    echo 'unapproved hook did not block the control command' >&2
    exit 1
fi
test -d "$feature"
remove_path "$feature" | jq -e --arg path "$feature" \
    'length == 1 and (.[0] | .kind == "worktree" and .path == $path and .branch_outcome == "retained_unmerged")'
test ! -e "$feature"
test ! -e "$fixture/hook-ran"
git show-ref --quiet --verify refs/heads/feature

git worktree add --quiet -b dirty "$fixture/dirty"
touch "$fixture/dirty/untracked"
if remove_path "$fixture/dirty"; then
    echo 'dirty checkout was removed' >&2
    exit 1
fi
test -f "$fixture/dirty/untracked"

git worktree add --quiet -b moved "$fixture/old"
git worktree move "$fixture/old" "$fixture/new"
if remove_path "$fixture/old"; then
    echo 'stale checkout path was accepted' >&2
    exit 1
fi
test -d "$fixture/new"
git show-ref --quiet --verify refs/heads/moved
printf 'Rex Worktrunk removal contract passed\n'
