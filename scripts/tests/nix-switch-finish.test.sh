#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
finish="$root/scripts/nix-switch-finish.sh"

fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/gen1" "$fixture/gen2"
gen1=$(readlink -f "$fixture/gen1")
gen2=$(readlink -f "$fixture/gen2")
ln -s "$gen1" "$fixture/system-1-link"
ln -s "$gen2" "$fixture/system-2-link"

cat >"$fixture/bin/nix" <<'STUB'
#!/bin/sh
printf 'nix %s\n' "$*" >>"$NIX_LOG"
if [ "$1 $2" = "store diff-closures" ]; then
    printf 'hello: 1.0 → 1.1\n'
    printf 'newpkg: ∅ → 2.0, 2 MiB\n'
    printf 'oldpkg: 1.0 → ∅, -2 MiB\n'
    printf 'codex: -10.0 KiB\n'
    exit 0
fi
exit 2
STUB
cat >"$fixture/bin/nix-collect-garbage" <<'STUB'
#!/bin/sh
printf 'nix-collect-garbage %s\n' "$*" >>"$NIX_LOG"
printf 'deleting old generations\n'
printf '42 store paths deleted, 7 MiB freed\n'
exit 0
STUB
chmod +x "$fixture/bin/nix" "$fixture/bin/nix-collect-garbage"

run() {
    : >"$fixture/nix.log"
    PATH="$fixture/bin:$PATH" NIX_LOG="$fixture/nix.log" bash "$finish" "$@"
}

# Changed generation: diff is shown and GC keeps a 3-day rollback window.
ln -sfn "$fixture/system-2-link" "$fixture/system"
out=$(run "$fixture/system" "$gen1" "$fixture/system-1-link")
grep -Fxq '    hello: 1.0 → 1.1' <<<"$out" || { echo "missing version change: $out" >&2; exit 1; }
grep -Fxq '  Added (1):' <<<"$out" || { echo "missing added section: $out" >&2; exit 1; }
grep -Fxq '    newpkg: ∅ → 2.0, 2 MiB' <<<"$out" || { echo "missing added package: $out" >&2; exit 1; }
grep -Fxq '  Removed (1):' <<<"$out" || { echo "missing removed section: $out" >&2; exit 1; }
grep -Fxq '    oldpkg: 1.0 → ∅, -2 MiB' <<<"$out" || { echo "missing removed package: $out" >&2; exit 1; }
grep -Fxq '    codex: -10.0 KiB' <<<"$out" || { echo "missing size-only change: $out" >&2; exit 1; }
grep -Fxq '42 store paths deleted, 7 MiB freed' <<<"$out" || { echo "missing GC summary: $out" >&2; exit 1; }
grep -Fq 'nix store diff-closures ' "$fixture/nix.log" || { echo "diff was not called" >&2; exit 1; }
grep -Fxq 'nix-collect-garbage --delete-older-than 3d' "$fixture/nix.log" \
    || { echo "GC did not preserve the 3-day rollback window: $(cat "$fixture/nix.log")" >&2; exit 1; }
if grep -Fq -- ' -d' "$fixture/nix.log"; then
    echo "GC used -d and would delete the previous generation" >&2
    exit 1
fi

# Unchanged generation: no closure diff is attempted.
ln -sfn "$fixture/system-2-link" "$fixture/system"
out=$(run "$fixture/system" "$gen2" "$fixture/system-2-link")
grep -Fxq 'System generation unchanged.' <<<"$out" || { echo "unexpected unchanged output: $out" >&2; exit 1; }
if grep -Fq 'store diff-closures' "$fixture/nix.log"; then
    echo "diff ran for an unchanged generation" >&2
    exit 1
fi

# GC failure is reported but does not fail an otherwise successful switch.
cat >"$fixture/bin/nix" <<'STUB'
#!/bin/sh
if [ "$1 $2" = "store diff-closures" ]; then exit 0; fi
exit 2
STUB
cat >"$fixture/bin/nix-collect-garbage" <<'STUB'
#!/bin/sh
echo 'permission denied' >&2
exit 1
STUB
chmod +x "$fixture/bin/nix" "$fixture/bin/nix-collect-garbage"
ln -sfn "$fixture/system-2-link" "$fixture/system"
out=$(run "$fixture/system" "$gen1" "$fixture/system-1-link" 2>&1)
grep -Fq 'some store paths may remain' <<<"$out" || { echo "GC failure was not reported: $out" >&2; exit 1; }

printf 'Nix switch finish checks passed\n'
