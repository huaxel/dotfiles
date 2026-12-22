#!/usr/bin/env bash
# Boot nixosConfigurations.macbook-aurora-vm headlessly and print its smoke
# report (see nixos/macbook-aurora/vm-test.nix for what it asserts).
#
#   scripts/aurora-vm.sh                # smoke report, exit 0 on PASS
#   scripts/aurora-vm.sh interactive    # serial-console login (juan / juan)
#
# On aarch64 Linux it runs directly. On macOS it runs the same script inside a
# dedicated Colima profile (Ubuntu arm64 with nested virtualization, so the
# guest VM has real KVM). Nix is installed in that profile once; its store
# lives on the profile's disk, so reruns are incremental.
set -euo pipefail

mode=${1:-smoke}
case "$mode" in smoke | interactive) ;; *)
  echo "usage: $0 [smoke|interactive]" >&2
  exit 2
  ;;
esac

profile=${AURORA_VM_COLIMA_PROFILE:-aurora-vm}
state=${AURORA_VM_STATE:-$HOME/.cache/aurora-vm}

attr=".#nixosConfigurations.macbook-aurora-vm.config.system.build.vm"

# Runs on aarch64 Linux: build the runner, boot it headless, print the report.
run_inside_linux() {
  # Aurora's cache serves the platform tools the VM keeps. Use the cache the
  # host itself declares (aurora.hardware.substituter) instead of a copy.
  local settings subs keys vm runner
  settings=".#nixosConfigurations.macbook-aurora-vm.config.nix.settings"
  subs=$(nix eval --raw "$settings.extra-substituters" --apply 'builtins.concatStringsSep " "')
  keys=$(nix eval --raw "$settings.extra-trusted-public-keys" --apply 'builtins.concatStringsSep " "')
  vm=$(nix build "$attr" --no-link --print-out-paths \
    --option extra-substituters "$subs" \
    --option extra-trusted-public-keys "$keys")

  if [[ "$mode" == interactive ]]; then
    exec "$vm/bin/run-macbook-aurora-vm"
  fi

  # The runner creates <hostname>.qcow2 in the cwd. Keep the image and the
  # console log in $state: outside the checkout, and reused between runs.
  # (run_dir is global: the EXIT trap fires after this function's locals die.)
  mkdir -p "$state"
  run_dir=$(mktemp -d "$state/run.XXXXXX")
  trap 'rm -rf "$run_dir"' EXIT
  cd "$run_dir"
  # A previous run's guest would hold the serial socket and the disk image.
  pkill -f 'run-macbook-aurora-vm' 2>/dev/null || true

  echo "→ booting (serial console → $state/latest.log)"
  "$vm/bin/run-macbook-aurora-vm" >"$state/latest.log" 2>&1 &
  runner=$!
  for _ in $(seq 1 240); do
    grep -q 'AURORA-VM-SMOKE-END' "$state/latest.log" && break
    kill -0 "$runner" 2>/dev/null || break
    sleep 2
  done
  # Scoped to this run's directory: qemu is launched with its image path.
  pkill -f "$run_dir" 2>/dev/null || true
  wait "$runner" 2>/dev/null || true
  if ! grep -q 'AURORA-VM-SMOKE-END' "$state/latest.log"; then
    echo "❌ no smoke report; last console lines:" >&2
    tail -40 "$state/latest.log" >&2
    exit 1
  fi
  sed -n '/AURORA-VM-SMOKE ===/,/AURORA-VM-SMOKE-END/p' "$state/latest.log"
  grep -q 'result: PASS' "$state/latest.log"
  echo "✅ Aurora VM smoke test passed"
}

if [[ "$(uname -s)" == Linux && "$(uname -m)" == aarch64 ]]; then
  run_inside_linux
  exit
fi

if [[ "$(uname -s)" != Darwin ]]; then
  echo "❌ needs aarch64 Linux, or macOS with Colima" >&2
  exit 1
fi

repo=$(git rev-parse --show-toplevel)

if ! colima status -p "$profile" >/dev/null 2>&1; then
  echo "→ starting Colima profile $profile (nested virtualization)"
  colima start -p "$profile" --vm-type vz --nested-virtualization \
    --cpu 6 --memory 14 --disk 80 --runtime docker --activate=false
fi
if ! colima ssh -p "$profile" -- test -c /dev/kvm; then
  echo "❌ /dev/kvm missing in Colima profile $profile; recreate it with --nested-virtualization" >&2
  exit 1
fi

# Provision Nix in the profile once (multi-user install; the profile runs
# systemd). Kept out of the repo: it is a builder VM, not a host config.
if ! colima ssh -p "$profile" -- bash -lc 'command -v nix' >/dev/null 2>&1; then
  echo "→ installing Nix in Colima profile $profile"
  colima ssh -p "$profile" -- bash -lc '
    set -euo pipefail
    if ! command -v xz >/dev/null; then
      sudo apt-get update -qq
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq xz-utils curl
    fi
    curl -fsSL https://nixos.org/nix/install -o /tmp/nix-install.sh
    sudo sh /tmp/nix-install.sh --daemon --yes
    echo "experimental-features = nix-command flakes" | sudo tee /etc/nix/nix.conf >/dev/null
  '
fi

# The checkout is a mounted host directory: git refuses it as untrusted.
colima ssh -p "$profile" -- bash -lc "
  set -euo pipefail
  git config --global --add safe.directory '$repo'
  cd '$repo'
  exec bash scripts/aurora-vm.sh '$mode'
"