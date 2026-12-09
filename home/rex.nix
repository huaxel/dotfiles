{ pkgs, lib, ... }:

{
  home.packages = [ pkgs.worktrunk ];

  # Deliberately do not force replacement of a host's unmanaged Rex config.
  home.file = {
    ".config/rex/init.lua".source = lib.mkDefault (
      if pkgs.stdenv.hostPlatform.isDarwin then ../config-macos/rex/init.lua
      else ../config/rex/init.lua);
    ".config/rex/dotfiles-worktree-config.lua".text = builtins.replaceStrings
      [ ''wt_executable = "wt"'' ]
      [ ''wt_executable = "${pkgs.worktrunk}/bin/wt"'' ]
      (builtins.readFile ../config/rex/dotfiles-worktree-config.lua);
    ".config/rex/dotfiles-worktrunk/init.lua".source = ../config/rex/dotfiles-worktrunk/init.lua;
    ".config/rex/dotfiles-worktrunk/LICENSE".source = ../config/rex/dotfiles-worktrunk/LICENSE;
  };
}
