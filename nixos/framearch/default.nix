# NixOS system configuration for framearch, the physical workstation that
# currently runs CachyOS. Home Manager still owns the user environment; this
# file owns everything root-owned that used to live in /etc, pacman, and
# hand-written systemd units.
#
# Target state, not yet activated: see docs/nixos-framearch-migration.md for
# the install and rollback procedure.
{ config, lib, pkgs, ... }:

let
  user = "juan";
in
{
  imports = [
    ./hardware.nix
    ./desktop.nix
    ./ai-stack.nix
    ./remote-trial.nix
    # The four self-hosted runners whose credentials survived the migration.
    ./actions-runners.nix
    # The ephemeral CI runner controller that serves the `aanbestedingen-ephemeral`
    # label, which is the only capacity `tenderpad`'s ci.yml accepts.
    ./runner-controller.nix
    # Self-hosted Atuin sync server, Caddy tailnet edge, and off-host backup.
    ./atuin-server.nix
  ];

  # Serving that label, i.e. restoring the CI capacity the Arch host had and the
  # migration dropped. It needs three root-owned inputs: both artifacts under
  # /var/lib/libvirt/images/aanbestedingen-runner and the fine-grained token at
  # /var/lib/aanbestedingen-runner/github-token. Create them first — the order is
  # in docs/nixos-framearch-migration.md. Without the token the starter timer
  # only logs a config error every 30 s; it never mints a runner.
  services.framearchRunnerController = {
    enable = true;
    binary = "/opt/aanbestedingen-runner/controller";
  };

  # The live host serves the model catalog from the external Halo Box build;
  # ai-stack.nix keeps its sandbox faithful to the Arch unit.
  services.framearchAi.haloBox.enable = true;

  # This machine is reached over Tailscale and has no operator at the console.
  # If a boot does not come back on the network, hand the next boot to the
  # other firmware entry instead of stranding it. Remove this once the trial is
  # over and CachyOS is gone; see nixos/framearch/remote-trial.nix.
  services.framearchRemoteTrial.enable = true;

  # CachyOS calls this box framearch-juan. Tailscale MagicDNS, the embedding
  # endpoint in config/environment.d/10-dotfiles.conf, and every rex client
  # address it by that name, so the hostname is not cosmetic.
  networking.hostName = "framearch-juan";

  time.timeZone = "Europe/Brussels";
  i18n.defaultLocale = "en_US.UTF-8";
  console.keyMap = "us";

  system.stateVersion = "27.05";

  # ----------------------------------------------------------------- boot
  # GRUB, not systemd-boot: the ESP here is 300 MiB and already 648 KiB into
  # it with CachyOS's own stub. systemd-boot copies a kernel plus initrd per
  # generation onto that ESP; GRUB reads them from /boot on btrfs instead, so
  # the shared ESP only ever holds /EFI/nixos beside /EFI/cachyos.
  boot.loader.grub = {
    enable = true;
    device = "nodev"; # EFI-only install; no MBR write
    efiSupport = true;
    efiInstallAsRemovable = false;
    configurationLimit = 10;
    # os-prober cannot find CachyOS here: it lives in the sibling `@`
    # subvolume, and the installer's chroot only has `@nixos` mounted, so the
    # probe reported zero matches on the first install (2026-12-07). The
    # explicit entry chainloads CachyOS's own GRUB from the shared ESP, so one
    # menu reaches both systems. Kept in addition to the probe, which still
    # covers a normal partition layout.
    useOSProber = true;
    extraEntries = ''
      menuentry "CachyOS (chainload)" {
        insmod part_gpt
        insmod fat
        insmod chain
        search --no-floppy --fs-uuid --set=root CA99-5E0A
        chainloader /EFI/cachyos/grubx64.efi
      }
    '';
  };
  boot.loader.efi.canTouchEfiVariables = true;
  # The ESP is mounted at /boot/efi (CachyOS's own convention) while /boot
  # stays on btrfs. Without this, the EFI install would write to /boot.
  boot.loader.efi.efiSysMountPoint = "/boot/efi";
  boot.loader.timeout = 3;

  # --------------------------------------------------------------- nix
  nixpkgs.config.allowUnfree = true;
  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    trusted-users = [ "root" "@wheel" ];
    # btrfs with zstd:3 already compresses, but dedup by hard link keeps the
    # store smaller across generations and costs one background pass.
    auto-optimise-store = true;
  };
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };
  nix.optimise.automatic = true;

  # --------------------------------------------------------- networking
  networking.networkmanager.enable = true;
  networking.firewall = {
    # The tailnet is the management plane: ssh, the embedding endpoint, the
    # tenderpad API, samba, and rex all bind there.
    trustedInterfaces = [ "tailscale0" ];
    # Mirror the live ufw policy (80/443 for the ingresses, 4000 for the
    # tenderpad/CI endpoint, 8000 for the model router). Everything else stays
    # closed and is reached through the trusted tailnet instead.
    allowedTCPPorts = [ 22 80 443 4000 8000 ];
  };

  services.tailscale.enable = true;
  services.openssh = {
    enable = true;
    settings.PermitRootLogin = "no";
  };

  # Avahi is what makes .local names and CUPS discovery work on the LAN.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
  };

  # CachyOS exported two shares over the tailnet only (`hosts allow
  # 100.64.0.0/10`): the home directory and the model store. Samba passwords
  # are per-host state; set them with `smbpasswd -a juan` after install.
  services.samba = {
    enable = true;
    openFirewall = false;
    settings = {
      global = {
        workgroup = "WORKGROUP";
        "server string" = config.networking.hostName;
        security = "user";
        "map to guest" = "never";
        "server min protocol" = "SMB2";
        "hosts allow" = "100.64.0.0/10";
        "load printers" = "no";
        "disable spoolss" = "yes";
      };
      framearch-home = {
        path = "/home/juan";
        browseable = "yes";
        "read only" = "no";
        "valid users" = "juan";
        "inherit permissions" = "yes";
        "ea support" = "yes";
      };
      framearch-models = {
        path = "/mnt/ai_models";
        browseable = "yes";
        "read only" = "no";
        "valid users" = "juan";
      };
    };
  };

  services.printing.enable = true;
  services.udisks2.enable = true;

  # ------------------------------------------------------------ storage
  services.fstrim.enable = true;
  services.smartd.enable = true;
  services.journald.settings.Journal = {
    # /var/log is its own subvolume; 2 GiB is what the CachyOS install kept.
    SystemMaxUse = "2G";
  };

  # --------------------------------------- power, memory, and scheduling
  # Three things CachyOS tuned through system services that have no Home
  # Manager equivalent. They are one decision, so they stay together: this is a
  # workstation that loads 27 B models, not a laptop on battery.
  #
  # Governor: Arch ran cpupower.service, whose CachyOS default is `performance`.
  # The kernel default here is the ACPI platform choice, which on this box
  # reports `powersave` and keeps boost off.
  powerManagement.cpuFreqGovernor = "performance";

  # earlyoom kills before the kernel OOM killer lets the machine thrash.
  # systemd-oomd does the same job against different thresholds, and two
  # managers kill different processes for the same pressure, so only one stays
  # enabled. Arch ran earlyoom.
  #
  # earlyoom acts only when free memory AND free swap are both below their
  # minimums, and its -s/-S parsing keeps min() of the two, so no extraArgs can
  # raise the swap leg. Here the large allocation is GPU memory from the amdgpu
  # TTM pool: unreclaimable, not swappable, not charged to any process's RSS.
  # On 2026-12-18 a Qwen4 load beside a llama-perplexity run held 47.6 GiB of
  # TTM while zram swap was still 47 GB free, so earlyoom never fired and the
  # kernel OOM killer killed ten bystander processes (llama-perplexity, nix,
  # python3, ...). Setting the swap minimum to 100% makes
  # `SwapFreePercent <= threshold` always true, so the memory leg alone decides:
  # SIGTERM at 10% MemAvailable, SIGKILL at 5%, highest oom_score first.
  services.earlyoom = {
    enable = true;
    freeSwapThreshold = 100;
    freeSwapKillThreshold = 100;
  };
  systemd.oomd.enable = false;

  # ananicy-cpp with the CachyOS rule set, which is the pair Arch ran: the
  # package alone ships generic rules, and the rules package is what knows
  # about the model loaders and compilers on this host.
  services.ananicy = {
    enable = true;
    package = pkgs.ananicy-cpp;
    rulesProvider = pkgs.ananicy-rules-cachyos;
  };

  # --------------------------------------------------------- virtualisation
  virtualisation.docker.enable = true;
  virtualisation.libvirtd.enable = true;

  # ------------------------------------------------------------- users
  # uid 1000 is load-bearing: /home/juan is restored from a backup of the
  # CachyOS filesystem, and the model preset paths are absolute.
  users.users.juan = {
    isNormalUser = true;
    uid = 1000;
    description = "Juan Benjumea";
    # Same groups the Arch install had. `libvirtd` is the NixOS spelling of
    # Arch's `libvirt`; `storage` does not exist here (use `disk` if needed).
    extraGroups = [
      "wheel"
      "networkmanager"
      "video"
      "render"
      "audio"
      "docker"
      "libvirtd"
      "rfkill"
      "lp"
      "users"
    ];
    shell = pkgs.bashInteractive;
    # Rex, the user timers (restic, tenderpad refresh), and the rexume agent
    # must run without an interactive login; linger is what a login manager
    # does not provide.
    linger = true;
  };

  # `rfkill` is a stock Arch group (gid 983) that the shared `$HOME`'s account
  # belonged to; NixOS defines no such group, and an unknown name in
  # `extraGroups` above is dropped without a word (the installed /etc/group
  # has no rfkill line). Declare it so unprivileged radio toggling keeps
  # working, and keep Arch's gid so the two systems agree about the group.
  users.groups.rfkill.gid = 983;

  # ------------------------------------------------------------ programs
  # Prebuilt binaries from /home/juan (mise runtimes, uv venvs, vendor
  # toolchains) expect a glibc loader at a fixed path. nix-ld supplies the
  # loader; these libraries cover the common ctypes/dlopen cases.
  #
  # The GUI block below exists for two prebuilt consumers that vendor their own
  # Chromium and therefore cannot be wrapped by Nix:
  #   * terminal-browser's Electron engine (~/.local/share/terminal-browser/app/electron/pixel)
  #   * Playwright's downloaded chrome/chrome-headless-shell (~/.cache/ms-playwright)
  # Both need glib/gtk3/nss/X11/wayland and failed before with
  # "error while loading shared libraries: libglib-2.0.so.0". Adding them here
  # is what lets `just ci` browser stages run instead of each repository
  # growing its own LD_LIBRARY_PATH launcher.
  #
  # Note for future debugging: `ldd` on such a binary still reports ~27 "not
  # found" even when it works, because ldd resolves against the system loader
  # rather than nix-ld's shim. Judge by running the binary, not by ldd.
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      stdenv.cc.cc.lib
      zlib
      openssl
      libxcrypt
    ] ++ (with pkgs; [
      glib
      gtk3
      nss
      nspr
      at-spi2-core
      at-spi2-atk
      cups
      dbus
      cairo
      pango
      libx11
      libxcomposite
      libxdamage
      libxext
      libxfixes
      libxrandr
      libxkbcommon
      libxrender
      libxi
      libxcursor
      libxscrnsaver
      libxtst
      libxcb
      libxshmfence
      alsa-lib
      libdrm
      expat
      libglvnd
      mesa
      libgbm
      atk
      libnotify
      libuuid
      libsecret
      libva
      libpulseaudio
      fontconfig
      freetype
      harfbuzz
      wayland
      libbsd
      libffi
      # Blender's GPU backend dlopens libvulkan.so.1; without it EEVEE fails
      # with "No GPU backend could be initialised" even though the Mesa RADV
      # ICD in /run/opengl-driver is reachable. Measured on Baku 0.7.5 with
      # Blender 5.3: EEVEE renders on /dev/dri/renderD128 once this is present.
      vulkan-loader
    ]);
  };
  environment.localBinInPath = true;

  # ------------------------------------------------- /bin compatibility
  # Scripts that hard-code `#!/bin/bash` cannot run here: NixOS provisions only
  # /bin/sh, and no package can create /bin/bash — packages land in the profile,
  # never in /bin. envfs mounts /bin and /usr/bin as a FUSE view that resolves a
  # name through the calling process's PATH; the fallback entry pins bash so a
  # caller with a bare PATH still resolves it. This is for foreign scripts we do
  # not own (installers, vendor hooks); this repo's own scripts use
  # `#!/usr/bin/env bash` and do not depend on it.
  services.envfs = {
    enable = true;
    extraFallbackPathCommands = ''
      ln -s ${pkgs.bashInteractive}/bin/bash $out/bash
    '';
  };

  environment.systemPackages = with pkgs; [
    btrfs-progs
    curl
    git
    iproute2
    lm_sensors
    pciutils
    rsync
    smartmontools
    socat
    usbutils
    wget
  ];

  security.polkit.enable = true;
  security.rtkit.enable = true;

  # Passwordless sudo for the wheel group on this personal workstation.
  security.sudo.wheelNeedsPassword = false;

  # Root's own shell history is not part of the Home Manager profile.
  programs.bash.completion.enable = true;
}
