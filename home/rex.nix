{ pkgs, lib, ... }:

{
  home.packages = [ pkgs.worktrunk ];

  # Don't force replacement of a host's unmanaged Worktrunk or Rex config.
  home.file = {
    ".config/worktrunk/config.toml".text = ''
      worktree-path = "~/worktrees/{{ repo }}/{{ branch | sanitize }}"
    '';
    ".config/rex/init.lua".source = lib.mkDefault (
      if pkgs.stdenv.hostPlatform.isDarwin then ../config-macos/rex/init.lua
      else ../config/rex/init.lua);
    ".config/rex/dotfiles-worktree-config.lua".text = builtins.replaceStrings
      [ ''wt_executable = "wt"'' ]
      [ ''wt_executable = "${pkgs.worktrunk}/bin/wt"'' ]
      (builtins.readFile ../config/rex/dotfiles-worktree-config.lua);
    ".config/rex/dotfiles-worktrunk/init.lua".source = ../config/rex/dotfiles-worktrunk/init.lua;
    ".config/rex/dotfiles-worktrunk/LICENSE".source = ../config/rex/dotfiles-worktrunk/LICENSE;
    ".config/rex/dotfiles-rift-config.lua".source = ../config/rex/dotfiles-rift-config.lua;
    ".config/rex/dotfiles-rift/init.lua".source = ../config/rex/dotfiles-rift/init.lua;
  };
}
