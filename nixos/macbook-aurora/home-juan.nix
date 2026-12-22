# Home Manager side of the Aurora NixOS host.
#
# Same shape as nixos/framearch/home-juan.nix: the shared baseline declares
# the dotfiles.* options, then the host module adds what is host-specific.
{ pkgs, ... }:

{
  imports = [
    ../../home/common.nix
    ../../home/macbook-aurora.nix
  ];

  # The host-profile marker makes `just nix-switch` refuse another machine's
  # key; mkHome writes it for the other hosts, so NixOS writes it here too.
  home.file.".config/host-profile".text = "juan@macbook-aurora\n";
}
