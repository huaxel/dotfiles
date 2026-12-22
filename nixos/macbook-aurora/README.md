# macbook-aurora (sketch)

NixOS on the MacBook Air 13" M5 (`Mac17,3`, board `j813`), using
[Aurora](https://aurorasilicon.org)'s hardware stack rather than Omarchy.
Aurora's installer offers **NixOS** (GNOME, KDE or minimal) under "Other
distributions" in its distribution picker; the shared kernel, firmware, Mesa
and audio stack is the same whichever distribution is chosen. Omarchy is only
Aurora's flagship distribution, not a dependency.

Status (2026-12-22): **not installed or booted on the Mac**. The system
closure builds on an aarch64 Linux builder (Aurora kernel 7.3.0, Aurora
firmware blobs, Mesa, the `aurora-*` tools), and the same modules boot in a
QEMU VM with Home Manager activating (`just aurora-build`, `just aurora-vm`).
The hardware validation board for `j813` reports 55/70 working, 1 partial,
2 broken and 12 untested, with most working rows stale relative to the current
kernel/Aura pin. Aurora is beta; back up the Mac first.

## Smoke test before touching the Mac

```sh
just aurora-build   # the real system closure: kernel, firmware, Mesa
just aurora-vm      # boot that system headless and print a report
```

`aurora-build` evaluates and builds
`nixosConfigurations.macbook-aurora.config.system.build.toplevel`. It is the
check that was missing before: the Aurora kernel and firmware only build on
`aarch64-linux`, which this Mac is not.

`aurora-vm` boots `nixosConfigurations.macbook-aurora-vm` and prints a report
(host, groups, Aurora platform artifacts, Home Manager activation). It runs
the same modules as the install with the Apple-only pieces off — Aurora's own
QEMU checks do the same — so a pass means the NixOS and Home Manager layers
work, not that the M5 does. On macOS both commands use a dedicated Colima
profile (`aurora-vm`, nested virtualization, 14 GiB) with Nix installed in it
once; the store lives on that profile's disk and the guest image and console
log under `~/.cache/aurora-vm`.

What the VM deliberately cannot test: the Aurora kernel, WiFi/BT firmware,
display, speakers, suspend, and the by-label `AURORA_*` mounts and GRUB from
`hardware.nix` (QEMU boots its own disk). Skill hydration and sops activation
are neutralized there: one needs git history in `~/dotfiles`, the other the
age key. `just aurora-vm interactive` gives a serial-console login
(`juan`/`juan`) if you want to look around.

## Install sequence

1. Install with the Aurora Installer from https://aurorasilicon.org/ (macOS
   27.2+; this Mac has 27.3). Pick **NixOS**, not Omarchy. It installs beside
   macOS, so macOS stays bootable. Encryption and disk split choices are made
   here; if you encrypt, the by-label mounts in `hardware.nix` must be
   replaced with the installed `/etc/nixos/machine.nix` mounts.
2. Boot the installed NixOS once to confirm display, keyboard, Wi-Fi and
   speakers work. Keep `/etc/nixos` untouched while doing so; it is the
   working fallback.
3. On the Linux install, restore the age key to
   `~/.config/sops/age/keys.txt` (from the encrypted backup), clone this
   repository at `~/dotfiles`, and set a password for `juan` if the account
   does not have one yet: `sudo passwd juan`.
4. Build first without activating:

   ```sh
   just nixos-build macbook-aurora
   ```

   Then switch (this replaces the installer-generated system; Stage 1 in the
   Mac's boot partitions is untouched):

   ```sh
   just nixos-switch
   ```

   Reboot and confirm the generation in the GRUB menu still finds the
   internal display and Wi-Fi.

## What this host does not set up yet

- Desktop: no compositor/greeter. Add niri + Noctalia using the framearch
  modules once connector names and input devices are known.
- SSH/tailnet: nothing remote is enabled by this profile yet.
- Touch ID, suspend and speaker protections come from `aurora.nixosModules.hardware`;
  see the validation board for the current per-feature state on `j813`.

## Why `hardware` instead of Aurora's full `default` module

`aurora.nixosModules.hardware` pulls Aurora's binary-cached kernel, Mesa,
firmware, audio/speaker tools and platform rules into this flake's own
nixpkgs, so the whole system shares the dotfiles `nixpkgs` pin and Home
Manager package set. Aurora's `default` module expects Aurora's own pinned
nixpkgs (and `installed`/`image` modules for installer-provisioned systems),
which would fork the package set. If later we want signed `aurora-update`
Stage 2 updates on this host, switch it to the "existing system" recipe in
`nixos-aurora/docs/modules.md` (Aurora's nixpkgs + `nixosModules.default` +
`nixosModules.installed`) and keep Home Manager on the same pkgs.
