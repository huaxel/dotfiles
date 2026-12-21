#!/usr/bin/env bash
# Fixture tests for bin/git-sweep: worktree protection on both sides, dry-run
# no-op, expected-tip leases on remote deletion, a failed checkout refresh, and
# honest reporting.
#
# Every repository and remote is created inside one temporary directory, the
# only permitted transport is `file`, and nothing here reads or writes this
# checkout's own refs, its remotes, or the network. The script under test runs
# with the test's own interpreter (stock /bin/bash where it exists) because
# home/common.nix exposes it by symlink, so its Bash comes from PATH and must
# work on macOS's Bash 3.2.
set -euo pipefail

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
dump() { sed 's/^/    /' "$@" >&2; }

root=$(cd "$(dirname "$0")/../.." && pwd -P)
sweep=$root/bin/git-sweep
[[ -f $sweep ]] || fail "git-sweep not found at $sweep"
if [[ -x /bin/bash ]]; then bash_bin=/bin/bash; else bash_bin=$(command -v bash); fi
real_git=$(command -v git)
case $real_git in /*) ;; *) fail "fixture needs an absolute git path, got $real_git" ;; esac

# Isolation happens before the fixture's first Git command. An inherited Git
# environment silently redirects the parts of the fixture: GIT_DIR,
# GIT_WORK_TREE, GIT_COMMON_DIR and GIT_INDEX_FILE move the repository and the
# index, GIT_OBJECT_DIRECTORY, GIT_ALTERNATE_OBJECT_DIRECTORIES and
# GIT_QUARANTINE_PATH move the object store, GIT_CONFIG_GLOBAL, GIT_CONFIG_SYSTEM,
# GIT_CONFIG, GIT_CONFIG_COUNT/KEY_n/VALUE_n and GIT_CONFIG_PARAMETERS inject
# configuration, and GIT_TEMPLATE_DIR installs template hooks into every
# repository created here. Clearing by name covers all of those and any future
# GIT_* override; only the fixture's own values are set afterwards. The prefix
# expansion replaces `compgen -v`, which nixpkgs' bash is built without: inside
# `nix develop .#ci` it listed nothing and an inherited GIT_DIR broke the fixture.
for inherited in ${!GIT_*}; do unset "$inherited" || true; done

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
work=$(cd "$work" && pwd -P)
# Never run the fixture inside whatever repository the caller stood in: a bare
# cwd would add that repository's local config to the fixture's own commands and
# to the script under test.
cd "$work"

# Test-local identity and config; the fixture never sees a system or user config
# and cannot reach a network transport even if a command asks for one.
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" GIT_CONFIG_NOSYSTEM=1
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
mkdir -p "$HOME" "$XDG_CONFIG_HOME"

# The fixture's own git shim goes on PATH below, so a "real" git that resolves
# its implementation through PATH calls straight back into that shim and the run
# never ends. macOS's /usr/bin/git is exactly that shape: an xcselect stub that
# execs `xcrun git`, and xcrun resolves git through PATH — which is why the
# devShell pins a real git. Probe the behaviour instead of guessing at paths,
# and stop with a diagnosis rather than hanging.
probe=$work/real-git-probe
mkdir -p "$probe"
cat >"$probe/git" <<'PROBE'
#!/usr/bin/env bash
count=$(cat "$GIT_SWEEP_PROBE_COUNT" 2>/dev/null || echo 0)
count=$((count + 1))
printf '%s\n' "$count" >"$GIT_SWEEP_PROBE_COUNT"
if ((count > 3)); then exit 1; fi
exec "$GIT_SWEEP_PROBE_REAL" "$@"
PROBE
chmod +x "$probe/git"
GIT_SWEEP_PROBE_COUNT=$work/probe.count GIT_SWEEP_PROBE_REAL=$real_git \
  PATH=$probe:$PATH "$real_git" --version >/dev/null 2>&1 || true
if [[ -s $work/probe.count ]]; then
  fail "fixture git re-resolves through PATH: $real_git (install a git that runs its own binary)"
fi
rm -rf -- "$probe" "$work/probe.count"

git config --global user.name Fixture
git config --global user.email fixture@example.com
git config --global init.defaultBranch main
git config --global commit.gpgsign false
git config --global tag.gpgsign false
git config --global core.hooksPath /dev/null
git config --global protocol.allow never
git config --global protocol.file.allow always
git config --global gc.auto 0

# Guard: the fixture must see configuration it wrote itself and nothing else.
# Git on Windows reports origins as file:C:/... while $work is the MSYS form, so
# accept both spellings of the fixture root.
work_win=$(if command -v cygpath >/dev/null 2>&1; then cygpath -m "$work"; else printf '%s' "$work"; fi)
while IFS= read -r origin; do
  case $origin in
    "file:$work/"*|"file:$work_win/"*) ;;
    *) fail "fixture configuration escapes the fixture: $origin" ;;
  esac
done < <(git config --list --show-origin | cut -f1 | LC_ALL=C sort -u)

# The shim perturbs the scratch fixture at a chosen moment, standing in for a
# change that lands between git-sweep's classification and its apply phase.
shim_dir=$work/shim
mkdir -p "$shim_dir"
cat >"$shim_dir/git" <<'SHIM'
#!/usr/bin/env bash
# Fixture-only git shim. Modes:
#   remote-advance  move the bare remote's topic tip from a second clone, leaving
#                   the tested repository's tracking ref stale
#   local-drift     move a retire candidate's local tip right after the
#                   apply-phase worktree refresh, and check another candidate out
#                   at the moment the script asks Git to delete it
#   hide-remote     make the post-delete verification ls-remote fail
#   break-worktree  fail the N-th `worktree list`, so the run has to stop with no
#                   trustworthy set of checkouts instead of treating the failure
#                   as "nothing is checked out"
set -uo pipefail
real=${GIT_SWEEP_REAL_GIT:-}
state=${GIT_SWEEP_TEST_STATE:-}
repo=${GIT_SWEEP_TEST_REPO:-}
mode=${GIT_SWEEP_TEST_INJECT:-}

is_push=0 is_ls_remote=0 is_wt_list=0 is_branch=0
prev=''
for arg in "$@"; do
  case $arg in
    push) is_push=1 ;;
    ls-remote) is_ls_remote=1 ;;
    branch) is_branch=1 ;;
  esac
  if [[ $prev == worktree && $arg == list ]]; then is_wt_list=1; fi
  prev=$arg
done

case $mode in
  remote-advance)
    if ((is_push)) && [[ ! -e $state/push-injected ]]; then
      : >"$state/push-injected"
      "$real" -C "$GIT_SWEEP_TEST_ADVANCER" push --quiet origin \
        refs/heads/topic:refs/heads/topic
    fi
    ;;
  local-drift)
    if ((is_wt_list)); then
      seen=1
      [[ -f $state/wt-list ]] && seen=$(( $(wc -l <"$state/wt-list") + 1 ))
      printf '%s\n' "$seen" >>"$state/wt-list"
      # The second listing is the apply-phase protection refresh: the last
      # deterministic point after classification and before any deletion.
      if ((seen == 2)); then
        tip=$("$real" -C "$repo" rev-parse refs/heads/drift)
        moved=$("$real" -C "$repo" commit-tree refs/heads/drift^{tree} \
          -p "$tip" -m 'late local commit')
        "$real" -C "$repo" update-ref refs/heads/drift "$moved" "$tip"
        printf '%s\n' "$moved" >"$state/drift-sha"
      fi
    elif ((is_branch)) && [[ ! -e $state/worktree-injected ]]; then
      # Git's own worktree check has to be what saves this branch, which is why
      # the checkout appears only as the delete command is issued.
      : >"$state/worktree-injected"
      "$real" -C "$repo" worktree add --quiet "$state/wt-shelved" shelved
    fi
    ;;
  hide-remote)
    if ((is_ls_remote)) && [[ ! -e $state/remote-hidden ]]; then
      : >"$state/remote-hidden"
      mv "${GIT_SWEEP_TEST_REMOTE:-}" "${GIT_SWEEP_TEST_REMOTE:-}.gone"
    fi
    ;;
  break-worktree)
    if ((is_wt_list)); then
      seen=1
      [[ -f $state/wt-list ]] && seen=$(( $(wc -l <"$state/wt-list") + 1 ))
      printf '%s\n' "$seen" >>"$state/wt-list"
      if ((seen >= ${GIT_SWEEP_TEST_WT_LIST_FAIL_AT:-1})); then
        printf 'fatal: cannot read the worktree list\n' >&2
        exit 128
      fi
    fi
    ;;
esac

exec "$real" "$@"
SHIM
chmod +x "$shim_dir/git"
# The shim must delegate to the real Git, never to itself or to another wrapper.
[[ -x $real_git ]] || fail "fixture git is not executable: $real_git"
case $real_git in "$shim_dir"/*) fail "fixture git resolves into the shim: $real_git" ;; esac

expect_row() {  # $1 = output file, $2 = ERE
  grep -Eq -- "$2" "$1" && return 0
  printf 'FAIL: no row matching /%s/\n' "$2" >&2
  dump "$1"
  exit 1
}
refute_row() {  # $1 = output file, $2 = ERE
  if grep -Eq -- "$2" "$1"; then
    printf 'FAIL: unexpected row matching /%s/\n' "$2" >&2
    dump "$1"
    exit 1
  fi
}
ref_exists() { git -C "$repo" show-ref --quiet --verify "$1"; }
ref_snapshot() { git -C "$repo" for-each-ref --format='%(refname) %(objectname)' | LC_ALL=C sort; }
remote_heads() { git ls-remote --heads "$remote" | LC_ALL=C sort; }
remote_has() { git ls-remote --heads "$remote" "refs/heads/$1" | grep . >/dev/null; }

# new_case NAME: a bare remote and a work clone, both inside the fixture.
new_case() {
  case_dir=$work/$1
  repo=$case_dir/work
  remote=$case_dir/remote.git
  mkdir -p "$case_dir"
  case $case_dir in "$work"/*) ;; *) fail "case directory escaped the fixture: $case_dir" ;; esac
  git init --quiet --bare "$remote"
  git init --quiet -b main "$repo"
  git -C "$repo" remote add origin "$remote"
  printf 'base\n' >"$repo/base.txt"
  git -C "$repo" add base.txt
  git -C "$repo" commit --quiet -m base
  git -C "$repo" push --quiet origin HEAD:refs/heads/main
  printf 'fixture %s ready\n' "$1"
}

commit_on() {  # $1 = branch, $2 = file, $3 = content, $4 = message
  git -C "$repo" checkout --quiet -B "$1" main
  printf '%s\n' "$3" >"$repo/$2"
  git -C "$repo" add -- "$2"
  git -C "$repo" commit --quiet -m "$4"
}

# Landed by merge, so the tip is an ancestor of the base.
land_merged() {
  commit_on "$1" "$1.txt" "$1 work" "$1 work"
  git -C "$repo" checkout --quiet main
  git -C "$repo" merge --quiet --no-ff -m "merge $1" "$1"
}

# Landed by squash, so merging it into the base would not change the base tree.
land_squashed() {
  commit_on "$1" "$1.txt" "$1 work" "$1 work"
  git -C "$repo" checkout --quiet main
  git -C "$repo" merge --quiet --squash "$1" >/dev/null
  git -C "$repo" commit --quiet -m "squash $1"
}

publish() {  # push the base and the named branches, then refresh tracking refs
  local branch
  git -C "$repo" push --quiet origin refs/heads/main:refs/heads/main
  for branch in "$@"; do
    git -C "$repo" push --quiet origin "refs/heads/$branch:refs/heads/$branch"
  done
  git -C "$repo" fetch --quiet --prune origin
}

# ── 1. Classification, worktree protection on both sides, dry-run no-op ──────

new_case rows
land_merged merged
land_squashed squashed
commit_on unique unique.txt 'unique work' 'unique work'
git -C "$repo" checkout --quiet main
land_merged checked
git -C "$repo" worktree add --quiet "$case_dir/wt-checked" checked
publish merged squashed unique checked

before=$(ref_snapshot)
heads_before=$(remote_heads)
out=$case_dir/out.txt err=$case_dir/err.txt
"$bash_bin" "$sweep" -C "$repo" --no-fetch >"$out" 2>"$err" \
  || { dump "$out" "$err"; fail 'dry run exited nonzero'; }

# A branch checked out in a worktree is untouchable on both sides: deleting its
# remote copy hides work that a checkout is still standing on.
expect_row "$out" '^skip[[:space:]]+local[[:space:]]+checked[[:space:]]+in-worktree'
expect_row "$out" '^skip[[:space:]]+remote[[:space:]]+checked[[:space:]]+in-worktree'
refute_row "$out" '^retire[[:space:]]+remote[[:space:]]+checked'
expect_row "$out" '^retire[[:space:]]+local[[:space:]]+merged[[:space:]]+merged'
expect_row "$out" '^retire[[:space:]]+local[[:space:]]+squashed[[:space:]]+contained'
expect_row "$out" '^keep[[:space:]]+local[[:space:]]+unique[[:space:]]+1-unique-commit'
expect_row "$out" '^retire[[:space:]]+remote[[:space:]]+merged[[:space:]]+merged'
expect_row "$out" '^retire[[:space:]]+remote[[:space:]]+squashed[[:space:]]+contained'
expect_row "$out" '^keep[[:space:]]+remote[[:space:]]+unique[[:space:]]+1-unique-commit'
grep -q 'dry run:' "$out" || { dump "$out"; fail 'dry run did not say so'; }

# --no-fetch means nothing at all may move, tracking refs included.
[[ $(ref_snapshot) == "$before" ]] || { dump "$out"; fail '--no-fetch dry run changed local refs'; }
[[ $(remote_heads) == "$heads_before" ]] || fail '--no-fetch dry run changed the remote'

# The default dry run may refresh remote-tracking refs, never branch refs.
before=$(ref_snapshot)
"$bash_bin" "$sweep" -C "$repo" >"$out" 2>"$err" \
  || { dump "$out" "$err"; fail 'fetching dry run exited nonzero'; }
[[ $(ref_snapshot) == "$before" ]] || { dump "$out"; fail 'default dry run changed local refs'; }
[[ $(remote_heads) == "$heads_before" ]] || fail 'default dry run changed the remote'
expect_row "$out" '^skip[[:space:]]+remote[[:space:]]+checked[[:space:]]+in-worktree'

# ── 2. Apply: protected rows survive, landed rows go, recovery SHAs match ─────

new_case apply
land_merged merged
land_squashed squashed
commit_on unique unique.txt 'unique work' 'unique work'
git -C "$repo" checkout --quiet main
land_merged checked
git -C "$repo" worktree add --quiet "$case_dir/wt-checked" checked
publish merged squashed unique checked
merged_sha=$(git -C "$repo" rev-parse refs/heads/merged)
squashed_sha=$(git -C "$repo" rev-parse refs/heads/squashed)
checked_sha=$(git -C "$repo" rev-parse refs/heads/checked)

out=$case_dir/out.txt err=$case_dir/err.txt
"$bash_bin" "$sweep" -C "$repo" --no-fetch --apply >"$out" 2>"$err" \
  || { dump "$out" "$err"; fail 'apply exited nonzero on a clean fixture'; }

# Recovery SHAs are the tips that were classified, not whatever a later read saw.
grep -Fxq "  local merged $merged_sha" "$out" || { dump "$out"; fail 'local recovery SHA mismatch'; }
grep -Fxq "  local squashed $squashed_sha" "$out" || { dump "$out"; fail 'local recovery SHA mismatch'; }
grep -Fxq "  origin merged $merged_sha" "$out" || { dump "$out"; fail 'remote recovery SHA mismatch'; }
grep -Fq 'confirmed with ls-remote: 2 remote branch(es) gone' "$out" \
  || { dump "$out"; fail 'apply did not confirm the remote deletions'; }

ref_exists refs/heads/merged && fail 'merged branch survived apply'
ref_exists refs/heads/squashed && fail 'squashed branch survived apply'
ref_exists refs/heads/unique || fail 'unique branch was deleted'
ref_exists refs/heads/checked || fail 'checked-out branch was deleted'
[[ -d $case_dir/wt-checked ]] || fail 'checked-out worktree was removed'
[[ $(git -C "$repo" rev-parse refs/heads/checked) == "$checked_sha" ]] \
  || fail 'checked-out branch tip changed'
remote_has merged && fail 'merged remote branch survived apply'
remote_has squashed && fail 'squashed remote branch survived apply'
remote_has unique || fail 'unique remote branch was deleted'
remote_has checked || fail 'checked-out branch was deleted on the remote'

# ── 3. Apply with nothing deletable: exit 0, nothing touched ────────────────

new_case protected
land_merged checked
git -C "$repo" worktree add --quiet "$case_dir/wt-checked" checked
publish checked
before=$(ref_snapshot)
out=$case_dir/out.txt err=$case_dir/err.txt
"$bash_bin" "$sweep" -C "$repo" --no-fetch --apply >"$out" 2>"$err" \
  || { dump "$out" "$err"; fail 'apply exited nonzero with only protected rows'; }
expect_row "$out" '^retire:[[:space:]]+0 local, 0 remote'
expect_row "$out" '^skip[[:space:]]+remote[[:space:]]+checked[[:space:]]+in-worktree'
[[ $(ref_snapshot) == "$before" ]] || fail 'protected apply changed local refs'
remote_has checked || fail 'protected apply deleted the remote branch'

new_case unique-only
commit_on unique unique.txt 'unique work' 'unique work'
git -C "$repo" checkout --quiet main
publish unique
out=$case_dir/out.txt err=$case_dir/err.txt
"$bash_bin" "$sweep" -C "$repo" --no-fetch --apply >"$out" 2>"$err" \
  || { dump "$out" "$err"; fail 'apply exited nonzero with only keep rows'; }
expect_row "$out" '^retire:[[:space:]]+0 local, 0 remote'
ref_exists refs/heads/unique || fail 'unique branch was deleted'
remote_has unique || fail 'unique remote branch was deleted'

# ── 4. Remote moved after classification: lease rejects, new tip survives ────

new_case lease
land_merged topic
publish topic
# A second clone holds the commit that will land on the remote mid-apply. The
# tested repository never fetches it, so its tracking ref stays stale.
git clone --quiet "$remote" "$case_dir/advancer"
git -C "$case_dir/advancer" checkout --quiet topic
printf 'late\n' >"$case_dir/advancer/late.txt"
git -C "$case_dir/advancer" add late.txt
git -C "$case_dir/advancer" commit --quiet -m 'topic moved'
advanced=$(git -C "$case_dir/advancer" rev-parse HEAD)

state=$case_dir/state
mkdir -p "$state"
out=$case_dir/out.txt err=$case_dir/err.txt
status=0
PATH=$shim_dir:$PATH GIT_SWEEP_TEST_INJECT=remote-advance GIT_SWEEP_REAL_GIT=$real_git \
  GIT_SWEEP_TEST_STATE=$state GIT_SWEEP_TEST_REPO=$repo GIT_SWEEP_TEST_REMOTE=$remote \
  GIT_SWEEP_TEST_ADVANCER=$case_dir/advancer \
  "$bash_bin" "$sweep" -C "$repo" --no-fetch --apply >"$out" 2>"$err" || status=$?

[[ -e $state/push-injected ]] || fail 'fixture never ran the pre-push injection'
((status != 0)) || { dump "$out" "$err"; fail 'apply claimed success after the remote moved'; }
[[ $(git ls-remote --heads "$remote" refs/heads/topic | cut -f1) == "$advanced" ]] \
  || { dump "$out" "$err"; fail 'the moved remote tip did not survive'; }
grep -q 'delete push rejected or unconfirmed' "$err" || { dump "$err"; fail 'no rejection report'; }
refute_row "$out" 'confirmed with ls-remote'

# ── 5. Local tip and checkout changed after classification: both preserved ───

new_case drift
land_merged drift
land_merged shelved
publish drift shelved
drift_sha=$(git -C "$repo" rev-parse refs/heads/drift)

state=$case_dir/state
mkdir -p "$state"
out=$case_dir/out.txt err=$case_dir/err.txt
status=0
PATH=$shim_dir:$PATH GIT_SWEEP_TEST_INJECT=local-drift GIT_SWEEP_REAL_GIT=$real_git \
  GIT_SWEEP_TEST_STATE=$state GIT_SWEEP_TEST_REPO=$repo GIT_SWEEP_TEST_REMOTE=$remote \
  "$bash_bin" "$sweep" -C "$repo" --no-fetch --apply >"$out" 2>"$err" || status=$?

[[ -s $state/drift-sha ]] || fail 'fixture never ran the mid-apply local injection'
[[ -e $state/worktree-injected ]] || fail 'fixture never ran the checkout injection'
((status != 0)) || { dump "$out" "$err"; fail 'apply claimed success after a local tip moved'; }
[[ $(git -C "$repo" rev-parse refs/heads/drift) == "$(cat "$state/drift-sha")" ]] \
  || { dump "$out" "$err"; fail 'the moved local tip did not survive'; }
[[ $(git -C "$repo" rev-parse refs/heads/drift) != "$drift_sha" ]] \
  || fail 'the moved local tip was not actually moved'
ref_exists refs/heads/shelved || fail 'a branch checked out mid-apply was deleted'
# The remote copy of a branch a checkout stands on has to survive as well.
remote_has shelved || { dump "$out" "$err"; fail 'the remote of a checked-out branch was deleted'; }
grep -q 'tip moved from' "$err" || { dump "$err"; fail 'no moved-tip report'; }
grep -q 'git refused to delete it' "$err" || { dump "$err"; fail 'no worktree-refusal report'; }
grep -q 'origin/shelved: checked out in a worktree since the scan' "$err" \
  || { dump "$err"; fail 'no post-injection worktree report'; }
refute_row "$out" 'confirmed with ls-remote'

# ── 6. Verification command failure is reported, not read as absence ─────────

new_case verify
land_merged topic
publish topic

state=$case_dir/state
mkdir -p "$state"
out=$case_dir/out.txt err=$case_dir/err.txt
status=0
PATH=$shim_dir:$PATH GIT_SWEEP_TEST_INJECT=hide-remote GIT_SWEEP_REAL_GIT=$real_git \
  GIT_SWEEP_TEST_STATE=$state GIT_SWEEP_TEST_REPO=$repo GIT_SWEEP_TEST_REMOTE=$remote \
  "$bash_bin" "$sweep" -C "$repo" --no-fetch --apply >"$out" 2>"$err" || status=$?

[[ -e $state/remote-hidden ]] || fail 'fixture never hid the remote'
((status != 0)) || { dump "$out" "$err"; fail 'a failed verification claimed success'; }
grep -q 'could not verify' "$err" || { dump "$err"; fail 'a failed verification was not reported'; }
refute_row "$out" 'confirmed with ls-remote'

# ── 7. An unreadable worktree list stops the run before any deletion ─────────

# The apply-phase refresh is the last thing before the first delete, so failing
# it makes "unknown" have to mean "stop", not "nothing is checked out". With no
# trustworthy allow-set every branch would otherwise look deletable.
new_case refresh
land_merged merged
land_squashed squashed
publish merged squashed
before=$(ref_snapshot)
heads_before=$(remote_heads)

state=$case_dir/state
mkdir -p "$state"
out=$case_dir/out.txt err=$case_dir/err.txt
status=0
PATH=$shim_dir:$PATH GIT_SWEEP_TEST_INJECT=break-worktree GIT_SWEEP_TEST_WT_LIST_FAIL_AT=2 \
  GIT_SWEEP_REAL_GIT=$real_git GIT_SWEEP_TEST_STATE=$state GIT_SWEEP_TEST_REPO=$repo \
  GIT_SWEEP_TEST_REMOTE=$remote \
  "$bash_bin" "$sweep" -C "$repo" --no-fetch --apply >"$out" 2>"$err" || status=$?

(( $(wc -l <"$state/wt-list") >= 2 )) || fail 'fixture never failed an apply-phase refresh'
((status != 0)) || { dump "$out" "$err"; fail 'a failed refresh claimed success'; }
grep -q 'cannot read the worktree list' "$err" || { dump "$err"; fail 'no refresh diagnostic'; }
[[ $(ref_snapshot) == "$before" ]] || { dump "$out" "$err"; fail 'a failed refresh changed local refs'; }
[[ $(remote_heads) == "$heads_before" ]] || { dump "$out" "$err"; fail 'a failed refresh changed the remote'; }
ref_exists refs/heads/merged || fail 'merged was deleted after a failed refresh'
ref_exists refs/heads/squashed || fail 'squashed was deleted after a failed refresh'
remote_has merged || fail 'merged was deleted on the remote after a failed refresh'
remote_has squashed || fail 'squashed was deleted on the remote after a failed refresh'
refute_row "$out" 'confirmed with ls-remote'

printf 'git-sweep fixture contract passed (%s)\n' "$("$bash_bin" -c "echo \$BASH_VERSION")"
