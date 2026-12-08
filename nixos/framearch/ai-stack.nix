# llama.cpp stack for framearch.
#
# Three roles, as on CachyOS:
#   * halo-box    - the vendored Halo Box fork that serves the model catalog on
#                   127.0.0.1:8000, the address `LLAMA_BASE_URL` points at. It
#                   is an EXTERNAL artifact under /opt, built outside this
#                   repository.
#   * memoryfield - nomic-embed-text on nixpkgs' CPU llama.cpp, bound to the
#                   tailnet address, so memory search never depends on the fork.
#   * forward     - TCP 80 -> the Pi's nginx ingress, so llama.home resolves.
#
# The old CachyLLama router (`llama.cpp.service`, which claimed the same
# :8000) is inactive on the live host and is therefore not declared here.
# Re-add it as another external artifact if that changes; do not silently
# resurrect a disabled route.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.framearchAi;
  aiMount = "/mnt/ai_models";

  # The embedding endpoint is identical on Arch (Home Manager unit) and here;
  # one derivation keeps the two from drifting.
  memoryfieldEmbed = pkgs.callPackage ../../pkgs/llama-embed.nix { };

  waitForPath = name: path: pkgs.writeShellScript "wait-for-${name}" ''
    set -eu
    attempts=0
    while [ "$attempts" -lt 60 ]; do
      if [ -r ${lib.escapeShellArgs [ path ]} ]; then exit 0; fi
      attempts=$((attempts + 1))
      sleep 5
    done
    echo "timed out waiting for ${path}" >&2
    exit 1
  '';
in
{
  options.services.framearchAi = {
    user = lib.mkOption {
      type = lib.types.str;
      default = "juan";
      description = "Account that owns every model process (never root).";
    };

    modelsPreset = lib.mkOption {
      type = lib.types.str;
      default = "/home/juan/.config/llama.cpp/models.ini";
      description = ''
        Router preset rendered by Home Manager activation. A string, not a
        path: it does not exist until the first Home Manager switch, and Nix
        cannot evaluate a `path` that is absent at build time.
      '';
    };

    haloBox = {
      enable = lib.mkEnableOption "the external Halo Box router artifact";
      build = lib.mkOption {
        type = lib.types.str;
        default = "/opt/halo-box/releases/ee30b949e8bf9827";
        description = "Release directory of the Halo Box build (external artifact).";
      };
      preset = lib.mkOption {
        type = lib.types.str;
        default = "/etc/halo-box/qwen35-4b.ini";
        description = "Model preset handed to the sandbox as /preset.ini.";
      };
      modelDir = lib.mkOption {
        type = lib.types.str;
        default = "${aiMount}/models/models--unsloth--Qwen3.5-4B-GGUF";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 8000;
        description = ''
          Port handed to llama-server. The preset in /etc/halo-box can override
          it: CachyOS passed --port 8002 and the server still bound 8000, so
          8000 (what LLAMA_BASE_URL targets) is the value that matters.
        '';
      };
    };

    forwardPort80To = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "192.168.1.138:32657";
      description = "host:port that TCP/80 is forwarded to, or null to disable.";
    };
  };

  config = lib.mkMerge [
    {
      # CachyOS ran these as the login user with the GPU groups, never root:
      # Gemma-class models segfaulted in RADV as root on Strix Halo.
      systemd.services.memoryfield-embed = {
        description = "llama.cpp embedding server for Memoryfield (tailnet :8001)";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        serviceConfig = {
          Type = "simple";
          User = cfg.user;
          Group = "users";
          SupplementaryGroups = [ "render" "video" "audio" ];
          Environment = [
            "HOME=/home/juan"
            "XDG_CACHE_HOME=/home/juan/.cache"
            "HF_HOME=${aiMount}"
            "HF_HUB_CACHE=${aiMount}/models"
          ];
          # The script retries tailscale address discovery and fails closed, so
          # a boot without tailnet never exposes the endpoint on 0.0.0.0.
          ExecStart = "${memoryfieldEmbed}";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStopSec = 60;
        };
      };

      systemd.services.llama-http-forward = lib.mkIf (cfg.forwardPort80To != null) {
        description = "Forward TCP/80 to the Pi ingress (llama.home)";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        serviceConfig = {
          Type = "simple";
          # Port 80 needs root, but the forwarder does not: one capability on
          # the user's process is enough.
          User = cfg.user;
          AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          NoNewPrivileges = true;
          ExecStart = "${pkgs.socat}/bin/socat TCP-LISTEN:80,fork,reuseaddr TCP:${cfg.forwardPort80To}";
          Restart = "always";
          RestartSec = 5;
        };
      };
    }

    (lib.mkIf cfg.haloBox.enable {
      systemd.services.halo-box = {
        description = "Halo Box model catalog router (external artifact)";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" "mnt-ai_models.mount" ];
        # `wants`, not `requires`: the model disk is a nofail mount, and it
        # must not drag the whole boot down when it is absent.
        wants = [ "mnt-ai_models.mount" ];
        unitConfig = {
          StartLimitIntervalSec = 60;
          StartLimitBurst = 3;
        };
        serviceConfig = {
          Type = "simple";
          User = cfg.user;
          Group = "users";
          SupplementaryGroups = [ "render" "video" "audio" ];
          ExecStartPre = [
            "${pkgs.coreutils}/bin/test -x ${cfg.haloBox.build}/bin/llama-server"
            "${pkgs.coreutils}/bin/test -r ${cfg.haloBox.preset}"
            (waitForPath "halo-box-models" cfg.haloBox.modelDir)
          ];
          # The Arch unit sandboxes the artifact with bubblewrap and a frozen
          # environment. The binds are translated for NixOS: /nix replaces
          # /usr+/lib, /lib64 and the Vulkan ICD directory only exist when
          # nix-ld and hardware.graphics are on, hence *-try.
          ExecStart = lib.concatStringsSep " " [
            "${pkgs.bubblewrap}/bin/bwrap"
            "--unshare-all --share-net --die-with-parent --new-session"
            "--ro-bind /nix /nix"
            "--ro-bind-try /etc /etc"
            "--ro-bind-try /lib64 /lib64"
            "--ro-bind-try /run/opengl-driver /run/opengl-driver"
            "--ro-bind /sys /sys"
            "--proc /proc"
            "--dev /dev"
            "--dev-bind-try /dev/dri /dev/dri"
            "--ro-bind ${cfg.haloBox.build} /build"
            "--ro-bind ${cfg.haloBox.modelDir} /models"
            "--ro-bind ${cfg.haloBox.preset} /preset.ini"
            "--tmpfs /tmp"
            "${pkgs.coreutils}/bin/env -i PATH=${pkgs.coreutils}/bin HOME=/tmp TMPDIR=/tmp XDG_CACHE_HOME=/tmp/.cache"
            "/build/bin/llama-server --models-preset /preset.ini --host 127.0.0.1 --port ${toString cfg.haloBox.port}"
          ];
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStopSec = 120;
          CPUWeight = 50;
        };
      };
    })
  ];
}
