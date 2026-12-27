{ config, ... }:

{
  # Export the home directory over the tailnet, matching framearch.
  # 4450 rather than 445: WSL mirrored networking shares the Windows port
  # space and Windows SMB already owns 445 (the retired arch-wsl distro used
  # 4450 for the same reason). Passwords are per-host state: set with
  # `sudo smbpasswd -a juan`.
  services.samba = {
    enable = true;
    # NetBIOS name service is not needed for SMB2 by hostname/IP, and nmbd
    # exits 1 under WSL's mirrored networking; smbd is the only daemon used.
    nmbd.enable = false;
    openFirewall = false;
    settings = {
      global = {
        workgroup = "WORKGROUP";
        "server string" = config.networking.hostName;
        security = "user";
        "map to guest" = "never";
        "server min protocol" = "SMB2";
        "smb ports" = "4450";
        "hosts allow" = "100.64.0.0/10 fd7a:115c:a1e0::/48";
        "load printers" = "no";
        "disable spoolss" = "yes";
      };
      nixos-wsl-home = {
        path = "/home/juan";
        browseable = "yes";
        "read only" = "no";
        "valid users" = "juan";
        "inherit permissions" = "yes";
        "ea support" = "yes";
      };
    };
  };
}
