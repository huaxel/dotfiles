# SOCKS5 endpoint on 127.0.0.1:1055 so the Windows side can reach the tailnet
# through this distro, where MagicDNS (*.ts.net) resolves.
#
# Clients must use the `socks5h://` form. microsocks forwards the SOCKS5
# domain-name request to getaddrinfo(3) here, so the lookup runs inside the
# distro; with plain `socks5://` the client resolves first and tailnet names
# that only WSL knows fail.
#
# Loopback-only on purpose. `networkingMode=mirrored` in .wslconfig makes this
# the same 127.0.0.1 Windows sees, so there is no port forwarding involved and
# neither the LAN nor the tailnet can reach it.
#
# Resolution has two traps, both fixed below (verified 2026-12-09):
#
#   1. The distro's /etc/resolv.conf is WSL-generated and points at the Windows
#      stub resolver (10.255.255.254), which answers NXDOMAIN for *.ts.net. So
#      the service gets a private resolv.conf with tailscaled's Quad100
#      (100.100.100.100) first and the distro's nameservers after it. Only the
#      proxy sees this; the rest of the distro keeps the corp DNS search path.
#   2. nscd is active here and caches host lookups using the *host*
#      resolv.conf, so glibc never reaches the private one. The service mounts
#      an empty dir over /run/nscd to take nscd out of its lookup path.
#
# Symptom without both: `socks5h://` requests to <host>.<tailnet>.ts.net fail
# with curl error 97 ("cannot complete SOCKS5 connection") and the Windows Rex
# GUI cannot reach nixos-wsl-rex.
{ pkgs, ... }:

let
  addr = "127.0.0.1";
  port = 1055;
  magicDns = "100.100.100.100";
  # Kept outside the proxy's own runtime dir: the bind mount is set up before
  # ExecStartPre runs, so the file has to exist already.
  resolvConfDir = "/run/socks-proxy-conf";

  writeResolvConf = pkgs.writeShellScript "socks-proxy-resolv-conf" ''
    set -eu
    install -d -m 0755 ${resolvConfDir}
    tmp=$(mktemp ${resolvConfDir}/.resolv.conf.XXXXXX)
    {
      echo "nameserver ${magicDns}"
      # Fallback for "tailscaled is down": glibc only moves on to the next
      # nameserver after a timeout or SERVFAIL, which is exactly that case.
      ${pkgs.gnugrep}/bin/grep -E '^nameserver ' /etc/resolv.conf || true
    } > "$tmp"
    chmod 0644 "$tmp"
    mv "$tmp" ${resolvConfDir}/resolv.conf
  '';
in
{
  environment.systemPackages = [ pkgs.microsocks ];

  systemd.services.socks-proxy-resolv-conf = {
    description = "resolv.conf for the SOCKS5 proxy (MagicDNS first)";
    before = [ "socks-proxy.service" ];
    requiredBy = [ "socks-proxy.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = writeResolvConf;
    };
  };

  systemd.services.socks-proxy = {
    description = "SOCKS5 proxy for the Windows host (${addr}:${toString port})";
    wantedBy = [ "multi-user.target" ];
    wants = [ "tailscaled.service" ];
    requires = [ "socks-proxy-resolv-conf.service" ];
    after = [
      "network.target"
      "tailscaled.service"
      "socks-proxy-resolv-conf.service"
    ];
    serviceConfig = {
      ExecStart = "${pkgs.microsocks}/bin/microsocks -i ${addr} -p ${toString port}";
      # Point this service, and only this service, at MagicDNS.
      BindReadOnlyPaths = [ "${resolvConfDir}/resolv.conf:/etc/resolv.conf" ];
      # Keep nscd's host cache out of the path; it resolves with the distro's
      # resolver and would answer NXDOMAIN for tailnet names.
      InaccessiblePaths = [ "/run/nscd" ];
      Restart = "always";
      RestartSec = 2;
      DynamicUser = true;
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectControlGroups = true;
      # AF_UNIX stays allowed: nss/getaddrinfo may reach a resolver socket.
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native";
    };
  };
}
