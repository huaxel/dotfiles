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
{ pkgs, ... }:

let
  addr = "127.0.0.1";
  port = 1055;
in
{
  environment.systemPackages = [ pkgs.microsocks ];

  systemd.services.socks-proxy = {
    description = "SOCKS5 proxy for the Windows host (${addr}:${toString port})";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.microsocks}/bin/microsocks -i ${addr} -p ${toString port}";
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
