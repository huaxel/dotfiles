#!/usr/bin/env bash
# Contract test for `just check-nix`: every required Nix step must gate the
# success banner, and profiles must reach the native build as real arguments.
# Runs the real recipe against a stub `nix` first on PATH, so this never
# evaluates the flake, contacts the daemon, or builds a derivation.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)

# This fixture exists to exercise the `check-nix` recipe, so a missing runner is
# a failure rather than a skip: skipping would report a green gate that never
# ran.
if ! command -v just >/dev/null 2>&1; then
  echo "FAIL: just is required to exercise the check-nix recipe but is not on PATH" >&2
  exit 1
fi
just=$(command -v just)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

stub_bin="$tmp/bin"
log="$tmp/nix.log"
mkdir -p "$stub_bin"

# The stub decides by subcommand and records one log line per invocation: the
# subcommand first, then one TAB-delimited field per remaining argv entry. The
# delimiter keeps argument boundaries intact, so an invocation that joins every
# profile into a single argument records one field instead of four and cannot
# pass the exact comparisons below. No argument this recipe passes contains a
# TAB or a newline, which is what makes the format stable.
cat > "$stub_bin/nix" <<'STUB'
#!/usr/bin/env bash
sub=${1:-}
{
  printf '%s' "$sub"
  for arg in "${@:2}"; do printf '\t%s' "$arg"; done
  printf '\n'
} >> "${NIX_STUB_LOG:?}"
case "$sub" in
  flake) exit "${NIX_STUB_FLAKE_STATUS:-0}" ;;
  eval)
    status=${NIX_STUB_EVAL_STATUS:-0}
    [[ "$status" -eq 0 ]] || exit "$status"
    printf '%s' "${NIX_STUB_SYSTEM-aarch64-darwin}"
    ;;
  build) exit "${NIX_STUB_BUILD_STATUS:-0}" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$stub_bin/nix"

banner='Nix flake checks and native Home Manager builds pass'
out=''
status=0

# One recipe run. Stub statuses and system arrive as VAR=value arguments, so
# no stub setting leaks into the next case.
run_check() {
  : > "$log"
  set +e
  out=$(env "NIX_STUB_LOG=$log" "PATH=$stub_bin:$PATH" "$@" \
    "$just" --justfile "$root/justfile" check-nix 2>&1)
  status=$?
  set -e
}

fail() {
  printf 'FAIL: %s\n--- recipe output ---\n%s\n--- nix calls (<TAB> marks an argv boundary) ---\n%s\n' \
    "$1" "$out" "$(sed 's/\t/<TAB>/g' "$log")" >&2
  exit 1
}

# How many invocations began with this space-separated phrase of leading argv.
count_calls() {
  local phrase=${1// /$'\t'}
  awk -v p="$phrase" '
    index($0, p) == 1 && (length($0) == length(p) || substr($0, length(p) + 1, 1) == "\t") { n++ }
    END { print n + 0 }
  ' "$log"
}

# The arguments of every `build` invocation, one argv per line, TAB separated.
build_argvs() {
  local line
  while IFS= read -r line; do
    case "$line" in
      build) printf '\n' ;;
      build$'\t'*) printf '%s\n' "${line#build$'\t'}" ;;
    esac
  done < "$log"
}

# The expected argv for `nix build`, given the profile names, TAB separated.
expected_build_argv() {
  local argv=() profile
  for profile in "$@"; do
    argv+=(".#homeConfigurations.\"$profile\".activationPackage")
  done
  argv+=(--no-link --quiet)
  local IFS=$'\t'
  printf '%s' "${argv[*]}"
}

assert_nonzero() { [[ "$status" -ne 0 ]] || fail "$1: expected a nonzero exit, got 0"; }
assert_zero() { [[ "$status" -eq 0 ]] || fail "$1: expected exit 0, got $status"; }
assert_banner() { [[ "$out" == *"$banner"* ]] || fail "$1: missing the success banner"; }
assert_no_banner() { [[ "$out" != *"$banner"* ]] || fail "$1: printed the success banner"; }
assert_says() { [[ "$out" == *"$1"* ]] || fail "$2: expected output to mention '$1'"; }
assert_called() { [[ "$(count_calls "$1")" -ge 1 ]] || fail "$2: nix $1 was not called"; }
assert_not_called() { [[ "$(count_calls "$1")" -eq 0 ]] || fail "$2: nix $1 must not run"; }

