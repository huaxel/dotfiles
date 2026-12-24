{ config, lib, pkgs, noctaliaPackage ? null, nixGLIntelPackage ? null, ... }:

let
  home = config.home.homeDirectory;

  # The embedding server is shared with the NixOS system module; see
  # pkgs/llama-embed.nix for why it runs on the CPU and binds to the tailnet.
  memoryfieldEmbeddingScript = pkgs.callPackage ../pkgs/llama-embed.nix { };

  # OpenCode's web UI and API, bound to the tailnet address only so the phone
  # can reach it without exposing the agent on the LAN. Resolve the IPv4 at
  # start like the datastore server: a re-enrolled node gets a new address,
  # and 0.0.0.0 would bind every interface. Without OPENCODE_SERVER_PASSWORD
  # serve generates a fresh password on every start; keep one random password
  # machine-local (like OpenCode's OAuth credentials) in server.env (0600).
  opencodeServe = pkgs.writeShellScript "opencode-serve" ''
    set -eu
    secret="${home}/.config/opencode/server.env"
    if [ ! -s "$secret" ]; then
      mkdir -p "$(dirname "$secret")"
      umask 077
      printf 'OPENCODE_SERVER_PASSWORD=%s\n' "$(${pkgs.openssl}/bin/openssl rand -hex 32)" > "$secret"
    fi
    set -a
    . "$secret"
    set +a
    attempts=0
    while [ "$attempts" -lt 30 ]; do
      ip="$(${pkgs.tailscale}/bin/tailscale ip -4 2>/dev/null | ${pkgs.coreutils}/bin/head -1 || true)"
      if [ -n "$ip" ]; then
        exec ${pkgs.opencode}/bin/opencode serve --hostname "$ip" --port 4096
      fi
      attempts=$((attempts + 1))
      sleep 2
    done
    echo "Tailscale IPv4 address did not become available; not binding anywhere else" >&2
    exit 1
  '';
