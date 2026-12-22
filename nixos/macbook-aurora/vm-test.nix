# Boot smoke test for the macbook-aurora host (flake output
# `nixosConfigurations.macbook-aurora-vm`), run headless by `just aurora-vm`.
#
# Same modules as the install, minus what only exists on Apple Silicon. This
# mirrors nixos-aurora's own QEMU checks (checks/aurora-stub-tools.nix): keep
# aurora.hardware.platform at its real default, turn off the Asahi kernel,
# Mesa, speaker stack and firmware extraction. So a PASS answers "do our
# system and Home Manager layers come up on NixOS?", not "does the M5 work".
#
# Also different from the install, by construction of `system.build.vm`:
# QEMU's own disk and direct kernel boot replace the AURORA_* label mounts
# and GRUB, so the test never touches (or needs) a real disk.
#
# Home Manager stays in (unlike framearch-vm): this host is mostly its Home
# Manager profile. Two of its activation steps cannot work in a VM and are
# neutralized below (skill hydration reads git history; sops-nix needs the
# age key). Everything else — package installation, file links, user units —
# is the same as on the Mac.
{ lib, pkgs, ... }:

let
  # The shared profile assumes the checkout lives at ~/dotfiles: it symlinks
  # files out of it and hydrates ~/.claude/skills from its .git. A VM has no
  # clone, so carry a copy of this tree instead. Flake evaluation strips .git,
  # so the copy has files only — see the activation override below. The heavy
  # runtime dirs under pi/agent go: 12 GB of agent sessions, local npm and
  # install trees, and the agent's own checkouts.
  checkout = builtins.path {
    path = ../..;
    name = "dotfiles-checkout";
    filter = path: type:
      # A live git fsmonitor socket in .git/ is not a store object.
      !(lib.hasSuffix ".ipc" path)
      && type != "socket"
      && !(lib.any (heavy: lib.hasInfix heavy path) [
        "/pi/agent/sessions"
        "/pi/agent/install"
        "/pi/agent/npm"
        "/pi/agent/git"
        "/.direnv"
        "/node_modules"
      ]);
  };
in

{
  imports = [ ./default.nix ];

  # Skill hydration reads a pinned commit out of the checkout's .git history,
  # which a flake-source copy cannot contain. It runs on the real hosts on
  # every switch; here it would only test that git is missing.
  home-manager.users.juan.home.activation.claudeSkills = lib.mkForce "";

  # sops-nix starts a user unit that decrypts ~/.config/sops/age/keys.txt.
  # The VM has no key on purpose, so the step would fail for a reason that
  # says nothing about this host; the real machine gets the key restored.
  home-manager.users.juan = {
    home.activation.sops-nix = lib.mkForce "";
    systemd.user.services.sops-nix = lib.mkForce {
      Unit.Description = "sops-nix (disabled in this VM)";
      Service = {
        Type = "oneshot";
        ExecStart = "${pkgs.coreutils}/bin/true";
      };
      Install.WantedBy = [ "default.target" ];
    };
  };

  aurora.hardware = {
    kernel.enable = false;
    graphics.enable = false;
    audio.enable = false;
    firmware.enable = false;
  };

  virtualisation.vmVariant = {
    virtualisation = {
      memorySize = 4096;
      cores = 4;
      graphics = false;
      diskSize = 8192;
    };
    # Throwaway VM only: lets `just aurora-vm interactive` log in on the serial
    # console. The real host keeps mutableUsers and no declared password.
    users.users.juan.initialPassword = "juan";
  };

  # Home Manager activation reads ~/dotfiles; place the tree before it runs.
  systemd.services.vm-dotfiles = {
    description = "Put the dotfiles checkout at ~/dotfiles";
    wantedBy = [ "multi-user.target" ];
    before = [ "home-manager-juan.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ${pkgs.coreutils}/bin/install -d -o juan -g users /home/juan/dotfiles
      ${pkgs.coreutils}/bin/cp -r --no-preserve=mode,ownership ${checkout}/. /home/juan/dotfiles/
      ${pkgs.coreutils}/bin/chown -R juan:users /home/juan/dotfiles
    '';
  };

  systemd.services.smoke-report = {
    description = "Report boot state on the serial console";
    wantedBy = [ "multi-user.target" ];
    after = [ "multi-user.target" "home-manager-juan.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      # Give the lingering user manager time to start its units.
      sleep 20
      fail=0
      check() {
        if "$@" >/dev/null 2>&1; then
          echo "ok: $*"
        else
          echo "FAIL: $*"
          fail=1
        fi
      }
      {
        echo "=== AURORA-VM-SMOKE ==="
        grep PRETTY_NAME /etc/os-release
        echo "--- system layer ---"
        echo "hostname: $(cat /etc/hostname)"
        echo "groups: $(id -nG juan)"
        echo "path: $PATH"
        check test "$(cat /etc/hostname)" = macbook-aurora
        check systemctl is-active --quiet NetworkManager
        if id -nG juan | tr ' ' '\n' | grep -qx wheel; then
          echo "ok: juan in wheel"
        else
          echo "FAIL: juan not in wheel"
          fail=1
        fi
        echo "--- aurora platform module (Apple-only units skip by condition) ---"
        echo "channel: $(cat /etc/aurora/channel)"
        check grep -qx beta /etc/aurora/channel
        # Absolute path: this unit's PATH has no /run/current-system/sw/bin.
        check test -x /run/current-system/sw/bin/aurora-nvram
        check systemctl cat aurora-kbd-light.service
        echo "--- home manager ---"
        systemctl status home-manager-juan.service --no-pager -n 0 || true
        echo "checkout: $(ls -d /home/juan/dotfiles/skills 2>&1)"
        ls -l /home/juan/.config 2>&1 | head -10
        check systemctl is-active --quiet home-manager-juan.service
        check grep -qx juan@macbook-aurora /home/juan/.config/host-profile
        check test -e /home/juan/.config/nushell/config.nu
        check test -x /etc/profiles/per-user/juan/bin/nu
        echo "--- units that fail only for missing Apple hardware ---"
        systemctl --failed --no-pager --no-legend || true
        ${pkgs.systemd}/bin/systemctl --machine=juan@ --user --failed --no-pager --no-legend 2>/dev/null || true
        echo "--- home manager journal ---"
        journalctl -u home-manager-juan.service --no-pager -n 40 2>&1 | tail -40
        echo "result: $([ "$fail" -eq 0 ] && echo PASS || echo FAIL)"
        echo "=== AURORA-VM-SMOKE-END ==="
      } > /dev/console 2>&1
    '';
  };
}
