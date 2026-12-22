# Filesystems for the Aurora Installer's NixOS layout (unencrypted default).
# Aurora's image module (modules/image.nix in nixos-aurora) mounts these by
# label. That module is not imported on an existing layout (it owns image
# identity, the first-boot wizard and stateVersion), so the mounts are
# repeated here. If encryption or a custom disk split was chosen in the
# installer, replace this block with the fileSystems from the Mac's generated
# /etc/nixos/machine.nix.
{ config, lib, ... }:

{
  fileSystems."/" = {
    device = "/dev/disk/by-label/AURORA_ROOT";
    fsType = "btrfs";
    options = [ "subvol=root" "compress=zstd:1" ];
  };
  fileSystems."/home" = {
    device = "/dev/disk/by-label/AURORA_ROOT";
    fsType = "btrfs";
    options = [ "subvol=home" "compress=zstd:1" ];
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-label/AURORA_BOOT";
    fsType = "ext4";
  };
  fileSystems."/boot/efi" = {
    device = "/dev/disk/by-label/AURORA_EFI";
    fsType = "vfat";
  };

  boot.loader.efi.efiSysMountPoint = lib.mkDefault "/boot/efi";
}
