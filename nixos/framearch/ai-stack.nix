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

  # A bare `test -x` reports nothing: systemd logs status=1/FAILURE and the
  # operator has to guess. This names the path and the ancestor that blocks it,
  # because the usual cause of "cannot execute" is a parent directory the
  # service user cannot traverse, not the binary itself (restoring a backup that
  # had been chmod'ed 700 produces exactly that).
  haloBoxPreflight = pkgs.writeShellScript "halo-box-preflight" ''
    set -eu
    core=${pkgs.coreutils}/bin

    mode() {
      if [ -e "$1" ]; then
        echo "$($core/stat -c '%a %U:%G' "$1")"
      else
        echo "missing"
      fi
    }

    # Deepest ancestor the service user cannot traverse, or nothing.
    blocker() {
      d=$($core/dirname "$1")
      while [ "$d" != "/" ]; do
        if [ ! -x "$d" ]; then
          echo "$d"
          return 0
        fi
        d=$($core/dirname "$d")
      done
    }

    fail=0

    check() {
      # $1 = test flag (x or r), $2 = path, $3 = what the unit needs it for
      if test "-$1" "$2"; then return 0; fi
      b=$(blocker "$2")
      if [ -n "$b" ]; then
        echo "halo-box: $3: '$2' is unreachable, because $b is $(mode "$b") and the service user ('${cfg.user}') needs x on every parent directory" >&2
      else
        echo "halo-box: $3: '$2' is $(mode "$2"); the service user ('${cfg.user}') needs it to be $1-able" >&2
      fi
      fail=1
    }

    check x ${lib.escapeShellArg "${cfg.haloBox.build}/bin/llama-server"} "cannot run the router"
    check r ${lib.escapeShellArg cfg.haloBox.preset} "cannot read the model preset"
    check r ${lib.escapeShellArg cfg.haloBox.catalogDir} "cannot resolve catalog-only presets"
    ${lib.concatStrings (lib.mapAttrsToList (dst: src: ''
    check w ${lib.escapeShellArg src} ${lib.escapeShellArg "cannot write the ${dst} prompt cache"}
    '') cfg.haloBox.promptCaches)}

    if [ "$fail" -ne 0 ]; then
      echo "halo-box: fix the path above (see docs/nixos-framearch-migration.md, restore step) and restart." >&2
      exit 1
    fi
  '';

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

  # bwrap --die-with-parent kills the model process as soon as systemd signals
  # the unit, so the router never learns to stop and the idle sessions never
  # reach the disk cache. Signal the router itself and let it save and exit
  # before the unit teardown reaches bwrap.
  haloBoxStop = pkgs.writeShellScript "halo-box-stop" ''
    set -u
    core=${pkgs.coreutils}/bin

    main="''${MAINPID:-0}"
    cg="/sys/fs/cgroup"
    if [ "$main" -gt 1 ] 2>/dev/null && [ -r "/proc/$main/cgroup" ]; then
      IFS=: read -r _ _ path < "/proc/$main/cgroup" || path=""
      [ -n "$path" ] && cg="/sys/fs/cgroup$path"
    elif [ -r /proc/self/cgroup ]; then
      IFS=: read -r _ _ path < /proc/self/cgroup || path=""
      [ -n "$path" ] && cg="/sys/fs/cgroup$path"
    fi

    pid="$main"
    [ -r "$cg/cgroup.procs" ] && while read -r p; do
      read -r comm < "/proc/$p/comm" 2>/dev/null || continue
      [ "$comm" = "llama-server" ] || continue
      ppid=""
      while read -r key val; do
        [ "$key" = "PPid:" ] && { ppid="$val"; break; }
      done < "/proc/$p/status" 2>/dev/null || continue
      [ -n "$ppid" ] || continue
      read -r pcomm < "/proc/$ppid/comm" 2>/dev/null || continue
      [ "$pcomm" = "bwrap" ] || continue
      kill -TERM "$p" 2>/dev/null && echo "halo-box: asking the router (pid $p) to save and exit"
    done < "$cg/cgroup.procs"

    # wait for the router and its sandbox to finish; systemd kills what is left after the timeout
    i=0
    while [ "$i" -lt 450 ] && kill -0 "$pid" 2>/dev/null; do
      "$core/sleep" 0.2
      i=$((i + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
      echo "halo-box: router did not exit within 90 s" >&2
    fi
    exit 0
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
        # The 2026-12-17 slim build (upstream llama.cpp + umallama carries, built from
        # umallama-slim 0aee10424). It reads `cache-disk` keys, not the older
        # `cache-dir`; the previous b024f48bf283 build aborted under concurrent MTP
        # (fixed upstream in d35dc4d9e). Rollback: restore that path and
        # /etc/halo-box/models.ini.pcache-backup.
        default = "/opt/halo-box/releases/0aee1042473b-slim-20261225-221320";
        description = "Release directory of the Halo Box build (external artifact).";
      };
      preset = lib.mkOption {
        type = lib.types.str;
        # The model *catalog*, not the legacy single-model preset: qwen35-4b.ini
        # fails on this build with "option 'mmap' not recognized".
        default = "/etc/halo-box/models.ini";
        description = "Model preset handed to the sandbox as /preset.ini.";
      };
      modelDir = lib.mkOption {
        type = lib.types.str;
        # The whole model directory: the catalog addresses every model as
        # /models/<dir>/..., i.e. relative to this bind.
        default = "${aiMount}/models";
      };
      catalogDir = lib.mkOption {
        type = lib.types.str;
        # Presets without a `model =` line (Qwen3.8-27B, Qwen3.6-35B-A3B-MTP,
        # Qwen4-35B-A3B) are resolved by name from this directory, passed as
        # --models-dir. Without it they fail with "loading model ''".
        default = "${aiMount}/catalogs/halo-box";
        description = "Halo Box model catalog, bound read-only as /catalog.";
      };
      promptCaches = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        # Sandbox path -> host directory. The `cache-dir =` values in the preset
        # name the sandbox side; a preset whose cache-dir is not bound fails to
        # load.
        default = {
          "/cache-27b" = "${aiMount}/cachy-kv-cache/halo-box-qwen38-27b-cdisk";
          "/cache-35b-aligned" = "${aiMount}/cachy-kv-cache/halo-box-qwen36-35b-a3b-mtp-cdisk";
          "/cache-qwen4" = "${aiMount}/cachy-kv-cache/halo-box-qwen4-35b-a3b-cdisk";
          "/cache-shaders" = "${aiMount}/cachy-kv-cache/vulkan-shaders";
        };
        description = "Writable sandbox cache binds: prompt-cache-dir entries and the persistent Vulkan SPIR-V shader cache.";
      };
      modelsMax = lib.mkOption {
        type = lib.types.ints.positive;
        # One resident model: two 35B-class workers do not fit the 62 GiB
        # unified memory alongside their KV pools.
        default = 1;
        description = "Maximum simultaneously loaded models (--models-max).";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 8000;
        description = ''
          Port llama-server binds. It is honoured as given (measured
          2026-12-08: `--port 8002` listened on 8002 with the current release
          and catalog), so 8000 (what LLAMA_BASE_URL and the tailnet ingress
          target) has to be passed explicitly rather than assumed.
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
      # /opt holds the restored artifact tree and must be traversable by the
      # service user. Restoring a backup that had been chmod'ed 700 leaves
      # `/opt` at mode 700 root, which breaks every unit that runs a binary
      # from under it with an unhelpful status=1/FAILURE. Declared so the next
      # activation repairs it instead of the next incident.
      systemd.tmpfiles.rules = [ "d /opt 0755 root root -" ];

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
            haloBoxPreflight
            (waitForPath "halo-box-models" cfg.haloBox.modelDir)
          ];
          # The Arch unit sandboxes the artifact with bubblewrap and a frozen
          # environment, and on Arch /usr|/lib supplied the C++ runtime,
          # OpenSSL and Vulkan. The artifact is a foreign, dynamically linked
          # binary, so on NixOS those come from two places:
          #
          #   * nix-ld supplies the ELF interpreter: the binary asks for
          #     /lib64/ld-linux-x86-64.so.2, nix-ld's shim is there, and it
          #     execs the loader named by NIX_LD. Both live under
          #     /run/current-system, so that path has to be bound in, and the
          #     variables have to be set explicitly because `env -i` clears
          #     them (measured: without it, "[nix-ld] FATAL: original loader
          #     not found").
          #   * LD_LIBRARY_PATH supplies what nix-ld's own set does not carry:
          #     libvulkan.so.1, and libssl.so.4 (the 2026-12-06 build links
          #     OpenSSL 4, which is `openssl_4_1` here, not the default 3.x).
          #
          # The AMD driver comes from /run/opengl-driver, which the Vulkan
          # loader searches by itself (measured: RADV STRIX_HALO enumerated
          # inside this sandbox without VK_ICD_FILENAMES).
          ExecStart = lib.concatStringsSep " " ([
            "${pkgs.bubblewrap}/bin/bwrap"
            "--unshare-all --share-net --die-with-parent --new-session"
            "--ro-bind /nix /nix"
            "--ro-bind-try /etc /etc"
            "--ro-bind-try /lib64 /lib64"
            "--ro-bind-try /run/current-system /run/current-system"
            "--ro-bind-try /run/opengl-driver /run/opengl-driver"
            "--ro-bind /sys /sys"
            "--proc /proc"
            "--dev /dev"
            "--dev-bind-try /dev/dri /dev/dri"
            "--ro-bind ${cfg.haloBox.build} /build"
            "--ro-bind ${cfg.haloBox.modelDir} /models"
            "--ro-bind ${cfg.haloBox.catalogDir} /catalog"
          ] ++ lib.mapAttrsToList (dst: src: "--bind ${src} ${dst}") cfg.haloBox.promptCaches ++ [
            "--ro-bind ${cfg.haloBox.preset} /preset.ini"
            "--tmpfs /tmp"
            "${pkgs.coreutils}/bin/env -i PATH=${pkgs.coreutils}/bin HOME=/tmp TMPDIR=/tmp XDG_CACHE_HOME=/tmp/.cache LLAMA_VULKAN_SHADER_CACHE_DIR=/cache-shaders"
            "NIX_LD=/run/current-system/sw/share/nix-ld/lib/ld.so"
            "NIX_LD_LIBRARY_PATH=/run/current-system/sw/share/nix-ld/lib"
            "LD_LIBRARY_PATH=${lib.makeLibraryPath [ pkgs.vulkan-loader pkgs.openssl_4_1 ]}"
            "/build/bin/llama-server --models-preset /preset.ini --models-dir /catalog"
            "--models-max ${toString cfg.haloBox.modelsMax}"
            "--host 127.0.0.1 --port ${toString cfg.haloBox.port}"
          ]);
          ExecStop = haloBoxStop;
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStopSec = 120;
          CPUWeight = 50;
        };
      };
    })
  ];
}
