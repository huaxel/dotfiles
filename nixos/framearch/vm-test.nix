# Boot smoke test for the framearch *system* layer (flake output
# `nixosConfigurations.framearch-vm`).
#
# It boots the same modules the install uses, with three deliberate
# differences, so a headless run answers "does the system come up and do the
# units exist?" without pretending to test hardware:
#
#   * Home Manager is stripped (the flake does that): activation needs the sops
#     age key, and a missing key says nothing about the system layer.
#   * SDDM is off: a VM has no seat, so autologin would fail for reasons that
#     are not defects. The niri/SDDM path is verified on the real boot.
#   * QEMU's default filesystems replace this host's by-partlabel mounts, so
#     the test never touches (or needs) the real disks.
#
# Expected failures inside the VM, by design: memoryfield-embed (no tailnet, so
# it must fail closed) and halo-box (no /opt artifact in the image).
{ config, lib, pkgs, ... }:

{
  imports = [ ./default.nix ];

  services.displayManager.sddm.enable = lib.mkForce false;
  services.displayManager.autoLogin.enable = lib.mkForce false;
  # virtio disks expose no SMART data, so smartd always fails here; it is
  # verified on the real NVMe instead.
  services.smartd.enable = lib.mkForce false;

  # This nixpkgs moved the QEMU options out of the default module list: they
  # live in the `vmVariant` sub-configuration that `system.build.vm` extends.
  virtualisation.vmVariant.virtualisation = {
    memorySize = 4096;
    cores = 4;
    # No graphics window; the serial console is where the report goes.
    graphics = false;
    diskSize = 4096;
  };

  # One report on the serial console, then the runner can grep for the end
  # marker instead of waiting for a login prompt that never comes.
  systemd.services.smoke-report = {
    description = "Report boot state on the serial console";
    wantedBy = [ "multi-user.target" ];
    after = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      # 75s: memoryfield-embed retries tailnet discovery for 60s before giving
      # up, and a restarted unit is what the report must see.
      sleep 75
      fail=0
      check() {
        if "$@" >/dev/null 2>&1; then
          echo "ok: $*"
        else
          echo "FAIL: $*"
          fail=1
        fi
      }
      not_listening() {
        if ${pkgs.iproute2}/bin/ss -ltn | grep -q ":$1 "; then
          echo "FAIL: port $1 is listening"
          fail=1
        else
          echo "ok: port $1 is closed"
        fi
      }
      {
        echo "=== FRAMEARCH-VM-SMOKE ==="
        grep PRETTY_NAME /etc/os-release
        echo "--- expected services enabled ---"
        check systemctl is-enabled --quiet tailscaled
        check systemctl is-enabled --quiet samba-smbd
        check systemctl is-enabled --quiet sshd
        check systemctl is-enabled --quiet llama-http-forward
        echo "--- power, memory and scheduling (CachyOS parity) ---"
        check systemctl is-active --quiet earlyoom
        check systemctl is-active --quiet ananicy-cpp
        check systemctl is-enabled --quiet cpufreq
        echo "--- fail-closed checks ---"
        not_listening 8001   # no tailnet -> embedding endpoint must stay dark
        not_listening 8000   # no /opt artifact -> no router
        # halo-box has no /opt artifact in the image, and the Actions runners
        # need ~/actions-runner-* state that a fresh VM home does not have.
        echo "--- failed units (halo-box and the runners are expected) ---"
        systemctl --failed --no-pager --no-legend || true
        echo "--- remote-trial watchdog (no SSH here, so it must choose the fallback) ---"
        trial_out=$(/run/current-system/sw/bin/nixos-remote-trial --dry-run 2>&1)
        echo "$trial_out"
        if echo "$trial_out" | grep -q '^decision=fallback' && ! echo "$trial_out" | grep -qi 'command not found'; then
          echo "ok: watchdog chooses the fallback when no session exists"
        else
          echo "FAIL: watchdog did not choose the fallback cleanly without a session"
          fail=1
        fi
        echo "--- links ---"
        ${pkgs.iproute2}/bin/ip -br addr || true
        echo "result: $([ "$fail" -eq 0 ] && echo PASS || echo FAIL)"
        echo "=== FRAMEARCH-VM-SMOKE-END ==="
      } > /dev/console 2>&1
    '';
  };
}
