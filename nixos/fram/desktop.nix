{ config, lib, pkgs, ... }:

# Graphical session for fram: niri (the compositor the dotfiles configure
# in config-linux/niri) behind SDDM with autologin, which is what CachyOS did.
# KDE Plasma is deliberately not installed: its configs under ~/.config are
# leftovers from the CachyOS default session, while niri is the one Home
# Manager owns and keeps current.
{
  # useNautilus stays on: Home Manager's portals.conf sends FileChooser to gtk,
  # but CachyOS also had Nautilus installed and the desktop scripts open it.
  programs.niri.enable = true;
  programs.xwayland.enable = true;

  services.displayManager.sddm = {
    enable = true;
    wayland.enable = true;
  };
  services.displayManager.defaultSession = "niri";
  # Autologin mirrors the CachyOS SDDM setup; it is a displayManager option,
  # not an sddm one.
  services.displayManager.autoLogin = {
    enable = true;
    user = "juan";
  };

  services.libinput.enable = true;

  # config-linux/niri/config.kdl asks for layout "mac_colemak,gb" and says the
  # NixOS side installs it through this option. XKB_CONFIG_ROOT is exported as
  # a session variable, so the Wayland compositor sees it too.
  services.xserver.xkb.extraLayouts.mac_colemak = {
    description = "Colemak for a Mac keyboard with a gb fallback";
    languages = [ "eng" ];
    symbolsFile = ../../config-linux/xkb/symbols/mac_colemak;
  };

  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
    wireplumber.enable = true;
  };

  services.gnome.gnome-keyring.enable = true;
  services.gnome.gcr-ssh-agent.enable = false;

  xdg.portal = {
    enable = true;
    # Same backend set as the working CachyOS install; the desktop default
    # ("gnome;gtk") comes from the niri module, and Home Manager's user-level
    # ~/.config/xdg-desktop-portal/portals.conf stays authoritative.
    extraPortals = [
      pkgs.xdg-desktop-portal-gnome
      pkgs.xdg-desktop-portal-gtk
    ];
    config.niri."org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];
  };

  # Home Manager links the user's Nerd Font; these are the system fallbacks
  # (CJK, emoji, UI text) that fontconfig must know about even before login.
  fonts = {
    packages = with pkgs; [
      dejavu_fonts
      nerd-fonts.jetbrains-mono
      noto-fonts
      noto-fonts-color-emoji
    ];
    fontconfig.enable = true;
  };

  environment.sessionVariables = {
    NIXOS_OZONE_WL = "1";
    # Electron/GTK picks the Wayland backend from this on niri.
    ELECTRON_OZONE_PLATFORM_HINT = "auto";
    # uv-managed Python (e.g. google-colab-cli) uses OpenSSL's default verify
    # paths, but NixOS has no hashed /etc/ssl/certs directory; point stdlib
    # ssl/urllib at the system bundle so HTTPS checks pass.
    SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
  };
}
