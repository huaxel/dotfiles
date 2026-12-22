# NixOS host on the MacBook Air 13" M5 (Mac17,3 / board j813), using Aurora's
# kernel, firmware, Mesa and audio stack. The Mac's Stage 1 boot chain is
# provisioned by the Aurora Installer; this flake only owns the Linux system
# and user environment. See README.md in this directory for the install order.
{ config, lib, pkgs, ... }:

{
  imports = [ ./hardware.nix ];

  networking.hostName = "macbook-aurora";
  networking.networkmanager.enable = true;

  time.timeZone = "Europe/Brussels";
  i18n.defaultLocale = "en_US.UTF-8";
  console.keyMap = "us";

  # New system; starts at the current unstable version. If this host is later
  # re-pointed at an installer-generated machine.nix, keep that file's value.
  system.stateVersion = "27.05";

  nixpkgs.config.allowUnfree = true;

  # ------------------------------------------------------------------- boot
  # Aurora's installer provisions Stage 1 (m1n1/U-Boot) in the Mac's boot
  # partitions. Userspace still installs GRUB on the EFI partition and
  # regenerates the menu from /boot. These settings mirror
  # aurora.nixosModules.default (modules/aurora.nix in nixos-aurora).
  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true;
    device = "nodev";
    configurationLimit = 10;
    # M5 (T8142) stays off MTE until qualified there; append arm64.nomte to
    # every generated menu entry, as Aurora's default module does.
    extraInstallCommands = ''
      if ${pkgs.coreutils}/bin/tr '\0' '\n' < /proc/device-tree/compatible 2>/dev/null \
          | ${pkgs.gnugrep}/bin/grep -qx 'apple,t8142'; then
        for cfg in ${lib.concatMapStringsSep " " (b: lib.escapeShellArg "${b.path}/grub/grub.cfg") config.boot.loader.grub.mirroredBoots}; do
          ${pkgs.gnused}/bin/sed -i -E '/^[[:space:]]*linux[[:space:]]/{/[[:space:]]arm64\.nomte([[:space:]]|$)/!s/$/ arm64.nomte/}' "$cfg"
        done
      fi
    '';
  };
  boot.loader.efi.canTouchEfiVariables = false;

  # --------------------------------------------------------------- keyboard
  # config-linux/niri/config.kdl expects this layout; harmless before a
  # compositor is configured.
  services.xserver.xkb.extraLayouts.mac_colemak = {
    description = "Colemak for a Mac keyboard with a gb fallback";
    languages = [ "eng" ];
    symbolsFile = ../../config-linux/xkb/symbols/mac_colemak;
  };

  # ------------------------------------------------------------------ users
  # The Aurora image module creates the owner through its first-boot wizard;
  # this flake-declared system does not import that module, so the account is
  # declared here. mutableUsers stays true so the password is set on the
  # machine (console `passwd juan`) and never committed to the repo.
  users.mutableUsers = true;
  users.users.juan = {
    isNormalUser = true;
    uid = 1000;
    description = "Juan Benjumea";
    extraGroups = [
      "wheel"
      "networkmanager"
      "video"
      "render"
      "audio"
      "rfkill"
      "lp"
      "users"
    ];
    shell = pkgs.bashInteractive;
    # Rex and the user services run without an interactive login; macOS uses
    # launchd for the same thing.
    linger = true;
  };
  users.groups.rfkill = { };

  # Console-only tooling for the first boot. The interactive user environment
  # comes from Home Manager (home/common.nix).
  environment.systemPackages = with pkgs; [ git vim ];
}
