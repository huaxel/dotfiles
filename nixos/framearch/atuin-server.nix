# Atuin sync server for the tailnet, plus the Caddy edge and off-host backup.
#
# Clients on framearch, nixos-wsl and macbook sync E2EE records (shell history,
# captured output and Atuin Threads) to this server. The server only stores
# ciphertext records and account metadata; clients mint and keep the encryption
# key (~/.local/share/atuin/key).
#
# Why Caddy on a fixed tailnet address instead of port 80/443: 80 is forwarded
# to the Pi ingress (ai-stack.nix), 8443 is already published by `tailscale
# serve` (to 127.0.0.1:4173), and the proxy binds only the Tailscale IPv4
# address, so the service fails closed while the tailnet is down and is never
# reachable on the LAN. Plain HTTP is deliberate: Tailscale already encrypts the
# tailnet hop, Atuin's payloads are E2EE, and only the login exchange relies on
# the transport. Put Caddy TLS in front if the threat model changes.
#
# First run: create the server-side account once after the unit is up
# (open_registration is off):
#   sudo -u atuin env ATUIN_CONFIG_DIR=/var/lib/atuin \
#     ATUIN_DB_URI=sqlite:///var/lib/atuin/atuin.db \
#     atuin-server admin user create --email you@example.com juan
# then on each client:
#   atuin login -u juan
#   atuin key         # on an existing machine; paste it into `atuin login -k`
#
# Restore (exercised 2026-12-17 against a live snapshot, not assumed): stop the
# unit, gunzip the newest atuin-*.db.gz from the backup target into
# /var/lib/atuin/atuin.db, check `PRAGMA integrity_check` returns ok, start the
# unit, then repoint clients with `atuin setup --only --sync <url>`. A fresh
# client pulled the whole store back (1,189,234 records, 2.1G records.db,
# history rebuilt to 13,055 rows), so a snapshot is a complete restore point and
# restoring needs no key: the backup is ciphertext records plus account rows.
#
# Scale note (measured 2026-12-17 at 1.9M records): every sync calls
#   SELECT host, tag, MAX(idx) AS idx FROM store WHERE user_id = ? GROUP BY host, tag
# which scans the whole (user_id, host, tag, idx) index in SQLite: 1.6-1.8s per
# call, one sqlx slow-statement warning per sync. It returns two rows and the
# cost grows linearly with the store, so ~10M records is ~10s. Upstream tried a
# store_idx_cache table for exactly this and dropped it again (migration
# 20260827000000_drop-store-idx-cache). Revisit before the store grows ~5x; the
# client's per-request timeout is the ceiling that matters.
{ config, lib, pkgs, ... }:

let
  dataDir = "/var/lib/atuin";
  tailnetPort = 18443;

  # Same patched Atuin the clients use; the max_request_size fix is what lets a
  # page of large session records through (see pkgs/atuin.nix).
  atuin = pkgs.callPackage ../../pkgs/atuin.nix { };

  caddyfile = pkgs.writeText "atuin-Caddyfile" ''
    {
    	auto_https off
    	admin off
    	persist_config off
    }

    http://:${toString tailnetPort} {
    	bind {$ATUIN_TAILNET_IP}
    	reverse_proxy 127.0.0.1:8888
    }
  '';

  # Resolve the tailnet address at start instead of hardcoding a 100.x IP:
  # a re-enrolled node gets a new address and a hardcoded bind then fails
  # silently or, worse, binds somewhere reachable by the LAN.
  proxy = pkgs.writeShellScript "atuin-proxy" ''
    set -eu
    attempts=0
    while [ "$attempts" -lt 30 ]; do
      ip="$(${pkgs.tailscale}/bin/tailscale ip -4 2>/dev/null | ${pkgs.coreutils}/bin/head -1 || true)"
      if [ -n "$ip" ]; then
        export ATUIN_TAILNET_IP="$ip"
        exec ${pkgs.caddy}/bin/caddy run --config ${caddyfile} --adapter caddyfile
      fi
      attempts=$((attempts + 1))
      sleep 2
    done
    echo "Tailscale IPv4 address did not become available; not binding anywhere else" >&2
    exit 1
  '';
