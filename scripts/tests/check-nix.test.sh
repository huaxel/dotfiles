#!/usr/bin/env bash
# Nix owns platform selection. Test only our wrapper's flags and failure policy.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
just=$(command -v just)
bin=$(mktemp -d)
trap 'rm -rf "$bin"' EXIT
ln -s "$(command -v bash)" "$bin/bash"
# A missing Nix is optional for local checks, never for strict environments.
run() { PATH="$bin" "$just" --justfile "$root/justfile" check-nix; }
CI=false run
if CI=true run; then echo 'CI passed without Nix' >&2; exit 1; fi

cat >"$bin/nix" <<'STUB'
#!/usr/bin/env bash
[[ $# == 6 && $1 == flake && $2 == check && $3 == --all-systems &&
   $4 == --option && $5 == allow-import-from-derivation && $6 == false ]] || exit 99
exit "${FIXTURE_EXIT:?}"
STUB
chmod +x "$bin/nix"
FIXTURE_EXIT=0 run
status=0; FIXTURE_EXIT=42 run || status=$?
[[ $status == 42 ]] || { echo "Expected Nix's failure, got $status" >&2; exit 1; }
echo 'check-nix wrapper checks passed'