in
{
  imports = [ ./linux-desktop.nix ./rex.nix ./llama-cpp.nix ];

  options.services.juan.framearchUser = {
    enableMemoryfieldEmbed = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Run the Home Manager embedding service; disable when NixOS owns it.";
    };

    # Arch installs Rex as a distro package, so the unit lives in /usr/lib and
    # this profile only adds a drop-in that swaps ExecStart for the launcher
    # script. On NixOS the Rex flake's Home Manager module owns the unit, there
    # is nothing under /usr/lib to point at, and the link must not be created.
    rexSystemUnit = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = "/usr/lib/systemd/user/rex.service";
      description = ''
        Distro-installed Rex user unit this profile overrides, or null when
        Home Manager (NixOS) owns the unit.
      '';
    };
  };

  config = {
  # rustup (~/.cargo/bin) owns the Rust toolchain here, so per-project
  # rust-toolchain pins apply; see home/nix-rust.nix.
  dotfiles.nixRust.enable = false;

  # Niri: Alt-based binds. Validate on the host after switching:
  # `niri validate` and `niri msg outputs` (connector names / positions).
  home.file.".config/niri/config.kdl".source = ../config-linux/niri/config.kdl;
  # Host-specific: the terminal-only WSL profile must not inherit Niri's backend choice.
  home.file.".config/xdg-desktop-portal/portals.conf".source = ../config-linux/niri/portals.conf;
  home.file.".config/niri/scripts/gather-workspaces.sh".source = ../config-linux/niri/scripts/gather-workspaces.sh;

  # Bar experiment (2026-10-24): Noctalia replaces waybar.
  # (Trayscale removed 2026-10-26: 0.19.0 incompatible with tailscaled 1.104,
  # tray stayed empty; manage Tailscale via CLI.) Revert = drop these,
  # uncomment waybar in config-linux/niri/config.kdl.
  # `rclone` drives the weekly datastore mirror to Google Drive
  # (dotfiles/scripts/datastore-sync.sh, unit datastore-drive-sync). It was first
  # installed imperatively with `nix profile install nixpkgs#rclone`; declaring it
  # here makes the unit self-contained, and that profile entry can be dropped
  # once this profile is active.
  # Ghostty is the terminal every niri bind and Noctalia dmenu /run entry
  # spawns; without it TUI desktop entries (Terminal=true) cannot launch and
  # Alt+Return does nothing. The rest are the niri startup/bind helpers and
  # the cursor theme its config expects.
  home.packages = lib.optionals (noctaliaPackage != null) [ noctaliaPackage ]
    ++ lib.optionals (nixGLIntelPackage != null) [ nixGLIntelPackage ]
    ++ [
      pkgs.rclone
      pkgs.ghostty
      pkgs.opencode
      pkgs.mako
      pkgs.swaybg
      pkgs.swayidle
      pkgs.wl-clipboard
      pkgs.cliphist
      pkgs.wtype
      pkgs.wofi
      pkgs.fuzzel
      pkgs.swaylock
      pkgs.brightnessctl
      pkgs.playerctl
      pkgs.xwayland-satellite
      pkgs.xrdb
      pkgs.whitesur-cursors
    ];

  home.file.".config/llama.cpp/models-laptop.ini".source = ../config/llama.cpp/models-laptop.ini;

  # Pi Roam: the shared tailnet-host plugin lets every Pi on this host answer
  # on the existing tailnet Serve address; the dev Pi mirrors the TUI models.
  home.file.".config/pi/plugins/tailnet-host".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/tailnet-host";
  # Local model-provider plugins wrapping the CLI subscription agents.
  home.file.".config/pi/plugins/claude-code".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/claude-code";
  home.file.".config/pi/plugins/vibe".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/vibe";
  home.file.".config/pi/plugins/antigravity".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/antigravity";
  home.file.".config/pi/plugins/todos".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/todos";
  home.file.".config/pi/plugins/memory".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/memory";
  home.file.".config/pi/plugins/web".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/web";
  home.file.".config/pi/plugins/git-guard".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/git-guard";
  home.file.".config/pi/plugins/context-extras".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/context-extras";
  home.file.".config/pi/plugins/graphs".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/graphs";
  home.file.".config/pi/plugins/llama-servers".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/llama-servers";
  home.file.".config/pi/plugins/blended-providers".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/blended-providers";
  home.file.".config/pi/plugins/opendesign".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/opendesign";
  home.file.".config/pi/plugins/usage".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/usage";
  home.file.".config/pi/plugins/skills-drift".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/skills-drift";
  home.file.".config/pi/plugins/append-system".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/append-system";
  home.file.".config/pi/plugins/go-on".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/config/pi/plugins/go-on";
  # TUI pi-agy package ships an agy skill; expose it to Pi Roam's home skill root.
  home.file.".config/pi/skills/agy".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.pi/agent/npm/node_modules/@juanbenjumea/pi-agy/skills/agy";
  home.file.".config/pi/server/dev/models.json".source =
    config.lib.file.mkOutOfStoreSymlink "${home}/dotfiles/pi/agent/models.json";

  # Keep the personal Rex server reachable from the Mac over Tailscale, as
  # framearch-rex. Without these flags the server
  # listens only on the Unix socket and the tsnet node falls back to the
  # default "rex" name on restart. Enable the unit with
  # `systemctl --user enable rex.service` (not rex.socket: on-demand start
  # leaves the tailnet endpoint dead until something runs locally).
  #
  # Panes inherit the server's environment, so display and clipboard behaviour
  # is decided by the launcher instead of a hardcoded Environment= line: it sets
  # DISPLAY only while Xwayland actually listens, otherwise asks Electron
  # helpers for software rendering, and always lets Pi hand copies to the
  # attached Rex client over OSC 52. See the script's header for the failure it
  # prevents; it replaces the former hand-written
  # rex.service.d/display.conf, which pinned panes to DISPLAY=:0 even when the
  # host had no X server.
  home.file.".local/bin/rex-server-framearch" = lib.mkIf (config.services.juan.framearchUser.rexSystemUnit != null) {
    source = ../scripts/rex-server-framearch.sh;
    executable = true;
  };

  home.file.".config/systemd/user/rex.service.d/rex-server.conf" = lib.mkIf (config.services.juan.framearchUser.rexSystemUnit != null) {
    text = ''
      [Service]
      ExecStart=
      ExecStart=%h/.local/bin/rex-server-framearch
    '';
  };

  # Declare the enablement so a fresh build reproduces the always-on model
  # (without it the server only starts on demand and the tailnet endpoint is
  # dead between local sessions). The wants link points at the packaged unit,
  # so Delegate=/KillMode=/OOMPolicy= stay upstream's rather than being
  # shadowed by a hand-written unit.
  home.file.".config/systemd/user/default.target.wants/rex.service" = lib.mkIf (config.services.juan.framearchUser.rexSystemUnit != null) {
    source = config.lib.file.mkOutOfStoreSymlink config.services.juan.framearchUser.rexSystemUnit;
    # systemctl already created this link pointing at the same unit; without
    # force, activation treats the mismatch as a collision and aborts.
    force = true;
  };

  home.sessionVariables = {
    HF_HOME = "/mnt/ai_models";
    HF_HUB_CACHE = "/mnt/ai_models/models";
    # terminal-browser runs Electron with software rendering on this host. It is
    # reached over Tailscale with no operator at the console, so there is no
    # compositor or X server, and the browser's job is to render pages
    # offscreen and ship them to the Rex pane as frames — a GPU process buys
    # nothing and is what was crashing the launch ("GPU process isn't usable",
    # then "Failed to connect to Wayland display: Connection refused (111)"
    # against a socket left behind by a niri session that had exited).
    #
    # Verified on 2026-12-13: with this set, a page renders and screenshots
    # correctly even while WAYLAND_DISPLAY still points at that dead socket.
    # Scoped to this profile, not to config/environment.d, so the GPU stays on
    # for terminal-browser on hosts that actually have a display.
    #
    # Caveat: environment variables reach Rex panes through the long-lived
    # `rex.service` user unit, so this only applies to new panes after that unit
    # restarts; the invoking command can set it inline until then.
    TERMINAL_BROWSER_DISABLE_GPU = "1";
    # LLAMA_*/MEMORYFIELD_* live in config/environment.d/10-dotfiles.conf
    # (deployed by home/common.nix, loaded via systemd and Nushell).
    PRIME_AGENT_CODING_AGENT_DIR = "${home}/prime-agent/agent";
  };

  # nixGL is only needed on a non-NixOS host whose mesa lives outside the
  # store (Arch). On NixOS the wrapper is null and Noctalia runs directly.
  systemd.user.services.noctalia = lib.mkIf (noctaliaPackage != null) {
    Unit = {
      Description = "Noctalia desktop shell";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      Type = "simple";
      ExecStart =
        if nixGLIntelPackage != null
        then "${nixGLIntelPackage}/bin/nixGLIntel ${noctaliaPackage}/bin/noctalia"
        else "${noctaliaPackage}/bin/noctalia";
      Restart = "always";
      RestartSec = "5s";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  systemd.user.services.memoryfield-embed = lib.mkIf config.services.juan.framearchUser.enableMemoryfieldEmbed {
    Unit = {
      Description = "llama.cpp embedding server for Memoryfield";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${memoryfieldEmbeddingScript}";
      Restart = "on-failure";
      RestartSec = "5s";
    };
    Install.WantedBy = [ "default.target" ];
  };

  # OpenCode web server for browser/app access from other tailnet devices.
  # URL: http://framearch-juan.bonobo-fort.ts.net:4096 (or the tailnet IPv4).
  # Basic-auth user: opencode; password: OPENCODE_SERVER_PASSWORD in
  # ~/.config/opencode/server.env on this host.
  systemd.user.services.opencode-serve = {
    Unit = {
      Description = "OpenCode web server on the tailnet";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
      StartLimitIntervalSec = 0;
    };
    Service = {
      Type = "simple";
      WorkingDirectory = home;
      ExecStart = "${opencodeServe}";
      Restart = "on-failure";
      RestartSec = 15;
      NoNewPrivileges = true;
      PrivateTmp = true;
    };
    Install.WantedBy = [ "default.target" ];
  };
  };
}
