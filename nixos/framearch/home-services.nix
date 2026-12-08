# User services that were hand-written in ~/.config/systemd/user on CachyOS,
# ported so NixOS owns them.
#
# The bar for a port: the service must be provable here without watching it
# for a week. `framearch-datastore-http` qualifies — it is one python3 stdlib
# process, it reads nothing but a directory, and it can be exercised with a
# single curl. `hex-remote` qualifies too: it is a foreign binary in a sandbox
# whose readiness handshake is observable and whose port is checkable.
#
# Not listed here: the five GitHub Actions runners, because each needs a fresh
# registration token and so cannot be recreated by a switch. The
# `aanbestedingen-*` refresh timers are still Arch units and are the next port;
# they are the same shape as `aanbestedingen-api` below.
#
# One thing this file does NOT do: the legacy unit in the shared `$HOME` keeps
# running until the activation replaces it and the service is restarted. On
# 2026-12-08 that unit was alive on NixOS purely because envfs resolved
# `/usr/bin/python3` through the unit's PATH to the profile's python3.13 —
# working by accident, and invisible in any declarative diff.
{ config, lib, pkgs, ... }:

let
  home = config.home.homeDirectory;
  datastore = "${home}/datastore";

  # The Arch unit hardcoded `--bind 100.116.127.30`, which only works if the
  # tailnet is up before the process starts and breaks silently if the address
  # ever changes. Resolve it instead, retry while the tailnet comes up, and
  # fail closed rather than binding somewhere reachable by the LAN.
  datastoreHttp = pkgs.writeShellScript "framearch-datastore-http" ''
    set -eu
    port="''${PORT:-8123}"
    attempts=0
    while [ "$attempts" -lt 30 ]; do
      ip="$(${pkgs.tailscale}/bin/tailscale ip -4 2>/dev/null | ${pkgs.coreutils}/bin/head -1 || true)"
      if [ -n "$ip" ]; then
        exec ${pkgs.python3}/bin/python3 -m http.server "$port" \
          --bind "$ip" --directory ${lib.escapeShellArg datastore}
      fi
      attempts=$((attempts + 1))
      sleep 2
    done
    echo "Tailscale IPv4 address did not become available; not binding anywhere else" >&2
    exit 1
  '';

  # Hex remote dictation. The artifact under ~/.local/share/hex-remote is
  # external and not reproducible here: a 73 MB Arch-built Rust binary, a
  # vendored libopenblas, and a 707 MB Parakeet model plus the state from the
  # paired iPhone. Only the sandbox that Arch's /usr supplied is replaced.
  #
  # What Arch's run.sh got from the distro and NixOS does not have, measured by
  # running the binary rather than reading its script:
  #   * the ELF interpreter /lib64/ld-linux-x86-64.so.2 — nix-ld's shim lives
  #     there, and it execs the loader named by NIX_LD, so /run/current-system
  #     must be bound in and both variables must be set explicitly: the script
  #     runs under `--clearenv`, which strips them. Without this the process
  #     dies in exec (the same failure the Halo Box unit had).
  #   * libvulkan.so.1, libssl.so.3, libcrypto.so.3, libxkbcommon.so.0,
  #     libasound.so.2 and libstdc++ from /usr/lib, and libgfortran.so.5 for the
  #     vendored OpenBLAS (found by running it: "error while loading shared
  #     libraries: libgfortran.so.5"). This build links OpenSSL *3*, unlike the
  #     Halo Box router which needs 4.
  #   * /etc/ssl, /etc/resolv.conf and /etc/hosts, which on NixOS are symlinks
  #     into /run; binding all of /etc read-only covers them, and the resolver
  #     also needs /run/systemd/resolve.
  hexRemoteDir = "${home}/.local/share/hex-remote";

  hexRemoteLibs = lib.makeLibraryPath [
    pkgs.vulkan-loader
    pkgs.openssl
    pkgs.libxkbcommon
    pkgs.alsa-lib
    pkgs.stdenv.cc.cc.lib
    pkgs.gfortran.cc.lib
  ];

  # Installed as $dir/run.sh, which is the file upstream's start.py spawns as
  # its own sibling; start.py, bin/, lib/, data/ and home/ stay untouched.
  # The artifact path is baked in rather than derived from $0: the installed
  # file is a symlink into the store, so $0 names the store directory.
  hexRemoteSandbox = pkgs.writeShellScript "hex-remote-run" ''
    set -eu
    D=${lib.escapeShellArg hexRemoteDir}
    if [ "$#" -eq 0 ]; then
      set -- service --embedded
    fi
    exec ${pkgs.bubblewrap}/bin/bwrap \
      --unshare-all --share-net --die-with-parent --new-session \
      --ro-bind /nix /nix \
      --ro-bind /etc /etc \
      --ro-bind-try /lib64 /lib64 \
      --ro-bind /run/current-system /run/current-system \
      --ro-bind /run/opengl-driver /run/opengl-driver \
      --ro-bind-try /run/systemd/resolve /run/systemd/resolve \
      --proc /proc --dev /dev --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys \
      --tmpfs /tmp \
      --ro-bind "$D/bin" /work/bin --ro-bind "$D/lib" /work/lib \
      --bind "$D/data" /work/data --bind "$D/home" /work/home \
      --chdir /work --clearenv \
      --setenv PATH ${pkgs.coreutils}/bin --setenv HOME /work/home \
      --setenv LD_LIBRARY_PATH "/work/lib:${hexRemoteLibs}" \
      --setenv NIX_LD /run/current-system/sw/share/nix-ld/lib/ld.so \
      --setenv NIX_LD_LIBRARY_PATH "/run/current-system/sw/share/nix-ld/lib:${hexRemoteLibs}" \
      --setenv HEX_APPLICATION_SUPPORT_DIR /work/data \
      --setenv HEX_REMOTE_PORT 47839 --setenv RUST_LOG info \
      /work/bin/hex "$@"
  '';

  # The dashboard's own toolchain is mise's node 24; the project pins it and
  # reinstalling node another way would change what the dev server builds with.
  miseNodeBin = "${home}/.local/share/mise/installs/node/24/bin";
  evidenceProject = "${home}/projects/housing-data-analysis";

  # Kept in a script, not inline: systemd does not accept a newline inside an
  # Exec line ("Unbalanced quoting ... unit will not be started"), which
  # `systemd-analyze --user verify` caught before this reached the machine.
  #
  # The clean-tree check excludes `.pi`. That directory is agent bookkeeping
  # tracked in the repository, and the todos tool moves closed notes into
  # `.pi/todos/.trash` whenever it is used, so a whole-tree check keeps the API
  # down for something that is not code: measured 2026-12-08, the checkout held
  # six deleted `.pi/todos/*.md` files, zero code changes, and the unit refused
  # to start — the same symptom that made it look like a migration failure.
  # Any change under any other path still stops the service.
  aanbestedingenPreflight = pkgs.writeShellScript "aanbestedingen-preflight" ''
    set -eu
    cd ${home}/aanbestedingen
    test "$(${pkgs.git}/bin/git rev-parse --abbrev-ref HEAD)" = main
    ${pkgs.git}/bin/git diff --quiet -- . ':(exclude).pi'
    ${pkgs.git}/bin/git diff --quiet --cached -- . ':(exclude).pi'
    test -s ${home}/datastore/aanbestedingen/stores/tenders.duckdb
    test -s ${home}/datastore/aanbestedingen/kbo/kbo_enrich.duckdb
  '';

  # `just serve-prod <bind-ip> <port> <tenders> <kbo>`. The Arch unit passed a
  # literal `100.116.127.30`; resolve it instead, for the same reason the
  # datastore unit does — a literally-bound tailnet address turns a slow tailnet
  # into a crash loop, and an address change into a silent move.
  # `just serve-prod` shells out to cargo (rustup's proxy in ~/.cargo/bin) and
  # git; both are named so a unit PATH cannot silently lose one.
  preflightPath = lib.concatStringsSep ":" [
    "${home}/.cargo/bin"
    "${pkgs.git}/bin"
    "${pkgs.coreutils}/bin"
    "/run/current-system/sw/bin"
  ];

  aanbestedingenServe = pkgs.writeShellScript "aanbestedingen-serve" ''
    set -eu
    attempts=0
    while [ "$attempts" -lt 30 ]; do
      ip="$(${pkgs.tailscale}/bin/tailscale ip -4 2>/dev/null | ${pkgs.coreutils}/bin/head -1 || true)"
      if [ -n "$ip" ]; then
        # The repo's rust-toolchain.toml pins rustc; an inherited
        # RUSTUP_TOOLCHAIN would override it and build with the wrong compiler.
        unset RUSTUP_TOOLCHAIN
        exec ${pkgs.just}/bin/just serve-prod "$ip" 18000 \
          ${lib.escapeShellArg "${home}/datastore/aanbestedingen/stores/tenders.duckdb"} \
          ${lib.escapeShellArg "${home}/datastore/aanbestedingen/kbo/kbo_enrich.duckdb"}
      fi
      attempts=$((attempts + 1))
      sleep 2
    done
    echo "Tailscale IPv4 address did not become available; not binding anywhere else" >&2
    exit 1
  '';
