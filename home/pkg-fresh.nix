# Weekly refresh of the layers that drift outside the Nix profile.
#
# This touches user-space tool state only: npm globals, uv tools, the pi
# extension tree, neovim's plugin directory and (only when the working tree is
# clean) the flake inputs, which are then evaluated with `nix flake check` and
# rolled back if they stop evaluating.
#
# Switching is opt-in. With `services.juan.pkgFresh.enableSwitch` the job also
# realises the system closure, switches, and rolls back when a gated unit
# (`scripts/switch-health.sh`) is not active afterwards — because a successful
# activation can still leave a service stopped, which is the failure the build
# step cannot catch. It stays off by default: an unattended switch restarts
# units, and recovery needs a shell through the ones it just stopped.
{ config, lib, pkgs, ... }:

let
  repo = "${config.home.homeDirectory}/dotfiles";

  # A unit cannot inherit an interactive PATH, so name every tool the script can
  # call. `pi`, `agy` and the rest live in ~/.local/bin, which Home Manager owns.
  path = lib.concatStringsSep ":" [
    (lib.makeBinPath [
      pkgs.bash
      pkgs.coreutils
      pkgs.curl
      pkgs.gawk
      pkgs.gh
      pkgs.git
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
      pkgs.just
      pkgs.neovim
      pkgs.nix
      pkgs.nodejs
      pkgs.python3
      pkgs.uv
    ])
    "${config.home.homeDirectory}/.local/bin"
    # The switch stage calls nixos-rebuild, hostname and systemctl from the system
    # profile; without this the unit builds the closure and then cannot switch.
    "/run/current-system/sw/bin"
  ];
in
{
  options.services.juan.pkgFresh.enableSwitch = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Also build, switch and health-gate the system after a clean flake update.
      Off by default: package refreshes can fail without consequence, a switch
      restarts units and its failures are not covered by the build step.
    '';
  };

  config.systemd.user.services.pkg-fresh = {
    Unit.Description = "Refresh non-Nix tool layers and check that flake inputs evaluate";
    Service = {
      Type = "oneshot";
      Environment = [ "PATH=${path}" ];
      ExecStart =
        if config.services.juan.pkgFresh.enableSwitch
        then "${repo}/scripts/pkg-auto-update.sh --switch"
        else "${repo}/scripts/pkg-auto-update.sh";
      # A cold-cache evaluation of every system is slow, not hung.
      TimeoutStartSec = "1h";
    };
  };

  config.systemd.user.timers.pkg-fresh = {
    Unit.Description = "Weekly package refresh: npm, uv, pi extensions, neovim, flake inputs";
    Timer = {
      OnCalendar = "Sun *-*-* 04:30:00";
      # A machine that was asleep at 04:30 must not skip the week entirely.
      Persistent = true;
      RandomizedDelaySec = "20m";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