# The native build must run exactly once, with exactly these installables and
# flags: any extra, missing, joined, or split argument fails the comparison.
assert_build_argv() {
  local want=$1 label=$2 got calls
  calls=$(count_calls build)
  [[ "$calls" -eq 1 ]] || fail "$label: expected exactly 1 nix build call, got $calls"
  got=$(build_argvs)
  [[ "$got" == "$want" ]] || fail "$label: native build argv mismatch
  expected (TAB separated): $want
  actual   (TAB separated): $got"
}

# A failed flake check stops the recipe before evaluation and building.
run_check NIX_STUB_FLAKE_STATUS=1
assert_nonzero 'flake check failure'
assert_called 'flake check' 'flake check failure'
assert_not_called eval 'flake check failure'
assert_not_called build 'flake check failure'
assert_no_banner 'flake check failure'

# A failed platform lookup cannot silently substitute an empty system.
run_check NIX_STUB_EVAL_STATUS=1
assert_nonzero 'system lookup failure'
assert_called eval 'system lookup failure'
assert_not_called build 'system lookup failure'
assert_no_banner 'system lookup failure'

# Empty platform output is invalid even when the command exits 0.
run_check NIX_STUB_SYSTEM=
assert_nonzero 'empty system output'
assert_not_called build 'empty system output'
assert_no_banner 'empty system output'

# The native build keeps its own failure check.
run_check NIX_STUB_BUILD_STATUS=1
assert_nonzero 'native build failure'
assert_called build 'native build failure'
assert_no_banner 'native build failure'

# Success on macOS builds the one native profile, as its own argument.
run_check NIX_STUB_SYSTEM=aarch64-darwin
assert_zero 'macOS success'
assert_banner 'macOS success'
assert_build_argv "$(expected_build_argv 'juan@macbook')" 'macOS success'
# Negative control: the recorded argv must be distinguishable from its
# space-joined form, otherwise this fixture could not catch "$*" flattening.
joined='.#homeConfigurations."juan@macbook".activationPackage --no-link --quiet'
[[ "$(build_argvs)" != "$joined" ]] || fail 'macOS success: stub log flattened argv boundaries'

# Success on x86_64 Linux builds every declared host, each as its own argument.
run_check NIX_STUB_SYSTEM=x86_64-linux
assert_zero 'x86_64 Linux success'
assert_banner 'x86_64 Linux success'
assert_build_argv \
  "$(expected_build_argv 'juan@framearch' 'juan@nixos-wsl' 'juan@lenovo-lola' 'juan@acerpepe')" \
  'x86_64 Linux success'

# An unsupported platform stays evaluation-only: no build, banner still shown.
run_check NIX_STUB_SYSTEM=aarch64-linux
assert_zero 'unsupported platform'
assert_banner 'unsupported platform'
assert_says 'evaluation only' 'unsupported platform'
assert_not_called build 'unsupported platform'

# Missing Nix keeps its policy: skip by default, fail with a specific
# diagnostic under CI.
bare_bin="$tmp/bare-bin"
mkdir -p "$bare_bin"
ln -s "$(command -v bash)" "$bare_bin/bash"
set +e
out=$(env -u CI "PATH=$bare_bin" "$just" --justfile "$root/justfile" check-nix 2>&1)
status=$?
set -e
assert_zero 'missing nix outside CI'
assert_says 'nix not installed' 'missing nix outside CI'
set +e
out=$(env CI=true "PATH=$bare_bin" "$just" --justfile "$root/justfile" check-nix 2>&1)
status=$?
set -e
assert_nonzero 'missing nix under CI'
assert_says '❌ nix required in CI' 'missing nix under CI'
assert_no_banner 'missing nix under CI'

printf 'check-nix contract checks passed\n'
