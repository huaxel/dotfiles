# Hardware profile: framearch - AMD Ryzen AI MAX+ 395 ("Strix Halo"),
# Radeon 8060S iGPU with 62 GiB unified memory, two WD Black SN850X NVMe
# drives, MediaTek MT7925 Wi-Fi 7, Realtek 5 GbE.
#
# Install contract (2026-12-07): no repartitioning. The existing btrfs
# filesystem on nvme0n1p2 already holds CachyOS in `@`/@home; NixOS gets its
# own `@nixos` subvolume beside them and boots from the same partition. The
# snapshot deletion freed ~160 GiB, so there was no reason to shrink anything.
#
# CachyOS and its `@` were removed on 2026-12-25. What follows explains why the
# layout looks the way it does; nothing is shared any more.
#
# Two subvolumes were deliberately SHARED with CachyOS, and that is the point of
# this layout:
#
#   @home   both systems mount it at /home, so Home Manager activation runs
#           against the real dotfiles checkout instead of a staging copy.
#
# The store is deliberately NOT shared. CachyOS keeps /nix as a plain DIRECTORY
# inside `@`, and btrfs can mount only whole subvolumes, so reaching it would
# mean mounting `@` and bind-mounting its `nix` to /nix. NixOS treats /nix as
# needed-for-boot unconditionally (`lib.pathsNeededForBoot` hardcodes it), so
# that bind would have to be created inside stage-1 with its source subvolume
# also mounted there, ordered correctly. A mistake in that chain is an
# unbootable system, and the VM test below cannot exercise it: QEMU substitutes
# its own filesystems, so this fstab is never mounted by any test. NixOS
# therefore keeps its own store inside @nixos, at the price of a one-time
# ~10 GiB closure copy at install.
#
# Consequence to know about: both systems share $HOME but not $NIX_STORE, so
# Home Manager symlinks in ~/.config point into whichever store activated last.
# The first NixOS session rewrites them; booting back into CachyOS leaves them
# dangling until `just nix-switch juan@framearch` runs there again. That is the
# documented rollback step, not a data loss.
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
  # failures rather than an error. These are the values CachyOS booted with,
  # except TTM pages: 52 GiB of 62 GiB left the OS almost nothing, and on
  # 2026-12-18 the driver first returned -ENOMEM from amdgpu_gem_va_update_vm
  # and then hung every VM update in amdgpu_sa_bo_new until a reboot.
  # 44 GiB (11534336 * 4 KiB) keeps a 30.6 GiB peak model plus draft context
  # comfortably inside GTT and leaves ~18 GiB for the OS.
  boot.kernelParams = [
    "amdgpu.gttsize=-1"
    "amdgpu.noretry=0"
    "ttm.pages_limit=11534336"
    "ttm.page_pool_size=11534336"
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

  # The ESP (nvme0n1p1), at the mount point the CachyOS install used.
  fileSystems."/boot/efi" = {
    device = "/dev/disk/by-uuid/CA99-5E0A";
    fsType = "vfat";
    options = [ "fmask=0077" "dmask=0077" ];
  };

  # See the header: shared with CachyOS on purpose. `@nixos` is a sibling of
  # these at the filesystem top level, not a child of `@`.
  #
  # There is deliberately no /nix entry: NixOS's store is the `nix` directory
  # inside @nixos, which is why the header rejects sharing CachyOS's store.
  fileSystems."/home" = btrfsFs "@home";

  # nofail: an absent or unplugged model disk must not block boot. Services
  # that need it wait/retry instead (see ai-stack.nix).
  fileSystems."/mnt/ai_models" = {
    device = "/dev/disk/by-uuid/${aiModelsUuid}";
    fsType = "ext4";
    options = [ "nofail" "x-systemd.device-timeout=15s" "noatime" ];
  };

  swapDevices = [ ];
}