in
{
  systemd.user.services.framearch-datastore-http = {
    Unit = {
      Description = "Read-only HTTP access to the Framearch datastore over Tailscale";
      # The tailnet address may not exist yet at boot; keep retrying instead of
      # giving up after systemd's default five starts in ten seconds.
      StartLimitIntervalSec = 0;
    };
    Service = {
      Type = "simple";
      WorkingDirectory = "/";
      ExecStart = "${datastoreHttp}";
      Restart = "on-failure";
      RestartSec = 15;
      # Same confinement as the Arch unit: read-only view of one directory,
      # nothing else of $HOME visible, and a private /tmp.
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ datastore ];
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
      UMask = "0077";
    };
    Install.WantedBy = [ "default.target" ];
  };

  # The only file inside the artifact directory that NixOS owns. Mode 0755 so
  # the supervisor's `subprocess.Popen` can exec it; the existing Arch script is
  # moved aside by home-manager.backupFileExtension (a regular file, unlike the
  # wants symlinks that aborted activation twice).
  home.file.".local/share/hex-remote/run.sh" = {
    source = hexRemoteSandbox;
    executable = true;
  };

  systemd.user.services.hex-remote = {
    Unit = {
      Description = "Hex remote dictation (Parakeet v3)";
      StartLimitIntervalSec = 120;
      StartLimitBurst = 5;
    };
    Service = {
      # start.py is upstream's supervisor: it spawns run.sh, waits for the
      # single readiness line on stdout, notifies systemd, then drains that pipe
      # so the handoff's authentication token never reaches the journal. Running
      # it under the store's python3 also replaces the Arch `/usr/bin/python3`,
      # which on NixOS only existed when envfs happened to resolve it.
      Type = "notify";
      NotifyAccess = "main";
      ExecStartPre = "${pkgs.coreutils}/bin/test -x ${hexRemoteDir}/bin/hex";
      ExecStart = "${pkgs.python3}/bin/python3 ${hexRemoteDir}/start.py";
      Restart = "on-failure";
      RestartSec = 3;
      TimeoutStartSec = 60;
      TimeoutStopSec = 25;
      KillMode = "mixed";
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
      MemoryHigh = "6G";
      MemoryMax = "8G";
      TasksMax = 256;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # Rexume follows the Rex server and reopens the conversations of the panes it
  # restores. The Arch unit passed `--rex /usr/bin/rex`; here the rex client is
  # the one the Rex flake's module installs, so it is named by its store path
  # instead of relying on envfs to answer for /usr/bin.
  #
  # `%t` is the user manager's runtime directory, which is also what Rexume
  # defaults to on Linux; naming it keeps the unit honest if it is ever started
  # outside a normal login session.
  systemd.user.services.rexume = {
    Unit = {
      Description = "Rexume agent conversation recovery";
      After = [ "rex.service" ];
    };
    Service = {
      Type = "simple";
      ExecStart = lib.concatStringsSep " " [
        "${home}/.local/bin/rexume"
        "daemon"
        "--rex ${config.programs.rex.package}/bin/rex"
        "--server unix://%t/rex/server.sock"
      ];
      Environment = [ "PI_CODING_AGENT_DIR=${home}/dotfiles/pi/agent" ];
      Restart = "always";
      RestartSec = 2;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # The housing Evidence dashboard. Its Arch unit had been dead for days before
  # the migration, for a reason unrelated to NixOS: the project directory was
  # renamed from `spanish-housing-data-analysis` to `housing-data-analysis`, and
  # systemd could not chdir into the old path. The restart storm on the first
  # NixOS boot was that same stale path, so this port fixes the path rather than
  # preserving a unit that could not run.
  #
  # `make` and `flock` come from the store; node stays on mise's install, which
  # is the toolchain the project pins, and it runs here because nix-ld supplies
  # the interpreter for foreign binaries.
  systemd.user.services.housing-evidence = {
    Unit = {
      Description = "Spanish housing Evidence dashboard (dev server, localhost:3000)";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
    Service = {
      Type = "simple";
      WorkingDirectory = "${evidenceProject}/evidence-dev";
      Environment = [
        "PATH=${miseNodeBin}:/run/current-system/sw/bin"
        # npm runs package scripts through sh; Vite/Evidence want a UTF-8 locale.
        "LANG=en_US.UTF-8"
      ];
      # The lock directory must exist before flock names a file inside it, and
      # the scaffold step is cheap and idempotent: it symlinks the shared
      # pages/sources/static trees and copies package.json into the dev tree.
      ExecStartPre = [
        "${pkgs.coreutils}/bin/mkdir -p ${evidenceProject}/evidence-dev/.evidence"
        "${pkgs.gnumake}/bin/make -C ${evidenceProject} evidence-dev-scaffold"
      ];
      ExecStart = lib.concatStringsSep " " [
        "${pkgs.util-linux}/bin/flock" "-n"
        "${evidenceProject}/evidence-dev/.evidence/template.lock"
        "${miseNodeBin}/npm" "run" "dev" "--" "--host" "127.0.0.1"
      ];
      Restart = "on-failure";
      RestartSec = 10;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # The Tenderpad API. Its preflight is deliberate and stays: it refuses to
  # serve a checkout that is not `main` with nothing uncommitted, because the
  # code that serves must be the code that was reviewed. What changes is only
  # the platform: store `bash`/`git`/`just` instead of `/bin/bash -lc` and a
  # PATH that assumed Arch.
  systemd.user.services.aanbestedingen-api = {
    Unit = {
      Description = "Aanbestedingen (Tenderpad) API and dashboard on the tailnet";
      Documentation = "https://github.com/huaxel/tenderpad";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
      StartLimitIntervalSec = 0;
    };
    Service = {
      Type = "simple";
      WorkingDirectory = "${home}/aanbestedingen";
      EnvironmentFile = "${home}/.config/aanbestedingen/api-token.env";
      Environment = [ "PATH=${preflightPath}" ];
      ExecStartPre = "${aanbestedingenPreflight}";
      ExecStart = "${aanbestedingenServe}";
      Restart = "always";
      RestartSec = 15;
      TimeoutStartSec = "20min";
      NoNewPrivileges = true;
      PrivateTmp = true;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # Home Manager's collision check runs BEFORE the link phase, so ordering this
  # hook against `linkGeneration` is too late. From the pinned home-manager
  # (f06f91a, modules/files.nix): `checkLinkTargets` is
  # `entryBefore [ "writeBoundary" ]` and `linkGeneration` is
  # `entryAfter [ "writeBoundary" ]`. Measured 2026-12-08: ordering the cleanup
  # before `linkGeneration` let `nixos-rebuild switch` abort twice with
  # "Existing file '.../default.target.wants/framearch-datastore-http.service'
  # would be clobbered", because the check had already run.
  #
  # The check is also unforgiving about symlinks: `check-link-targets.sh`
  # accepts an existing link only if it resolves into
  # `*-home-manager-files/*`. A link pointing at the legacy unit in `$HOME` is
  # a collision, and `home-manager.backupFileExtension` does not help — it moves
  # regular files aside and never touches a symlink.
  #
  # So this removes exactly the links *this generation* is about to create,
  # taken from the new generation's own `home-files` tree, and only where the
  # existing link resolves outside the store. Nothing else is touched: links
  # for units Home Manager does not own stay put, because three unported units
  # (`aanbestedingen-api`, `housing-evidence`, `rexume`) are still enabled that
  # way and deleting their links would silently disable them. That
  # also means a later port needs no edit here.
  home.activation.cleanLegacyWants = lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
    if newGenFiles="$(${pkgs.coreutils}/bin/readlink -e "$newGenPath/home-files")"; then
      while IFS= read -r -d "" source; do
        rel="''${source#"$newGenFiles"/}"
        case "$rel" in
          # Only enablement links; the unit file itself is handled by
          # home-manager.backupFileExtension.
          *.wants/*) ;;
          *) continue ;;
        esac
        link="$HOME/$rel"
        # Both targets absent and real files are the check's business, not ours.
        [ -L "$link" ] || continue
        target="$(${pkgs.coreutils}/bin/readlink -f "$link" || true)"
        case "$target" in
          # Already ours; linkGeneration only re-points it.
          /nix/store/*) ;;
          *)
            $VERBOSE_ECHO "Removing stale wants link $link (was: $target)"
            $DRY_RUN_CMD ${pkgs.coreutils}/bin/rm -f "$link"
            ;;
        esac
      # findutils, not coreutils: coreutils ships no `find`, and a wrong path
      # here fails the process substitution silently, leaving every stale link
      # in place (measured: the hook then reports success and the check still
      # aborts the switch).
      done < <(${pkgs.findutils}/bin/find "$newGenFiles" -path '*.wants/*' -print0)
    fi

    # Second pass: enablement links that resolve nowhere. Arch's systemd shipped
    # `systemd-tmpfiles-*` in /usr/lib/systemd/user, and the pre-migration Home
    # Manager generation lived in a store path that is now garbage collected, so
    # both leave links pointing at paths this root will never have: systemd
    # tries to load them at every login and fails. A link that resolves nowhere
    # cannot enable anything, so removing it cannot disable a unit — unlike a
    # live link to an unported unit, which the pass above leaves alone on
    # purpose. Measured 2026-12-08: three such links survived the switch
    # (`basic.target.wants/systemd-tmpfiles-setup.service`,
    # `timers.target.wants/systemd-tmpfiles-clean.timer`, and
    # `default.target.wants/memoryfield-embed.service` from the Arch profile).
    for link in "$HOME"/.config/systemd/user/*.wants/*; do
      [ -L "$link" ] || continue
      if [ ! -e "$link" ]; then
        $VERBOSE_ECHO "Removing dangling wants link $link (was: $(${pkgs.coreutils}/bin/readlink "$link"))"
        $DRY_RUN_CMD ${pkgs.coreutils}/bin/rm -f "$link"
      fi
    done
  '';
}
