# Weekly package refresh for the Mac: user-space layers only.
#
# Same script as fram, minus the switch stage. darwin-switch is deliberately not
# automated here: activation defers Homebrew/MAS failures to an exit trap that
# reports them after the system was already activated (darwin/maca.nix), and
# `just darwin-switch` also rewrites pkgs/omniwm.nix before building, which is
# hand-pinned work that belongs to a human.
#
# A sleeping laptop runs a launchd calendar job on wake, so this is the layer
# that must never restart services: it does not.
{ config, lib, pkgs, ... }:

let
  repo = "${config.home.homeDirectory}/dotfiles";
  home = config.home.homeDirectory;

  # Unlike fram there is no system profile on this PATH, so every command the
  # script calls has to be named here: grep included, which macOS otherwise only
  # offers at /usr/bin/grep.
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
      pkgs.neovim
      pkgs.nix
      pkgs.nodejs
      pkgs.python3
      pkgs.uv
    ])
    "${home}/.local/bin"
  ];
in
{
  launchd.agents.pkg-fresh = {
    enable = true;
    config = {
      ProgramArguments = [ "${repo}/scripts/pkg-auto-update.sh" ];
      EnvironmentVariables.PATH = path;
      # Weekday 0 is Sunday; launchd runs a missed calendar event on wake.
      StartCalendarInterval = [ { Weekday = 0; Hour = 4; Minute = 30; } ];
      StandardOutPath = "${home}/Library/Logs/pkg-fresh.log";
      StandardErrorPath = "${home}/Library/Logs/pkg-fresh.log";
      RunAtLoad = false;
    };
  };
}
