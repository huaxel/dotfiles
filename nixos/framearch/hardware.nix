# Hardware profile: framearch - AMD Ryzen AI MAX+ 395 ("Strix Halo"),
# Radeon 8060S iGPU with 62 GiB unified memory, two WD Black SN850X NVMe
# drives, MediaTek MT7925 Wi-Fi 7, Realtek 5 GbE.
#
# Install contract (2026-12-07): no repartitioning. The existing btrfs
# filesystem on nvme0n1p2 already holds CachyOS in `@`/@home; NixOS gets its
# own `@nixos` subvolume beside them and boots from the same partition. The
# snapshot deletion freed ~160 GiB, so there was no reason to shrink anything.
#
# Two subvolumes are deliberately SHARED with CachyOS, and that is the point of
# this layout:
#
#   @home   both systems mount it at /home, so Home Manager activation runs
#           against the real dotfiles checkout instead of a staging copy.
#   /@/nix  both systems mount it at /nix (note the leading slash: it is a
#           directory inside `@`, which CachyOS mounts at /). Sharing the store
#           is what keeps ~/.config symlinks valid in both systems: the same
#           store paths exist either way. GC stays safe because each system's
#           profile generations are roots in the same store.
{ config, lib, pkgs, modulesPath, ... }:

let
  # /mnt/ai_models is the second NVMe (ext4, model store). It predates NixOS,
  # must never be reformatted, and is referenced by UUID.
  aiModelsUuid = "fcef66f9-3a98-42ff-83f6-890cb249a22e";

  # nvme0n1p2: one btrfs filesystem holding every subvolume on this disk.
  rootUuid = "75cfff74-fbd4-4663-b3e0-f01745f13e58";

  btrfsFs = subvol: {
    device = "/dev/disk/by-uuid/${rootUuid}";
    fsType = "btrfs";
    options = [
      "subvol=${subvol}"
      "compress=zstd:3"
      "noatime"
      "ssd"
      "discard=async"
      "space_cache=v2"
    ];
  };
in
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  boot.initrd.availableKernelModules = [
    "nvme"
    "xhci_pci"
    "usbhid"
    "usb_storage"
    "sd_mod"
    "thunderbolt"
  ];
  boot.kernelModules = [ "kvm-amd" "amdgpu" ];
  # CachyOS booted 7.3.x here; `latest` is the closest thing NixOS offers and
  # Strix Halo needs a recent amdgpu/RADV pair. Pin this if `latest` breaks.
  boot.kernelPackages = lib.mkDefault pkgs.linuxPackages_latest;

  # Strix Halo exposes system memory to the iGPU as GTT. The default guard band
  # (~50% of RAM) silently caps usable VRAM, which shows up as model-load
  # failures rather than an error. These are the values CachyOS booted with:
  # no GTT cap and 52 GiB of TTM pages (13631488 * 4 KiB).
  boot.kernelParams = [
    "amdgpu.gttsize=-1"
    "amdgpu.noretry=0"
    "ttm.pages_limit=13631488"
    "ttm.page_pool_size=13631488"
    "iommu=pt"
    "nowatchdog"
  ];

  hardware.enableRedistributableFirmware = true;
  hardware.cpu.amd.updateMicrocode = true;
  hardware.bluetooth.enable = true;

  # mesa/Vulkan are the defaults; the iGPU needs RADV (Vulkan) and VA-API.
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs; [
      libva-utils
      vulkan-loader
      vulkan-tools
    ];
  };

  # CachyOS ran a 62 GiB zram swap with swappiness 150 (memcpy-backed swap is
  # cheap). Keeping both avoids OOM kills on 27B-model loads and keeps the
  # behaviour the model presets were tuned against.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 100;
  };
  boot.kernel.sysctl."vm.swappiness" = 150;

  # NixOS's own root. /boot is a directory inside it, so GRUB reads kernels
  # from btrfs and the 300 MiB ESP never holds a kernel - `copyKernels` only
  # turns itself on when /boot is a separate partition, and here it is not.
  fileSystems."/" = btrfsFs "@nixos";

  # The existing ESP (nvme0n1p1), mounted where CachyOS already mounts it.
  # NixOS adds /EFI/nixos beside /EFI/cachyos; both bootloaders stay.
  fileSystems."/boot/efi" = {
    device = "/dev/disk/by-uuid/CA99-5E0A";
    fsType = "vfat";
    options = [ "fmask=0077" "dmask=0077" ];
  };

  # See the header: shared with CachyOS on purpose.
  fileSystems."/home" = btrfsFs "@home";
  fileSystems."/nix" = btrfsFs "/@/nix" // { neededForBoot = true; };

  # nofail: an absent or unplugged model disk must not block boot. Services
  # that need it wait/retry instead (see ai-stack.nix).
  fileSystems."/mnt/ai_models" = {
    device = "/dev/disk/by-uuid/${aiModelsUuid}";
    fsType = "ext4";
    options = [ "nofail" "x-systemd.device-timeout=15s" "noatime" ];
  };

  swapDevices = [ ];
}
