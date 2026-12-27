# Edit this configuration file to define what should be installed on
# your system. Help is available in the configuration.nix(5) man page, on
# https://search.nixos.org/options and in the NixOS manual (`nixos-help`).

# NixOS-WSL specific options are documented on the NixOS-WSL repository:
# https://github.com/nix-community/NixOS-WSL

args@{ lib, ... }:

{
  imports = [
    # The flake supplies a pinned module; the recovery copy uses the channel.
    (args.wslModule or <nixos-wsl/modules>)
    ./development-tools.nix
    ./workstation-baseline.nix
    ./arch-tools.nix
    ./tailnet.nix
    ./socks-proxy.nix
    ./samba.nix
  ];

  wsl.enable = true;
  wsl.defaultUser = "juan";
  users.users.juan.uid = 1001;
  # Keep the user's systemd instance (and the Rex personal server) alive
  # between logins; mirrors the imperative `loginctl enable-linger`.
  users.users.juan.linger = true;

  # WSL starts the login shell only after `systemctl is-system-running` reports
  # `running` or `degraded`, which happens once systemd's initial job queue is
  # empty. Slow boot-enabled units therefore delay the first shell prompt even
  # when they are not needed for login. Start the tailnet, proxy, and Home
  # Manager activation from a short post-boot timer instead of the boot queue;
  # they still run automatically after every boot.
  systemd.services = {
    tailscaled.wantedBy = lib.mkForce [ ];
    socks-proxy.wantedBy = lib.mkForce [ ];
    "home-manager-juan".wantedBy = lib.mkForce [ ];
  };
  systemd.targets.wsl-late-boot = {
    description = "Deferred WSL services (tailnet, proxy, Home Manager)";
    wants = [
      "tailscaled.service"
      "socks-proxy.service"
      "home-manager-juan.service"
    ];
  };
  systemd.timers.wsl-late-boot = {
    description = "Start deferred WSL services shortly after boot";
    wantedBy = [ "timers.target" ];
    # NixOS's timer unit generator reads these [Unit] options during
    # rendering and leaves them without defaults, so define them explicitly.
    startLimitBurst = 5;
    startLimitIntervalSec = 10;
    timerConfig = {
      Unit = "wsl-late-boot.target";
      OnActiveSec = "5s";
      AccuracySec = "1s";
    };
  };

  # swap is emergency-only on this host (see .wslconfig: swap=16GB, and the
  # OOM-killer-over-thrash rationale there). The kernel default of 60 pages
  # anonymous memory out aggressively, which defeats that intent.
  boot.kernel.sysctl."vm.swappiness" = 10;

  # Preserve the original account and its home.
  users.users.nixos = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [ "wheel" ];
  };


  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It's perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "26.05"; # Did you read the comment?
}
