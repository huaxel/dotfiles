# User services that were hand-written in ~/.config/systemd/user on CachyOS,
# ported so NixOS owns them.
#
# The bar for a port: the service must be provable here without watching it
# for a week. `framearch-datastore-http` qualifies — it is one python3 stdlib
# process, it reads nothing but a directory, and it can be exercised with a
# single curl.
#
# Not listed here, because each needs a decision rather than a path swap:
# `aanbestedingen-api` (cargo + just + an API token), `hex-remote` (python plus
# a model download), `housing-evidence` (mise-managed node dev server),
# `rexume` (hardcodes `--rex /usr/bin/rex`), and the five GitHub Actions
# runners (each needs a fresh registration token).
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
  # for units Home Manager does not own stay put, because four unported units
  # (`aanbestedingen-api`, `hex-remote`, `housing-evidence`, `rexume`) are still
  # enabled that way and deleting their links would silently disable them. That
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
