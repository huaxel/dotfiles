{ pkgs, ... }:

{
  # Compatibility for standalone binaries downloaded by development tools.
  # This does not activate recovered configuration or credentials.
  programs.nix-ld.enable = true;

  environment.systemPackages = with pkgs; [
    # Project runtimes. pnpm 10 is withheld: nixpkgs marks it insecure.
    # Meridian must receive a reviewed package-manager upgrade before use.
    nodejs_24
    bun
    # deno comes from home-manager (home/common.nix). nixpkgs 26.05 ships deno
    # 2.9.8 with no cache.nixos.org path and a rusty-v8 build that fails on this
    # host, so a system-level copy blocks `nixos-rebuild switch` for a binary
    # already on juan's PATH. Same 2.9.8 either way; one owner.
    python313
    uv

    # Native dependencies and build orchestration.
    gcc
    gnumake
    pkg-config
    openssl
    just

    # Version control, inspection, editing, and static checks.
    git
    git-lfs
    gh
    jq
    ripgrep
    fd
    fzf
    neovim
    shellcheck
    taplo
    nushell
    age
    sops
  ];
}
