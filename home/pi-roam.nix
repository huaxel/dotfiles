# Pi Roam's tracked config: shared instructions, model overrides, mcp.json,
# local plugins and (on macOS) the CLI launcher, linked out of the checkout like
# the TUI's pi/agent/ setup. Every host with Pi Roam gets the same set.
{ config, lib, pkgs, ... }:

let
  # Pi Roam loads every folder under ~/.config/pi/plugins as a plugin source.
  # Link each tracked plugin out of the checkout so edits apply without a
  # rebuild.
  piRoamPlugins = lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../config/pi/plugins);
  piRoamPluginLinks = lib.mapAttrs' (name: _: lib.nameValuePair ".config/pi/plugins/${name}" {
    source = config.lib.file.mkOutOfStoreSymlink
      "${config.home.homeDirectory}/dotfiles/config/pi/plugins/${name}";
  }) piRoamPlugins;
in
{
  # The worksheets plugin lives in its own repo under pi-extensions/. Link it
  # when present, leaving any existing plugin entry alone.
  home.activation.piRoamWorksheetsPlugin = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    worksheets="${config.home.homeDirectory}/projects/pi-extensions/pi-roam-worksheets"
    target="${config.home.homeDirectory}/.config/pi/plugins/worksheets"
    if [ -d "$worksheets" ] && [ ! -e "$target" ] && [ ! -L "$target" ]; then
      run mkdir -p "$(dirname "$target")"
      run ln -s "$worksheets" "$target"
    fi
  '';

  home.file = piRoamPluginLinks // {
    # Pi Roam reads its agents' files and machine configuration from ~/.config/pi;
    # mirror the TUI's shared instructions, model overrides and mcp.json there.
    # Pi Roam expands neither ~ nor variables in mcp.json command paths, so render
    # absolute paths from the single tracked TUI mcp.json.
    ".config/pi/AGENTS.md".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/AGENTS.md";
    # Declarative Pi config: the rcarmo plugin source and the plugins enabled on
    # every host. A running Pi writes nothing here; pi.json's plugins.sources and
    # plugins.on apply live when this file changes.
    ".config/pi/server/default/pi.json".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/server/default/pi.json";
    ".config/pi/server/default/models.json".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/models.json";
    ".config/pi/server/dev/models.json".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/models.json";
    ".config/pi/mcp.json".text =
      builtins.replaceStrings
        [ "~/.local/bin/" ]
        [ "${config.home.homeDirectory}/.local/bin/" ]
        (builtins.readFile ../pi/agent/mcp.json);
    # TUI pi-agy package ships an agy skill; expose it to Pi Roam's home skill root.
    ".config/pi/skills/agy".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.pi/agent/npm/node_modules/@juanbenjumea/pi-agy/skills/agy";
    # The Pi Roam app installs no CLI on PATH on macOS, so the tracked launcher
    # is the entrypoint there: it runs the app bundle's runtime and otherwise
    # hands off to another pi-roam on PATH. On Linux the Pi Roam CLI install
    # owns ~/.local/bin/pi-roam as a link into ~/.local/share/pi/install, and the
    # tracked launcher would only hand off to itself. Home Manager leaves that
    # path alone there: a symlink collision aborts the switch, and
    # home-manager.backupFileExtension moves only regular files aside.
    ".local/bin/pi-roam" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      source =
        config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/bin/pi-roam";
    };
  };
}
