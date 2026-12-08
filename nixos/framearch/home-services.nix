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
}
