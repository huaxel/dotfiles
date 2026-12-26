# User services that were hand-written in ~/.config/systemd/user on CachyOS,
# ported so NixOS owns them.
#
# The bar for a port: the service must be provable here without watching it
# for a week. `framearch-datastore-http` qualifies — it is one python3 stdlib
# process, it reads nothing but a directory, and it can be exercised with a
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
    test -s ${home}/.config/aanbestedingen/motherduck.env
  '';

  # `just serve-prod <bind-ip> <port> <tenders> <kbo>`. The Arch unit passed a
  # literal `100.116.127.30`; resolve it instead, for the same reason the
  # datastore unit does — a literally-bound tailnet address turns a slow tailnet
  # into a crash loop, and an address change into a silent move.
  # `just serve-prod` shells out to cargo (rustup's proxy in ~/.cargo/bin) and
  # git; both are named so a unit PATH cannot silently lose one.
  #
  # gcc is here because `cargo run --release` links whenever a source file is newer
  # than the binary: a binary, a build script or a proc macro. Without a linker that
  # is `linker `cc` not found`, and Restart=always turns it into a restart loop — it
  # happened twice on 2026-12-12, once read as a scoring failure. `just build-api`
  # remains the way to rebuild deterministically, but the unit no longer dies when it
  # has to rebuild itself.
  preflightPath = lib.concatStringsSep ":" [
    "${home}/.cargo/bin"
    "${pkgs.git}/bin"
    "${pkgs.coreutils}/bin"
    "${pkgs.gcc}/bin"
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
          md:tenderpad_api md:tenderpad_api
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
      EnvironmentFile = [
        "${home}/.config/aanbestedingen/api-token.env"
        "${home}/.config/aanbestedingen/motherduck.env"
      ];
      Environment = [ "PATH=${preflightPath}" "CARGO_BUILD_JOBS=4" ];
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

  # The daily /tmp janitor. It was the last user unit still running from Arch:
  # the script is in this repository, but the unit was never declared, so it
  # survived the migration only because `~/.config/systemd/user` is shared.
  # Report-only by design — it never deletes; the tool that owns a scratch
  # directory decides that.
  systemd.user.services.tmp-janitor = {
    Unit = {
      Description = "Report old scratch candidates (no deletion)";
      Documentation = [ "file://${home}/dotfiles/scripts/tmp-janitor.sh" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${home}/dotfiles/scripts/tmp-janitor.sh";
      # Scanning /tmp must never compete with a model load.
      Nice = 10;
      IOSchedulingClass = "idle";
    };
  };

  systemd.user.timers.tmp-janitor = {
    Unit = {
      Description = "Daily /tmp janitor";
      Documentation = [ "file://${home}/dotfiles/scripts/tmp-janitor.sh" ];
    };
    Timer = {
      OnCalendar = "*-*-* 03:15:00";
      RandomizedDelaySec = "15m";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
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

    # Third pass: the unit files those links pointed at. When a unit moves from
    # the Home Manager profile to the system (memoryfield-embed did, once NixOS
    # owned the port), the old profile stops managing its file, so
    # linkGeneration never re-points it and the link outlives the store path it
    # names. Scoped to store-pointing symlinks that resolve nowhere: a live link
    # and a link into somewhere outside the store are both left alone.
    for link in "$HOME"/.config/systemd/user/*.service \
      "$HOME"/.config/systemd/user/*.timer \
      "$HOME"/.config/systemd/user/*.socket \
      "$HOME"/.config/systemd/user/*.path; do
      [ -L "$link" ] || continue
      [ -e "$link" ] && continue
      target="$(${pkgs.coreutils}/bin/readlink "$link")"
      case "$target" in
        /nix/store/*)
          $VERBOSE_ECHO "Removing dangling unit link $link (was: $target)"
          $DRY_RUN_CMD ${pkgs.coreutils}/bin/rm -f "$link"
          ;;
      esac
    done
  '';
}