in
{
  users.users.atuin = {
    isSystemUser = true;
    group = "atuin";
    home = dataDir;
  };
  users.groups.atuin = { };

  systemd.services.atuin-server = {
    description = "Atuin sync server (E2EE history, output and threads)";
    documentation = [ "https://docs.atuin.sh/main/self-hosting/" ];
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      User = "atuin";
      Group = "atuin";
      StateDirectory = "atuin";
      StateDirectoryMode = "0770";
      UMask = "0027";
      Environment = [
        "ATUIN_CONFIG_DIR=${dataDir}"
        "ATUIN_HOST=127.0.0.1"
        "ATUIN_PORT=8888"
        "ATUIN_DB_URI=sqlite://${dataDir}/atuin.db"
        "ATUIN_OPEN_REGISTRATION=false"
      ];
      ExecStart = "${atuin}/bin/atuin-server start";
      Restart = "on-failure";
      RestartSec = 5;
      # Hardening from the upstream systemd unit.
      CapabilityBoundingSet = "";
      AmbientCapabilities = "";
      NoNewPrivileges = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      PrivateTmp = true;
      PrivateDevices = true;
      LockPersonality = true;
    };
  };

  systemd.services.atuin-proxy = {
    description = "Caddy reverse proxy for the Atuin sync server on the tailnet";
    wantedBy = [ "multi-user.target" ];
    after = [ "atuin-server.service" "tailscaled.service" ];
    requires = [ "atuin-server.service" ];
    wants = [ "tailscaled.service" ];
    # The ExecStart resolves the tailnet address once. Without partOf, a
    # tailscaled restart (every nixos-switch) or a re-enrolled node leaves Caddy
    # bound to an address the interface no longer owns: clients fail to connect
    # while the unit still reports active.
    partOf = [ "tailscaled.service" ];
    serviceConfig = {
      DynamicUser = true;
      StateDirectory = "atuin-proxy";
      Environment = [
        "HOME=/var/lib/atuin-proxy"
        "XDG_CONFIG_HOME=/var/lib/atuin-proxy"
        "XDG_DATA_HOME=/var/lib/atuin-proxy"
      ];
      ExecStart = proxy;
      Restart = "on-failure";
      RestartSec = 5;
      NoNewPrivileges = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
      CapabilityBoundingSet = "";
      AmbientCapabilities = "";
    };
  };

  # Snapshot the SQLite database with its online backup API and ship the gzipped
  # copy to lenovo-lola (lenovo-lola is the reachable headless home server;
  # acerpepe was the original target but its TCP/22 is timing out). The DB
  # contains only E2EE records and account metadata, so the backup never needs
  # the clients' encryption keys.
  systemd.services.atuin-backup = {
    description = "Back up the Atuin server database to lenovo-lola";
    after = [ "atuin-server.service" "network-online.target" ];
    wants = [ "network-online.target" ];
    # The script now fails loudly (failed verification, snapshot that stopped
    # matching its recorded sha256). Without this, "loudly" means one journal
    # line nobody reads, and the oldest snapshot quietly becomes the newest.
    onFailure = [ "atuin-backup-notify@%n.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = "juan";
      SupplementaryGroups = [ "atuin" ];
      UMask = "0077";
      ExecStart = "${pkgs.bash}/bin/bash ${../../scripts/backup-atuin.sh}";
      Environment = [
        "PATH=${lib.makeBinPath [ pkgs.sqlite pkgs.gzip pkgs.openssh pkgs.coreutils ]}"
      ];
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      PrivateTmp = true;
      NoNewPrivileges = true;
      ReadOnlyPaths = [ dataDir ];
    };
  };

  # System-level twin of the user notify template: the same ntfy URL from
  # juan's home, but it reads the system journal, which is where atuin-backup
  # logs. Runs as juan because the URL file is his, not root's.
  #
  # `path` must sit next to serviceConfig, not inside it: systemd has no `path`
  # service option, so a nested one is emitted as an ignored `path=` key and the
  # unit keeps the default PATH, which has no curl. That is how the notifier
  # ended up unable to send anything, failing exactly the way it was meant to
  # catch.
  systemd.services."atuin-backup-notify@" = {
    description = "Failure notification for %i";
    path = [ pkgs.curl pkgs.systemd ];
    serviceConfig = {
      Type = "oneshot";
      User = "juan";
      Environment = [ "HOME=${config.users.users.juan.home}" ];
      ExecStart = "${pkgs.bash}/bin/bash ${../../scripts/notify-system-failure.sh} %i";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      PrivateTmp = true;
    };
  };

  systemd.timers.atuin-backup = {
    description = "Daily backup of the Atuin server database";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      RandomizedDelaySec = "30m";
      Persistent = true;
      Unit = "atuin-backup.service";
    };
  };

  # Polled watchdog. Unit state alone is not evidence the stack works: a dead
  # proxy keeps `active` after a tailnet re-number, a disabled backup timer leaves
  # a plausible-looking snapshot directory, and a capture daemon can exit under
  # the user manager with no system unit involved. `OnFailure` does not cover
  # those, and on a unit with Restart=on-failure it pages once per failed start
  # (measured: three alerts from one crash loop), so the check asks the questions
  # a client would and deduplicates its own findings.
  #
  # Exit 1 means "degraded and reported", which the script handles, so only a
  # broken watchdog lands in `systemctl --failed`.
  systemd.services.atuin-health = {
    description = "Health check for the Atuin sync stack";
    onFailure = [ "atuin-backup-notify@%n.service" ];
    # Same trap as the notifier above: this must be the unit-level option, or
    # curl, ssh and tailscale are all missing from the unit's PATH.
    path = [ pkgs.curl pkgs.systemd pkgs.openssh pkgs.coreutils pkgs.tailscale ];
    serviceConfig = {
      Type = "oneshot";
      User = "juan";
      StateDirectory = "atuin-health";
      StateDirectoryMode = "0750";
      # systemctl --user talks to juan's manager, which needs his runtime dir;
      # juan has linger enabled, so the manager exists without a login session.
      Environment = [
        "HOME=${config.users.users.juan.home}"
        "XDG_RUNTIME_DIR=/run/user/${toString config.users.users.juan.uid}"
      ];
      ExecStart = "${pkgs.bash}/bin/bash ${../../scripts/check-atuin-health.sh}";
      SuccessExitStatus = [ 1 ];
      TimeoutStartSec = 90;
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  systemd.timers.atuin-health = {
    description = "Poll the Atuin sync stack every 15 minutes";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*:0/15";
      RandomizedDelaySec = "30s";
      Unit = "atuin-health.service";
    };
  };
}

