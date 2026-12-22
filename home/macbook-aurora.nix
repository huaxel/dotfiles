# Linux-on-Mac user environment (Aurora NixOS), layered after home/common.nix.
#
# Deliberately starts with the shared baseline only: no compositor config
# until first boot confirms the built-in display and keyboard. When niri is
# added, reuse config-linux/niri/config.kdl via home/linux-desktop.nix and
# re-check outputs — framearch's connector names (DP-4 etc.) do not apply to
# the MacBook Air's internal panel.
{ config, lib, pkgs, ... }:

{
  home.username = "juan";
  home.homeDirectory = "/home/juan";

  home.sessionVariables = {
    PRIME_AGENT_CODING_AGENT_DIR = "${config.home.homeDirectory}/prime-agent/agent";
  };
}
