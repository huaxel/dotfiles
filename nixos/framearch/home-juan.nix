# Home Manager side of the NixOS host.
#
# The user environment is the same profile Arch activates (home/framearch.nix);
# only the two things a system package manager used to provide change here.
# Keeping one profile means the migration tests the configuration that will
# actually run, not a parallel copy of it.
{ pkgs, ... }:

{
  imports = [
    # Same two layers mkHome wires for the Arch profile: the shared baseline
    # (which declares the dotfiles.* options) and then the host module.
    ../../home/common.nix
    ../../home/framearch.nix
    # The nightly restic backup and the datastore HTTP server live in
    # ~/.config/systemd/user on CachyOS; NixOS declares them instead.
    ./home-backup.nix
    ./home-services.nix
    # The Tenderpad refresh timers; ted and bda stay Arch units until the
    # experiment question in that file is answered.
    ./home-refresh-timers.nix
  ];

  # The host-profile marker makes `just nix-switch` refuse another machine's
  # key; mkHome writes it for the other hosts, so NixOS writes it too.
  home.file.".config/host-profile".text = "juan@framearch\n";

  services.juan.framearchUser = {
    # NixOS owns the embedding unit (nixos/framearch/ai-stack.nix); two writers
    # on port 8001 would fight over the tailnet address.
    enableMemoryfieldEmbed = false;
    # There is no /usr/lib/systemd/user/rex.service on NixOS: the Rex flake's
    # module below owns the unit, so the Arch drop-in must not be created.
    rexSystemUnit = null;
  };

  # Only this host has the locally built browser package. A fresh machine
  # still gets its worktree actions before the optional package is installed.
  home.file.".config/rex/init.lua".source = pkgs.writeText "framearch-rex-init.lua" (
    builtins.readFile ../../config/rex/init.lua + ''
      local browser = os.getenv("HOME") .. "/.local/share/rex-browser-build/result/share/rex/browser.lua"
      local f = io.open(browser, "r")
      if f then
        f:close()
        dofile(browser)
      end
    ''
  );

  programs.rex.enable = true;
  # ~/.ssh/config is a Home Manager file (dotfiles/ssh_config); Rex appending
  # its guard to a managed file would be a collision.
  programs.rex.sshGuard = false;

  services.rex = {
    enable = true;
    tailscale = {
      enable = true;
      # The node name is the address every Rex client already uses; changing it
      # enrols a new node and leaves the old one dark.
      hostname = "framearch-rex";
    };
    environment = {
      # Panes are driven from Rex.app over the tailnet, with no local display
      # and no SSH variables, so OSC 52 is the only clipboard they have.
      PI_CLIPBOARD_OSC52 = "1";
      # No X server by default: keep Electron helpers off EGL instead of
      # letting them kill their GPU process and paint blank page areas.
      TERMINAL_BROWSER_DISABLE_GPU = "1";
    };
  };
}
