# framearch: CachyOS → NixOS

`flake.nix` exposes `nixosConfigurations.framearch`. `docs/nix-migration.md`'s
rule still holds: the running Arch root is never replaced in place. NixOS gets
its own subvolume, CachyOS keeps `@` and its own GRUB entry, and the old system
only disappears after the new one has been used for real.

Installed 2026-12-07 without repartitioning; first boot and Home Manager
activation verified 2026-12-08. See [first boot results](#4-first-boot-result-2026-12-08).

Command blocks in this file are **bash**, because a script or an agent replays
them. The interactive shell on these hosts is nushell, where they do not parse:
wrap a block in `bash -c '...'`, or translate it. The differences that actually
bite: `sleep` takes a unit in nu (`sleep 5sec`; bare `5` and `5s` are parse
errors, while bash rejects `5sec` and accepts `5s`), `$(...)` is `(...)`,
there is no `export` and no `set -euo pipefail`, and `$var` is a nu variable.
Prefer a wait that needs no shell at all — `curl --retry-connrefused`,
`systemctl status` — over a `sleep` that has to be spelled per shell.

## What is declared where

| Concern | File |
|---|---|
| boot, network, users, samba, docker/libvirt, nix settings | `nixos/framearch/default.nix` |
| subvolumes, ESP, Strix Halo kernel parameters, zram, GPU | `nixos/framearch/hardware.nix` |
| niri + SDDM, portals, pipewire, fonts, `mac_colemak` layout | `nixos/framearch/desktop.nix` |
| embedding endpoint, Halo Box router, TCP/80 forwarder | `nixos/framearch/ai-stack.nix` |
| the user environment (same profile Arch uses) | `nixos/framearch/home-juan.nix` → `home/framearch.nix` |
| headless boot test of the system layer | `nixos/framearch/vm-test.nix`, `just nixos-vm` |

The embedding script lives in `pkgs/llama-embed.nix` so the Home Manager unit
(Arch) and the NixOS system unit cannot drift apart.

## Why this does not repartition

The original plan shrank `@` from a live USB. That was based on a wrong
estimate - 764 GiB was reported used and roughly 400 GiB looked live, so the
rest was assumed to be snapshots, taken from a `du` that had timed out.

Measured on 2026-12-07, after deleting the 52 remaining snapper snapshots:

| | Before | After |
|---|---|---|
| `/` used | 764 GiB (790 GiB with the new builds) | 631 GiB |
| Free | 162 GiB (137 GiB) | 293 GiB |

Two corrections worth keeping:

- btrfs reclaims asynchronously. An immediate reading after the delete showed
  byte-identical "used" numbers; the ~160 GiB appeared afterwards. Do not
  conclude a delete freed nothing from the first reading.
- The default subvolume was `@/.snapshots/1061` (a "writable copy of #1059"), so
  that snapshot could not be deleted until `btrfs subvolume set-default 256 /`
  pointed it back at `@`. That rollback point is gone.

`snapper` is still installed with the snap-pac hooks, so the next
`pacman -Syu` creates new pre/post pairs. Run `just nixos-vm` style checks or
prune them before the install, or `btrfs filesystem usage` will drift again.

With 293 GiB free there is no reason to touch the partition table: NixOS fits
in a new subvolume of the existing filesystem.

## Disk layout

```text
nvme0n1p1   300M vfat   ESP        /EFI/cachyos (existing) + /EFI/NixOS-boot-efi (new)
nvme0n1p2   931G btrfs  @          CachyOS root, untouched
                        @home      SHARED  -> /home on both systems
                        @nixos     NixOS root (new): /, /boot, /var, /nix
nvme1n1p1   1.8T ext4   /mnt/ai_models, untouched
```

Three decisions in that layout:

- **Shared `@home`.** Home Manager activation must run against the real
  `~/dotfiles` checkout, not a staging copy, or the trial tests nothing.
- **A separate store.** Sharing CachyOS's would have been nicer for symlinks,
  and it is what the first draft of `hardware.nix` declared. It cannot be done
  safely: CachyOS keeps `/nix` as a plain *directory* inside `@`, btrfs mounts
  only whole subvolumes, and NixOS puts every `/nix` filesystem entry into
  stage-1 (`lib.pathsNeededForBoot` hardcodes `/nix`). The generated fstab
  proved it: the bind came out as
  `x-initrd.mount /mnt/cachyos/nix /nix none requires-mounts-for=/sysroot/mnt/cachyos,bind`,
  a stage-1 chain whose source subvolume is not mounted there. A mistake in
  that chain is an unbootable system, and no test can catch it: `nixos-vm`
  uses QEMU's own filesystems, so this fstab is never mounted. NixOS therefore
  keeps its own store, at the cost of a one-time ~10 GiB closure copy at
  install. Consequence: the two systems share `$HOME` but not the store, so
  `~/.config` symlinks point into whichever store activated last. NixOS's first
  session rewrites them; booting back into CachyOS leaves them dangling until
  `just nix-switch juan@framearch` runs there.
- **Kernels on btrfs, not the ESP.** GRUB's `copyKernels` only turns itself on
  when `/boot` is a separate partition; here `/boot` is inside `@nixos`, so the
  300 MiB ESP holds bootloaders only (`NixOS-boot-efi`, ~15 MiB). Verified in
  the generated `grub-config.xml`: `copyKernels=false`,
  `efiSysMountPoint=/boot/efi`, `fsIdentifier=uuid`.

## Steps

### 0. Commit first

`nixos-install --flake` reads the git tree, and untracked modules are invisible
to it.

```bash
cd ~/dotfiles && git status --short && git add -A nixos docs pkgs flake.nix justfile && git commit
```

### 1. Backup before anything shares `$HOME`

Home is ~465 GiB of the 631 GiB in use; `/mnt/ai_models` has 775 GiB free.

```bash
backup=/mnt/ai_models/backup/framearch-cachyos-$(date +%Y%m%d)
sudo mkdir -p "$backup"
sudo rsync -aHAX --info=progress2 /home/juan/ "$backup/home/"
sudo rsync -a /etc/ "$backup/etc/"
sudo rsync -a /opt/ "$backup/opt/"
test -r "$backup/home/.config/sops/age/keys.txt" || echo "AGE KEY MISSING"
# Protect the backup WITHOUT rewriting the modes inside it: rsync -a and cp -a
# preserve modes, so a recursive `chmod go-rwx` here becomes a broken restore.
sudo chmod 700 "$backup"
```

`/opt/halo-box` and `/opt/cachy-llama` have no source in this repository; the
backup is their only copy. The age key is what makes the sops-managed files
readable at all.

**Do not `chmod -R go-rwx` a backup you intend to restore with `-a`.** Modes are
metadata that `rsync -a` and `cp -a` faithfully reproduce, so stripping group and
other access on the way in produces a tree that is unreadable to the service
users who need it on the way out. This was measured on 2026-12-08: the restore
left `/opt` at mode 700 root, so `halo-box`'s `test -x` on
`/opt/halo-box/releases/.../bin/llama-server` failed as `juan` even though the
binary was present and executable. Mode 700 on the backup's own root directory is
sufficient protection: it blocks traversal by everyone but root.

### 2. Create the subvolume and install

From the running CachyOS, no live USB:

```bash
# `@nixos` must be a sibling of @ and @home, not a child of @.
sudo mkdir -p /mnt/top
sudo mount -o subvolid=5 /dev/nvme0n1p2 /mnt/top
sudo btrfs subvolume create /mnt/top/@nixos
sudo umount /mnt/top

sudo mkdir -p /mnt/nixos
sudo mount -o subvol=@nixos /dev/nvme0n1p2 /mnt/nixos
sudo mkdir -p /mnt/nixos/{boot/efi,home}
sudo mount -o subvol=@home /dev/nvme0n1p2 /mnt/nixos/home
sudo mount /dev/nvme0n1p1 /mnt/nixos/boot/efi

# Neither nixos-install nor nixos-enter is installed on this host: both come
# from nixos-install-tools at the flake's pinned nixpkgs revision. Root's PATH
# also has no `nix`, so hand it the profile's directory explicitly.
tools=$(nix build "github:NixOS/nixpkgs/$(jq -r '.nodes[.nodes.root.inputs.nixpkgs].locked.rev' flake.lock)#nixos-install-tools" --no-link --print-out-paths)

sudo env PATH="$(dirname "$(command -v nix)"):/usr/bin:/bin" \
  NIX_CONFIG="experimental-features = nix-command flakes" \
  "$tools/bin/nixos-install" --root /mnt/nixos --no-root-password --flake "$PWD#framearch"

# The chroot's PATH is nearly empty (the target's /run/current-system does not
# exist before the first boot), so name passwd by its absolute path.
sudo "$tools/bin/nixos-enter" --root /mnt/nixos \
  -c '/nix/var/nix/profiles/system/sw/bin/passwd juan'
```

There is no `/nix` mount and no `/nix` entry in the installed fstab: the store
lives inside `@nixos` (see "A separate store" above). `nixos-install` copies the
9.9 GiB closure into it, which is the one cost of not sharing. Home Manager runs
on first boot, not during install, because `sops-nix` needs the age key that is
already in the shared `$HOME`.

**Mount the ESP exactly once.** The installer writes the ESP through
`/mnt/nixos/boot/efi`, so CachyOS's own `/boot/efi` has to be unmounted while it
runs: two rw mounts of the same vfat get independent superblocks and therefore
incoherent caches. Unmount before, remount after, and check the FAT with
nothing mounted:

```bash
sudo umount /boot/efi                  # before installing
sudo mount /boot/efi                   # after
sudo fsck.fat -n /dev/nvme0n1p1        # read-only, only while unmounted
```

Measured 2026-12-07: a reinstall ran with both mounts live (the second one
mounted by hand), and the read-only FAT check afterwards reported
`11 files, 244/76646 clusters` with no errors, so nothing was lost. Both systems
mount it `fmask=0077,dmask=0077` (CachyOS's fstab spells it `umask=0077`), which
is why the ESP reads as root-only.

The ESP is currently mounted **only** at CachyOS's `/boot/efi`;
`/mnt/nixos/boot/efi` is an empty directory on `@nixos`. That is the correct
idle state, but it has a trap: any rebuild into the target (a later
`nixos-install`, or `nixos-rebuild --root /mnt/nixos`) writes the bootloader to
`efiSysMountPoint`, so it would write into that directory and leave the
firmware's copy stale, without an error. Before rebuilding into the target:

```bash
sudo umount /boot/efi                  # never both at once
sudo mount /dev/nvme0n1p1 /mnt/nixos/boot/efi
# ... rebuild ...
sudo umount /mnt/nixos/boot/efi
sudo mount /boot/efi
```

### 2c. Prepare the target before the first boot

Three pieces of runtime state live outside the Nix store, so `nixos-install`
does not create them and a fresh root means fresh values. All three were
seeded into `/mnt/nixos` on 2026-12-07; each is a plain file copy with a
one-line undo.

| Seeded | From | Why | Undo |
|---|---|---|---|
| `/etc/ssh/ssh_host_*` | CachyOS | Same machine, so clients keep trusting it. Without this, `sshd-keygen.service` mints new keys on first boot and every client fails with `REMOTE HOST IDENTIFICATION HAS CHANGED`. The unit is guarded by `ConditionFileNotEmpty=|!/etc/ssh/ssh_host_mldsa44_ed25519_key`, so a seeded set skips generation entirely. | delete the files, reboot |
| `/etc/NetworkManager/system-connections/` | CachyOS | The wifi profiles (`Juju`, `Juju-0`) are per-install state; without them the first boot has wired DHCP only. Both pin `interface-name=wlan0`, the same NIC. | delete the files |
| `/var/lib/tailscale/tailscaled.state` | CachyOS | Reuses the existing node identity, so the node keeps the name `framearch-juan` and `ssh framearch-juan` keeps working, with no `tailscale up` at boot: the installed daemon runs `--state=/var/lib/tailscale/tailscaled.state` and the copied profile has `WantRunning: true`. A new node instead would collide with the old registration and be renamed `framearch-juan-1`. | delete the directory; the next boot enrols fresh |

All three are byte-identical copies (`sha256sum` compared on both sides) with
the source's modes: host private keys `0600`, NM profiles `0600`, state `0600`
inside a `0700` directory. NixOS activation only adds `/etc` symlinks, so these
runtime files survive rebuilds.

Two consequences worth keeping in mind:

* both boots now share one tailnet node identity. Only one runs at a time,
  which a dual-boot machine does by construction. To get distinct nodes back,
  delete the state directory on whichever side should re-enrol.
* the state was written by tailscale 1.106.4 and is read by 1.104.7, the pinned
  nixpkgs version. If the older daemon rejects it, the symptom is a unit that
  fails or never reports an address; recover after boot with
  `sudo rm -rf /var/lib/tailscale/*`, then `sudo tailscale up --hostname framearch-juan`.

### 2d. The remote-trial safety net

This machine is operated over Tailscale, with nobody at the console. A first
boot that comes up but never reaches the network is therefore unrecoverable in
band: no login, no way to choose "CachyOS" in the menu, and every subsequent
boot repeats it. `nixos/framearch/remote-trial.nix` bounds that:

* starts from a timer one minute after boot (a timer, not `WantedBy=
  multi-user.target`: a oneshot that waits would hold back every unit ordered
  after the target and keep `is-system-running` at "starting");
* waits up to 10 minutes for any established inbound SSH connection, or any
  session systemd marks `Remote=yes`;
* **also stands down when the host is simply reachable** — a tailnet IPv4
  address *and* something listening on 22. This gate was added after the trial
  succeeded: armed on "nobody connected" alone, an unattended reboot or a night
  away would have handed the machine to the other system, whose `$HOME` now
  belongs to NixOS. Being unreachable is the failure worth recovering from;
  being idle is not;
* if neither holds, resolves the firmware entry labelled `cachyos` **from
  `efibootmgr` output at run time** (never a hardcoded number), sets it as
  `BootNext`, and reboots. `BootOrder` is untouched, so the following boot
  returns to NixOS: a fallback, not a reversal.

Inspect it without rebooting:

```bash
nixos-remote-trial --dry-run                             # what would happen now
FRAMEARCH_TRIAL_IGNORE_SESSIONS=1 nixos-remote-trial --dry-run   # while connected
```

Measured on the live host: `decision=none reason=remote-session` with a session
present, `decision=none reason=reachable` with sessions forced off (so the new
gate is what answered, not the session), and `decision=fallback
label=cachyos bootnum=0005` when both are disabled — the lookup resolves this
host's real firmware entry. In the VM, which has no tailnet address and no
sessions, it prints `decision=fallback ... bootnum=absent`, because the test VM
boots legacy and has no EFI entries.

**Its limit, stated plainly:** it runs in userspace. If GRUB fails, the kernel
panics, or the machine never reaches `multi-user.target`, nothing runs and the
box needs physical access. It covers "boots but is unreachable", which is the
likelihood that matters here.

Retire it (`services.framearchRemoteTrial.enable = false`) once the trial is
over and CachyOS is deleted; with no `cachyos` entry left it would find no
target and leave the system alone, which is safe but pointless.

### 3. First boot

Installed 2026-12-07: generation 3, `/EFI/NixOS-boot-efi/grubx64.efi` on the
ESP, and firmware entry `Boot0000` first in `BootOrder`, so the next reboot
lands in NixOS. `juan` has **no password yet** (`!` in shadow); SDDM autologin
still works, but `sudo` does not until it is set:

```bash
# nixos-enter is not on this host's PATH; see step 2 for resolving `$tools`.
sudo "$tools/bin/nixos-enter" --root /mnt/nixos \
  -c '/nix/var/nix/profiles/system/sw/bin/passwd juan'
```

Inside that chroot `id`, `grep` and friends are not on `PATH`, because
`/run/current-system` does not exist until the machine boots. Use absolute
paths, or prefix a command with
`/nix/var/nix/profiles/system/sw/bin`.

1. Menu: NixOS GRUB lists `NixOS`, `CachyOS (chainload)`, then the
   generations. The chainload entry exists because os-prober found nothing
   from the installer's chroot (only `@nixos` is mounted there, not `@`), so
   the entry is declared in `nixos/framearch/default.nix` and points at
   `/EFI/cachyos/grubx64.efi`. The firmware menu still has `cachyos` as
   `Boot0005`, which is the path that does not depend on NixOS's GRUB at all.
   `efibootmgr -o 0005,0000` puts CachyOS back first.
2. Log in as `juan`; SDDM autologin should land in niri.

3. `systemctl --failed`, then `journalctl -b -p err`.
4. Tailscale needs no `tailscale up`: the state from step 2c brings the node up
   as `framearch-juan` at boot. Check with `tailscale status` (expect
   `framearch-juan`, and `framearch-rex` once Rex starts), then
   `ssh framearch-juan` from another tailnet machine. If the daemon logged a
   state-version error instead, use the recovery line in 2c.
5. **Do not run `just nix-switch` here.** Home Manager activates automatically
   on NixOS: `home-manager-juan.service` is linked into
   `multi-user.target.wants` and runs as `juan` before
   `systemd-user-sessions.service`, so the shared `$HOME` points into the NixOS
   store before any login can happen. The recipe refuses on NixOS for the
   reason in the next section. Change the user environment with
   `just nixos-switch`, which rebuilds the system generation.
6. `sudo smbpasswd -a juan`. Samba accounts are host state in
   `/var/lib/samba/private/passdb.tdb`, which this backup does not carry (it
   copies `/etc`, `/opt` and the ESP), so a fresh root starts with an empty
   passdb and every login fails with `NT_STATUS_LOGON_FAILURE` while smbd looks
   perfectly healthy. Measured 2026-12-08: the daemon answered on the tailnet
   address and rejected credentials, and `passdb.tdb` still carried its
   first-start mtime. Clients must also address the **tailnet**, not the LAN:
   `hosts allow = 100.64.0.0/10` plus a firewall that trusts only `tailscale0`
   (445 is not in `allowedTCPPorts`) refuses a LAN client twice over, so
   Finder's Bonjour entry (`framearch-juan._smb._tcp.local`, which resolves to
   192.168.1.158) can never work. Use `smb://100.116.127.30/framearch-home` or
   the MagicDNS name. Widening that is a deliberate change: add 445 to
   `allowedTCPPorts` and the LAN to `hosts allow`.
7. Model stack: restore the artifacts and start the units.

```bash
sudo cp -a "$backup/opt/." /opt/
sudo mkdir -p /etc/halo-box && sudo cp -a "$backup/etc/halo-box/." /etc/halo-box/
# The units run as the login user, never root, so the restored tree has to be
# traversable by it. `a+rX` adds read everywhere and execute only where it was
# already set (directories, binaries): no model file becomes executable.
sudo chmod 755 /opt
sudo chmod -R a+rX /opt/halo-box /opt/cachy-llama /etc/halo-box
sudo systemctl reset-failed halo-box
sudo systemctl start memoryfield-embed halo-box
systemctl status memoryfield-embed halo-box --no-pager
ss -ltnp | grep -E ':(8000|8001)\b'
```

`nixos/framearch/ai-stack.nix` also declares `d /opt 0755 root root -` through
`systemd.tmpfiles`, and `halo-box`'s `ExecStartPre` names any path the service
user cannot traverse instead of failing with a bare `status=1/FAILURE`.

### Artifact contract (measured 2026-12-08)

The Halo Box router is an external artifact, so what the unit must hand it was
established by running the real binary, not by reading the old unit:

| Part | Value | Why |
|---|---|---|
| release | `/opt/halo-box/releases/b024f48bf283-pcache-20261206-185045` | the older `ee30b949e8bf9827` (2026-11-02) rejects the current catalog: `option 'mmap' not recognized in preset 'Qwen3.8-27B'` |
| preset | `/etc/halo-box/models.ini` | the catalog. `qwen35-4b.ini` is a legacy single-model preset for that older build and fails on this one |
| models bind | `/mnt/ai_models/models` -> `/models` | the catalog names every model `/models/<dir>/...`; binding one model directory leaves the rest unresolvable |
| port | `--port 8000` | honoured as given. An earlier note here claimed the preset overrides it, because CachyOS served 8000 while its unit said 8002; that was the Arch drop-in, not the preset |
| interpreter | nix-ld | the binary asks for `/lib64/ld-linux-x86-64.so.2`, so `/run/current-system` must be bound in and `NIX_LD`/`NIX_LD_LIBRARY_PATH` set explicitly: `env -i` otherwise produces `[nix-ld] FATAL: original loader not found` |
| libraries | `vulkan-loader`, `openssl_4_1` | `libvulkan.so.1`, and `libssl.so.4`: this build links OpenSSL 4 while the nix-ld set carries 3.x |
| GPU | `/run/opengl-driver` bound, `/dev/dri` passed | the loader finds RADV without `VK_ICD_FILENAMES` |

Verified end to end by running the unit's generated `ExecStart` unchanged:
catalog on `127.0.0.1:8000`, then a chat completion with `Qwen3.5-4B` loaded on
`Vulkan0` (RADV STRIX_HALO, Mesa 26.3.1) and streamed tokens back.

### 4. First boot result (2026-12-08)

Booted 2026-12-08 00:47 into NixOS 27.05, Home Manager activated at 01:03
before any login, and the machine stayed up nine hours before inspection.

| Check | Result |
|---|---|
| `systemctl --failed` | `halo-box` only, the expected missing `/opt` artifact |
| `home-manager-juan.service` | `active (exited)`, `status=0/SUCCESS` |
| `~/.config/nvim` | links into the `@nixos` store, `nvim` on `PATH` |
| graphical session | `niri-session` + `niri --session` on seat0/tty1, Noctalia attached to PipeWire |
| audio | `pipewire` and `wireplumber` active (`pipewire-pulse` starts on demand) |
| `mac_colemak` | present in the store xkeyboard-config with `XKB_CONFIG_ROOT` set; not confirmed as the *active* layout, since `niri msg` needs the session socket |
| tailnet | `framearch-juan` at `100.116.127.30` with no `tailscale up` |
| embedding | `GET :8001/v1/models` returns `200`, `memoryfield-embed` up nine hours |
| sshd / samba / docker / libvirt | all active, smbd on 139/445 |
| restic timer | fired 02:35 and **failed**; see the drop-in note below |
| `tailscale serve` backends | proxies `127.0.0.1:{8000,3000,8787,8088,4173,47839}`, which are the not-yet-ported services, so they answer nothing |

Two facts worth keeping:

- The disks changed enumeration order between install and first boot: root is
  now `nvme1n1p2` and the model disk `nvme0n1p1`, the reverse of step 2. The
  fstab survived because every entry is by UUID; `by-partlabel` or a device
  name would have failed here.
- `/opt` stayed root-owned and `/etc/halo-box` was not restored, so
  `halo-box` start-limited itself out at boot (three tries, then
  `start-limit-hit`). Restoring the artifact and `systemctl start halo-box`
  is all it needs; nothing in the boot depended on it.

## The user environment is a system service

`home-manager.users.juan` makes Home Manager part of the system generation, so
`just nix-switch` is wrong on this host even though the profile key is the same
`juan@framearch` on both systems. Standalone Home Manager would activate the
*Arch* variant of the profile: `enableMemoryfieldEmbed = true` (port 8001, which
the system `memoryfield-embed` unit already holds) and the Rex drop-in pointing
at `/usr/lib/systemd/user/rex.service`, a path NixOS does not have. The recipe
therefore refuses when `/run/current-system` exists, with
`NIX_SWITCH_ALLOW_NIXOS=1` as the documented override, and `just nixos-switch`
replaces it (`nixos-rebuild switch --flake .#framearch`).

Checked in the installed generation rather than assumed:

| Fact | Evidence |
|---|---|
| activation runs before login | `home-manager-juan.service`: `Before=systemd-user-sessions.service`, `User=juan`, `WantedBy=multi-user.target` |
| it links the profile, so `~/.nix-profile` heals | the live CachyOS `~/.nix-profile` is a store `-profile` path, not the global per-user dir, which is Home Manager's own `linkGeneration` work |
| nothing in activation reaches outside the store | `grep /usr/` and `grep /opt/` over the generation's `activate`: no matches; the 95 tools are in `home-manager-path` |
| the host marker is written | `home-files/.config/host-profile` → `juan@framearch` |

One leftover the shared `$HOME` keeps: `~/.config/systemd/user/rex.service.d/`
still holds CachyOS's `rex-server.conf` and `display.conf.hm-backup`. NixOS does
not declare that drop-in, so on NixOS the symlink dangles and systemd logs a
warning while ignoring it. Harmless, and worth leaving in place while the
rollback is still live: CachyOS's Rex needs it.

A second leftover was not harmless. `~/.config/systemd/user/framearch-restic.service.d/override.conf`
(from the CachyOS install) sets `ExecStart=/usr/bin/restic`, and a drop-in in
the shared `$HOME` outranks the `ExecStart` that Home Manager's own unit
declares, so the first nightly run died with `status=203/EXEC` and sent an
ntfy failure alert. `systemctl --user show -p ExecStart` named the bad path,
the file is now `override.conf.disabled-20261208`, and one manual run
completed (snapshot `b171903f`, 782,977 files, 217 GiB processed, 4.23 GiB
added, 3m27s with the mirror to acerpepe). Any unit that kept a drop-in under
`~/.config/systemd/user` needs the same check after the first boot: systemd
merges those into store-owned units, and the leftover wins.

## Verification

| Check | Expected | Status |
|---|---|---|
| `just nixos-build` | system closure realises | passes |
| `just nixos-vm` | headless boot, report ends `result: PASS` | passes (2026-12-07) |
| `nix flake check --all-systems --no-build` | every output evaluates | passes |
| `nix develop .#ci -c just ci` | whole project gate | passes |
| install sequence (subvolumes, mounts, `nixos-install`) | completed on the real disk | passes (2026-12-07) |
| installed fstab | `/`, `/boot/efi`, `/home`, `/mnt/ai_models` | verified (image UUIDs, `subvol=@nixos`/`@home`, ESP `CA99-5E0A`, models `nofail`) |
| installed groups | all ten `extraGroups`, including `rfkill:983` | verified after generation 3 |
| `just nix-switch` on NixOS | refuses, exit 1; `NIX_SWITCH_ALLOW_NIXOS=1` continues | verified (marker override, 2026-12-07) |
| `just --list` | `nixos-build`, `nixos-switch`, `nixos-vm` present | verified |
| ESP + firmware entry | `/EFI/NixOS-boot-efi/grubx64.efi`, `Boot0000` | verified |
| GRUB kernel path | `($drive2)/@nixos/nix/store/...`, subvolume-qualified | verified |
| default menu entry | generation 3's `init`, Strix Halo kernel params, `root=fstab` | verified |
| ESP | mounted once; `fsck.fat -n` clean after a double-mounted reinstall | verified (2026-12-07) |
| `systemctl --failed` on the new boot | empty | to do |
| `niri msg outputs` | `DP-4`, `DP-1`, `HDMI-A-1` | session running; connector list not reached from outside the session |
| `xkbcli list \| grep mac_colemak` | layout present | installed; active layout unconfirmed |
| `curl -s <tailnet-ip>:8001/v1/models` | embedding model listed | passes (200) |
| `curl -s 127.0.0.1:8000/v1/models` | Halo Box catalog | blocked, artifact not restored |
| reboot, pick CachyOS | old system boots with all data | not exercised (remote-only access) |

The VM run measured: `tailscaled`, `samba-smbd`, `sshd` and the port-80
forwarder enabled; ports 8001 and 8000 closed without a tailnet or an artifact
(the fail-closed contract); `halo-box` the only failed unit, because the image
has no `/opt` build. Home Manager and SDDM are excluded there on purpose - see
the header of `nixos/framearch/vm-test.nix`.

### What has been exercised, and what has not

The install itself ran on the real disk on 2026-12-07, three times: generation 1
(os-prober era), generation 2 (with the explicit chainload entry) and generation
3 (the `rfkill` group, below). Each completed with `installation finished!`; the
first closure copy took a few minutes on NVMe, not the ~40 minutes a loopback
image predicted, and the later two were seconds because the store was already
populated. 10,853 store paths landed in `@nixos/nix`.

Generation 3 exists because auditing the *installed* `/etc/group` found `juan`
in nine of the ten groups the config asks for: `rfkill` was missing, because
NixOS defines no such group and drops an unknown `extraGroups` entry without a
warning. CachyOS has it (gid 983) and the login user belonged to it, so the
group is now declared with Arch's gid and the target was reinstalled to prove
it:

```
wheel:x:1:juan  libvirtd:x:67:juan  docker:x:131:juan  render:x:303:juan  rfkill:x:983:juan
```

Reinstalling is also the cheap way to verify an installed-system change without
rebooting: `nixos-install` rewrites `/mnt/nixos/etc` from the new generation in
seconds. It does not touch `$HOME`, `/mnt/ai_models`, the ESP's CachyOS
directory, or the firmware variables.

Two things that cost time and are worth knowing on another machine:

1. **A non-NixOS host has no `nixos-install`, and root's `PATH` has no `nix`.**
   Take the tool from the nixpkgs revision the flake pins and give root the
   profile's nix plus flake support:

   ```bash
   rev=$(jq -r '.nodes[.nodes.root.inputs.nixpkgs].locked.rev' flake.lock)
   tools=$(nix build "github:NixOS/nixpkgs/$rev#nixos-install-tools" --no-link --print-out-paths)
   sudo env PATH="$(dirname "$(command -v nix)"):/usr/bin:/bin" \
     NIX_CONFIG="experimental-features = nix-command flakes" \
     "$tools/bin/nixos-install" --root /mnt/nixos --no-root-password \
     --flake "$PWD#framearch"
   ```

2. **nix refuses to copy an input tree it cannot traverse as root.** This
   host's `TMPDIR` is `~/.cache/tmpdir`, and `~/.cache` is `700`, so any
   root-side nix work started from there fails with `path … should have
   permissions 755`. Use a world-traversable scratch directory.

Not verified: the first boot on the real hardware, and everything the VM could
not cover (AMD Vulkan in the Halo Box sandbox, real `/mnt/ai_models`, the tailnet
enrolment, Home Manager activation against the shared `$HOME`, niri on the three
physical outputs). The install wrote the system, the store, the ESP entry and
the firmware variable; nothing has run from it yet.

## Rollback

- **Boot**: CachyOS's `@` and `/EFI/cachyos` are untouched; pick `cachyos` in
  the firmware menu.
- **Home**: `$HOME` is shared but the store is not, so NixOS's Home Manager
  symlinks dangle under CachyOS. `just nix-switch juan@framearch` on CachyOS
  rewrites them from its own store. No user data is touched either way; the
  read-only `@home-pre-nixos-install` snapshot is there if activation went
  wrong for a reason other than symlinks.
- **Remove NixOS**: from CachyOS,
  `sudo btrfs subvolume delete /@nixos`,
  `sudo rm -rf /boot/efi/EFI/NixOS-boot-efi`,
  and `sudo efibootmgr -b <n> -B` for the `NixOS-boot-efi` entry. No partition
  was changed, so there is nothing to grow back.

## Route B (not planned, kept for reference)

If the subvolume sharing ever proves unacceptable, the alternative is a real
separation: `btrfs filesystem resize 660G` from a live USB, re-create p2 at
680 GiB, add a 1 GiB ESP and a ~250 GiB root. That path needs
`hardware.nix` switched back to `/dev/disk/by-partlabel/nixos-root` and a
non-shared `@nix`/`@home`.

## Not ported yet

These still run from hand-written units on CachyOS and will not exist after the
switch. They are deliberately out of the system configuration until their
`/usr/bin/...` paths are replaced with store paths:

- `aanbestedingen-ted-refresh` and `aanbestedingen-bda-refresh` stay Arch
  units, because their effective command is chosen by a stack of experiment
  drop-ins rather than by their base unit file. See "Ported: the Tenderpad
  refresh timers" below; the other five are declared now. The two
  `gas-meter-*` units are transient (`systemd-run`), so they end at any reboot,
  not just this one;
- the ephemeral runner machinery: `ci-jit-dispatcher@` and the
  `aanbestedingen-ephemeral` registrations it mints. The three persistent
  runners are declared; see "Ported: three self-hosted runners" below;
- podman containers and the `binary-ab` A/B experiment under `/tmp`;
- the CachyLLama router (`llama.cpp.service`), inactive on the live host.

## Ported: the nightly backup

`nixos/framearch/home-backup.nix` owns `framearch-restic`,
`framearch-restic-prune`, and the `framearch-backup-notify@` template, with the
live schedule (02:30 daily, Sunday 04:00 prune) and the live command, tag,
exclude file, and acerpepe mirror. `restic` is nixpkgs' 0.20.0, the same version
Arch packages, so no newer client migrates the repository format.

The password file, the exclude file, and the notify script/URL stay unmanaged:
they are the user's own data in the shared `$HOME`, and Home Manager only reads
them. Verified on 2026-12-07: the generated units pass
`systemd-analyze verify --user`, both calendars parse, and nixpkgs' restic opens
the existing repository and lists 30 snapshots (newest 2026-12-07 02:33, the
current path set including `datastore`).

Careful reading `restic snapshots --latest`: it returns one snapshot **per path
group**, not one overall, so a truncated list can look months out of date.

## Ported: the datastore HTTP server

`nixos/framearch/home-services.nix` owns `framearch-datastore-http`, the
read-only view of `/home/juan/datastore` on the tailnet. Two changes from the
hand-written unit, both for reasons measured here:

- the tailnet address is resolved at start (`tailscale ip -4`) and retried for
  60 s instead of hardcoding `--bind 100.116.127.30`, so a slow tailnet at boot
  does not look like a service failure and an address change cannot silently
  move the bind;
- `python3` is the store's, not `/usr/bin/python3`.

Verified before activation: `systemd-analyze verify --user` passes on the
generated unit, and running the wrapper itself on a spare port
(`PORT=8124`) bound the tailnet address and served the directory listing with
HTTP 200.

A finding worth keeping: that legacy unit was still **running** on the first
NixOS boot. envfs resolved `/usr/bin/python3` through the unit's own `PATH` to
the profile's python3.13, so a hand-written Arch unit worked on NixOS by
accident. Nothing in a declarative diff shows that, which is the argument for
porting the rest of them rather than relying on it.

On activation the legacy file becomes `framearch-datastore-http.service.hm-backup`
and the running process keeps its old command until
`systemctl --user restart framearch-datastore-http`.

### Adopting a unit that was enabled imperatively

`nixos-rebuild switch` aborted, and kept aborting after a first attempt at a
fix, with:

```text
Existing file '.../default.target.wants/framearch-datastore-http.service' would be clobbered
```

`home-manager.backupFileExtension` moves legacy *regular* files aside — that is
why `*.hm-backup` files appeared for the restic port — but it never touches a
symlink. `modules/files/check-link-targets.sh` accepts an existing link only if
it resolves into `*-home-manager-files/*`; a link pointing at the legacy unit in
`$HOME` is therefore a collision, regardless of the backup setting.

Two things that do not work, both measured:

- `home.file."<that path>".force = true` — it replaces the systemd module's
  entry, which is what carries `source`, and evaluation fails with "`source`
  was accessed but has no value defined";
- ordering the cleanup against `linkGeneration`. The collision check runs
  **before** the link phase: in the pinned home-manager (`f06f91a`,
  `modules/files.nix`) `checkLinkTargets` is `entryBefore [ "writeBoundary" ]`
  while `linkGeneration` is `entryAfter [ "writeBoundary" ]`. A hook ordered
  before `linkGeneration` has already missed its window, which is exactly how
  the switch aborted twice on 2026-12-08 with the same message.

The hook has three passes, all before `checkLinkTargets`. The second removes
`*.wants/*` links that resolve nowhere (Arch's `systemd-tmpfiles-*` pointed into
`/usr/lib/systemd/user`; the old profile's `memoryfield-embed` pointed into a
garbage-collected store path). The third removes the **unit files** of the same
class — store-pointing symlinks that resolve nowhere — which is what the
`memoryfield-embed` unit itself needed once NixOS took the embedding port and
the Home Manager profile stopped managing it. Measured on the real `$HOME`: the
pass names that one link and leaves all 39 live unit links untouched.

What works is `home.activation.cleanLegacyWants`
(`lib.hm.dag.entryBefore [ "checkLinkTargets" ]`), which walks the
`*.wants/*` entries of the **new generation's own `home-files` tree** — the
exact set the check is about to judge — and removes one only when it is a
symlink resolving outside the store. Two consequences worth keeping:

- a link already pointing into the store is left alone, because
  `linkGeneration` only re-points it;
- links for units Home Manager does **not** own are never touched. The two
  experiment-backed refresh timers are still enabled that way, and deleting
  their links would silently disable them. It also means a later port needs no
  edit here.
- links that resolve **nowhere** are removed as well. Adopting a unit is not the
  only way a stale link appears: Arch's systemd shipped `systemd-tmpfiles-*` in
  `/usr/lib/systemd/user`, and the pre-migration Home Manager generation lived in
  a store path that garbage collection has since removed. Both leave links
  systemd tries to load at every login and cannot. A link that resolves nowhere
  cannot enable anything, which is what makes removing it safe — measured
  2026-12-08: three survived the switch and the second pass takes exactly those.

Verified with the real scripts rather than by inspection: taking
`check-link-targets.sh` and the hook verbatim from the built generation, a
throwaway `$HOME` with the legacy link exits 1 with "would be clobbered" before
the hook and 0 after it, the link of a unit Home Manager does not own (the
then-unported `hex-remote`) survives, and a store-pointing `rex` link survives.

One trap that cost a cycle: the hook first used `${pkgs.coreutils}/bin/find`.
coreutils ships no `find`, so the process substitution fails silently, every
stale link stays, the hook reports success — and the switch aborts as if the
hook did nothing. It is `pkgs.findutils`.

`llama.cpp.service`'s Arch environment file (`etc/conf.d/llama.cpp`) and its
pacman restore hook exist only to survive `pacman -Syu`; NixOS has neither
pacman nor that problem, so they are intentionally absent.


## Removed: Hex remote dictation

It was ported first, and the port worked: the unit ran from the store, upstream
`start.py` reached readiness, `hex` bound `127.0.0.1:47839`, and the tailnet
side (`tailscale serve --tcp 47839`) was left as it was. The user then decided
the dictation service is not wanted, so `nixos/framearch/home-services.nix` no
longer declares it and the unit was stopped and disabled.

What the port established stays useful for any other foreign binary: nix-ld plus
a bound `/run/current-system` (because `--clearenv` strips `NIX_LD`), and a
`LD_LIBRARY_PATH` for what nix-ld does not carry — that build needed
`libvulkan.so.1` and OpenSSL **3**, plus `libgfortran.so.5` for its vendored
OpenBLAS.

Left on disk, deliberately, because removing them is a separate decision:

- `~/.local/share/hex-remote` (812 MB: the binary, the model, the iPhone pairing
  state). Its `run.sh` was restored from `run.sh.hm-backup`, so the artifact is
  coherent again rather than pointing into a store path that GC will remove;
- the `tailscale serve --tcp 47839` forward, which now targets a dead port.
  Turning it off is `tailscale serve --tcp=47839 off` on the host.

## Ported: Rexume, the Evidence dashboard, and the Tenderpad API

`nixos/framearch/home-services.nix` owns all three. Each port turned up a defect
that predated the migration, which is why they were crash-looping or refusing to
start rather than merely misconfigured.

**`housing-evidence` had been dead for days, for a reason NixOS did not cause.**
The project directory was renamed `spanish-housing-data-analysis` →
`housing-data-analysis`, and the unit still named the old path, so systemd could
not chdir into it. On CachyOS the journal shows the same failure
(`Failed at step CHDIR`), so this is a stale unit, not a migration regression.
The port fixes the path, takes `make` and `flock` from the store, and keeps
node on mise's install, which is the toolchain the project pins — it runs
because nix-ld supplies the interpreter. Measured: the scaffold target succeeds
and the dev server answered `HTTP 200` on `127.0.0.1:3000` within 12 s.

**`aanbestedingen-api` refused to serve six deleted todo notes.** Its preflight
demands a clean checkout, and the checkout's only changes were
`.pi/todos/*.md` files the todos tool had moved into `.trash` — zero code
changes. The check now excludes `.pi`, and that is a deliberate narrowing, not
a removal: measured two-sided, the script exits 0 with the todo churn present
and 1 after appending one line to `README.md`.

**Two systemd details the port had to get right.** An `ExecStartPre` containing a
newline is rejected outright (`Unbalanced quoting, ignoring` / `Unit
configuration has fatal error`), which `systemd-analyze --user verify` catches
before a switch; the preflight moved into a store script. And the Arch unit's
literal `100.116.127.30` became resolution at start, matching the datastore
unit, so a slow tailnet is a retry rather than a crash loop.

`rexume` was the cheap one: the only Arch-ism was `--rex /usr/bin/rex`, now the
store path of the rex client the Rex flake installs, with `%t/rex/server.sock`
for the socket. Verified by running the daemon with a throwaway `--state-dir`:
it started, observed the Rex instance, and stopped on a signal.

Unverified, and stated as such: `just serve-prod` runs `cargo run --release`
with no existing `target/`, so the Tenderpad service needs a multi-minute
release build on first start. `just --dry-run` renders the exact command with
the resolved arguments, and rustup reports the pinned `cargo 1.88.0` from the
repository's `rust-toolchain.toml`, but that build has not been run here.


### The two that stayed on Arch failed their preflight

`ted-refresh` and `bda-refresh` still run the Arch units, so they kept the
Arch preflight: a whole-tree `git diff --quiet`. Measured 2026-12-08:
`~/aanbestedingen` carries six moved `.pi/todos/*.md` and six untracked ones, so
that preflight returns 1 and both timers would have failed at `ExecStartPre` at
06:31 and 08:17 — the same failure the five ported timers were cured of. Their
`ExecStartPre` now carries the same `-- . ":(exclude).pi"` pathspec as
`repoPreflight`; originals are beside them as
`*.bak-20261208-pi-exclude`. Re-measured: the preflight passes with the note
churn present and still refuses a real code change.

Their three binaries do run here, which is why this is a preflight fix and not
a port: `ted-ingest --help`, `bosa-ingest --help` and `refresh-drift --help` all
execute through nix-ld, so the Arch builds are usable as-is.

## Ported: the Tenderpad refresh timers (five of seven, plus the public snapshot)

`nixos/framearch/home-refresh-timers.nix` owns `awards-refresh`, `kbo-stage`,
`datastore-index`, `notice-graph`, `datastore-check`, the weekly
`public-snapshot` refresh, and the `aanbestedingen-notify@` failure template.
Two deliberate departures:

- `derived-graph.py` imports `duckdb`, so every script runs under one
  `python3.withPackages [ duckdb ]` rather than three different interpreters;
- `just` recipes build with rustup's cargo, and an inherited `RUSTUP_TOOLCHAIN`
  would override the repository's pinned `rust-toolchain.toml`, so the wrapper
  unsets it (the Arch units did the same inline).

`public-snapshot` was added on 2026-12-26 after the first manual
`just refresh-public-snapshot` succeeded. It runs Sundays at 11:00 (after the
daily ingests and morning datastore checks), with its own tool PATH (cargo,
pnpm 10, Node 26, Docker, curl, jq, python3), a temporary empty Docker config
so the missing `docker-credential-desktop` cannot block the probe, and a preflight
that requires clean, pushed `main` and both datastore files. A failure wakes the
same `aanbestedingen-notify@` handler; old snapshots are never deleted.

Verified: `systemd-analyze --user verify` passes on all five services, five
timers and the template; the calendar specs match the Arch ones (`Sun 07:00`,
`10:00`, `09:15`, `09:05`, `09:30`, all `Persistent=true`); `duckdb 1.5.5`
imports in that interpreter; all three scripts answer `--help`; the awards
recipe renders `cargo run --bin award-ingest -- --window 90 --database …`; and
the kbo preflight exits 0 against the pinned source checkout.

### Why `ted-refresh` and `bda-refresh` are not here

Both run **patched importer binaries**, and the patch changes what lands in the
datastore. Measured 2026-12-08:

- the repository's HEAD *is* the revision those builds record as their base
  (`b99aa04d…`, `git log -1`), so main is the starting point, not something
  newer;
- the drop-ins do not change the command line at all. `ted-explicit-estimate-…/
  ted-ingest --days 30 --incremental --database …` is exactly what
  `just refresh-ted-incremental 30 <db>` builds and runs, and
  `bda-entity-…/bosa-ingest --env prod … --page-size 100` is exactly
  `just refresh-bosa-incremental <db>`. Only the binary differs;
- each artifact directory carries the patch it was built with:
  `ted-explicit-estimate…/estimate.patch` replaces the stored
  `procedure_identifier` with `notice_has_explicit_estimate` in
  `rust/src/ted.rs`, and `bda-entity…/entity.patch` changes the BDA aggregated-text
  accounting in `rust/src/bda.rs`;
- neither is in main: `rust/src/ted.rs:551` still inserts `procedure_identifier`
  and `rust/src/bda.rs:260` still adds its separator byte.

So porting the drop-in as written would freeze a patch that exists only as a
diff file beside a scratch binary, and porting the base recipe would silently
revert a data-shape change. The resolution is a repository decision — land the
patch, or drop the drop-in — after which these two are one-line ports.

A loose end worth flagging rather than theorising about: the applied
`56-bda-entity.conf` is byte-identical to the file recorded beside it as
`rejected-drop-in.txt`, while `57-ted-explicit-estimate.conf` matches its own
recorded copy. Something in that deployment either renamed a record or applied a
rejected candidate.



## Ported: three self-hosted runners

`nixos/framearch/actions-runners.nix` declares the runners for
`huaxel/ai-job-search-private`, `huaxel/belpolsim` and `huaxel/nursultan-web`,
under the same unit names GitHub's own `svc.sh` would use.

They need no registration token, because their state crossed the migration:
each directory still holds `.runner` and `.credentials`, so the listener
reconnects with the identity it already had. Measured by starting each one:
`√ Connected to GitHub` then `Listening for Jobs`.

Two things a .NET runner needs that Arch supplied from `/usr`:

- **ICU.** Without it the host aborts in `GlobalizationMode` with "Couldn't find
  a valid ICU package installed on the system". `pkgs.icu` on
  `LD_LIBRARY_PATH` is enough (icu4c-78.3 prints `2.338.2`). Invariant
  globalization also works and is deliberately not used: it changes
  culture-aware formatting inside the jobs;
- **a working directory.** `runsvc.sh` resolves `./externals/node24/bin/node`
  and `./bin/RunnerService.js` relative to the cwd, so `WorkingDirectory` must be
  the runner's own directory, and the script is invoked through store `bash`
  rather than its `#!/bin/bash` shebang.

Three directories are absent on purpose. `/opt/actions-runner-four-prices` and
`~/actions-runner-jit` have no `.runner` at all. `~/actions-runner-aanbestedingen`
looks configured but GitHub answers "The runner registration has been deleted
from the server" — which is correct, not damage: that repository's workflow asks
for the `aanbestedingen-ephemeral` label and one job per registration, so
`ci-jit-dispatcher@.service` minted a fresh JIT runner per run. A persistent
service there would idle or race the dispatcher; porting the dispatcher needs
its own token-minting path and is left as separate work.


### BelPolSim registration handoff (operator cutover required)

The BelPolSim unit now uses the store-packaged listener and a dedicated
`actions-runner` user. It skips startup until its registration exists under
`/var/lib/belpolsim-runner`. The other two units are unchanged. Schedule an
idle window, stop the old listener, and activate the reviewed Framearch system
before seeding the new directory. Never run two listeners with this identity.
From juan's shell, run the following **once**, only against a fresh directory:

```bash
bash -c '
  set -euo pipefail
  dir=/var/lib/belpolsim-runner
  sudo mkdir -p -m 0700 "$dir"
  sudo chown actions-runner:actions-runner "$dir"
  for f in .runner .credentials .credentials_rsaparams; do
    sudo install -m 0600 -o actions-runner -g actions-runner "$HOME/actions-runner/$f" "$dir/$f"
  done
  sudo systemctl start actions.runner.huaxel-belpolsim.framearch-juan-belpolsim.service
'
```

Root is the only writer and the files land at 0600 in a directory only the
service user can enter, so neither the credentials nor the copy path are
exposed. Copy neither `_work`, `.env`, `.path`, nor binaries. Check the service
user, `Listening for Jobs` in its journal, and a real workflow before retiring
the old registration files. If the cutover fails, stop the new unit before
restoring the previous system generation. The old directory is intentionally
untouched.

This unit hides operator homes and disallows setuid elevation. The former
`sudo -u juan` Nomad bridge is not compatible: do not weaken the unit to make
it work. Provide a separate broker before enabling pilot submissions from CI.
The other runners still run as juan; this is not host-wide CI isolation.

## Declared: the ephemeral CI runner controller

`aanbestedingen` asks for `[self-hosted, linux, x64, aanbestedingen-ephemeral]`
in `ci.yml`, and the controller that minted one JIT runner per job lived in
Arch's systemd. GitHub reports **`total_count: 0`** runners for that repository,
so its CI has no capacity until this runs.

`nixos/framearch/runner-controller.nix` declares the whole thing: the three
`aanbestedingen-runner*` services, the `-starter` (30 s) and `-gc` (1 min)
timers, the rendered `/etc/aanbestedingen-runner/config.json`, the
`/var/lib` directories, and the `aci-qemu` account (uid/gid 949) the domain XML
labels statically. It is **disabled by default** because enabling it without the
inputs below fails every 30 s rather than doing anything.

The units and `check-config` read the config as a **store path**
(`services.framearchRunnerController.configPath`), not through `/etc`: the module
renders `/etc` with `environment.etc`, so that file is a symlink into
`/etc/static`, and the crate's loader refuses a symlinked config by design. A
store path is a regular root-owned 0444 file under real root-owned directories,
which is what the loader checks for, and its comment in
`validate_ancestor_directories` shows the nix store case was considered rather
than tolerated. `/etc` remains only a readable copy for humans: passing it to the
controller fails with `must not be a symlink`, which is how this was found.

### What it needed, measured

| Arch assumption | Here |
|---|---|
| `/usr/bin/{virsh,nft,iptables,qemu-img,xorriso,ssh-keygen,mkfifo,systemctl,…}` | The crate calls those absolute paths. `services.envfs` resolves them from the **caller's** PATH, so the unit's PATH is the fix and no patching is needed. Verified in a real unit: with `PATH` = coreutils only, `/usr/bin/mkfifo` runs and `/usr/bin/virsh` does not; with the declared PATH, all of `virsh` 12.8.0, `nft` 1.1.7, `iptables` 1.8.13, `qemu-img` 11.1.2 and `xorriso` 1.5.8 resolve. |
| `iptables` writing to the host firewall | `pkgs.iptables`' `bin/iptables` resolves to `xtables-nft-multi`; the unit reports `iptables v1.8.13 (nf_tables)`. The legacy backend would have left the guest isolation silently unapplied against this host's nftables firewall. |
| `qemu` on PATH for `qemu-img` | `qemu-utils`, not `qemu`: only `qemu-img` is called, and the full package drags every target's firmware into the closure. |
| `gh` pinned to a store path | `gh_binary = ${ghClient}/bin/gh`, a fixed upstream release. It was `pkgs.gh` until a nixpkgs update moved that path on 2026-12-25 and the controller, built against the old one, refused its config. Updating it is now deliberate: edit the module, `just nixos-runner-controller`, `just nixos-switch`. |
| `physical_interface = enp191s0` | Still the LAN NIC name here (`ip -br addr`), so the pinned value holds. A rename would fail closed (no egress), not open. |

### The two artifacts are reconstructible, not lost

They were host state on `@` and are not in the backup, which covered `/etc`,
`/opt` and the ESP only. Both pinned hashes turned out to name public upstream
files exactly, verified by hashing the downloads:

| Pinned | Actually |
|---|---|
| `6a81c375…5bb4d2` | Ubuntu noble cloud image build **20260926**, untouched (597 MiB). Matches the publisher's `SHA256SUMS` and the `curl` download byte for byte. |
| `af4b794c…a41d32` | `actions-runner-linux-x64-2.338.0.tar.gz`. Hashing the release asset reproduces it. |

So no copy from `@` is needed:

```bash
just nixos-runner-artifacts      # download, verify, install root-only
```

The recipe stages both files in `~/.cache/runner-artifacts` (reused on a retry),
checks the two pins before installing, `sudo install`s them `root:949` mode 0640
into `/var/lib/libvirt/images/aanbestedingen-runner/`, then hashes what landed
rather than what was staged. Measured: the staged copies verify, and the recipe
stops at the first privileged step with sudo's "a terminal is required" when run
without one, so nothing is installed by accident.

### What still needs root

1. `/var/lib/aanbestedingen-runner/github-token`, root-owned, mode 0600, holding
   the fine-grained token (`Administration: read and write`, `Actions: read`).
   Never declared in Nix. The owner created it once through
   `infra/runner-controller/setup-credential.sh`, which is also how it rotates.
2. `services.framearchRunnerController.enable = true` plus `binary =` a
   `cargo build --release` of `infra/runner-controller` (`nix shell nixpkgs#gcc
   -c cargo build --release`; it links against nothing unusual and builds in
   ~4 s).

Before flipping `enable`, the crate's own gate is `check-config`; it refuses to
run under any uid but root, so run it as root once the three exist:

```bash
# The path the units load, asked of the module rather than assumed:
sudo /path/to/aanbestedingen-runner-controller check-config --require-credential \
  --config "$(nix eval --raw --impure --expr \
    "(builtins.getFlake \"git+file://$HOME/dotfiles\").nixosConfigurations.framearch.config.services.framearchRunnerController.configPath")"
```

## Before deleting CachyOS: what it still provides

`@` is still on the disk and still bootable. This is the measured gap list as of
2026-12-08, after the user-level ports, the three runners and the tmp-janitor.

**Replaced by a NixOS mechanism, nothing to port:**

| Arch | Here |
|---|---|
| `ufw.service` | `firewall.service`, same ports declared |
| `systemd-resolved` | `resolvconf` + tailscaled; MagicDNS works (`getent hosts liedelpi` → `100.127.61.2 liedelpi.bonobo-fort.ts.net`) |
| `port-forward-llama` | `llama-http-forward` |
| `smb.service` | `samba-smbd` |
| `cups.path` | `cups.socket` |
| `snapper`, `grub-btrfs-snapper.path`, `cachyos-rate-mirrors.timer` | deliberately gone; NixOS generations replace them |

**Power, memory and scheduling, now declared** (`nixos/framearch/default.nix`,
section "power, memory, and scheduling"):

| Arch | Here | Note |
|---|---|---|
| `cpupower.service` | `powerManagement.cpuFreqGovernor = "performance"` → `cpufreq.service` | Verified in the built unit: `cpupower frequency-set --governor performance`. The governor value is CachyOS's default; the live Arch `/etc/default/cpupower` needs root, so it was not read back. |
| `earlyoom.service` | `services.earlyoom.enable` with `freeSwapThreshold = freeSwapKillThreshold = 100` | Initially the nixpkgs upstream defaults (`-m10 -r3600 -s10`). On 2026-12-18 the swap leg never fired while GPU TTM held 47.6 GiB and swap stayed 47 GB free, so the kernel killed ten bystanders; the swap minimum is now 100% (always satisfied) so free memory alone triggers the kill. Arch's own thresholds live in `/etc/default/earlyoom` on `@` and were likewise not read. |
| `ananicy-cpp.service` | `services.ananicy` + `pkgs.ananicy-cpp` + `pkgs.ananicy-rules-cachyos` | The rules package is the CachyOS set, not the generic one: `niri` is in the parsed output. |

`systemd.oomd.enable = false` goes with earlyoom. Two OOM managers apply the
same pressure to different thresholds and kill different processes, so only one
can be enabled; the build no longer carries `systemd-oomd.service`,
`systemd-oomd.socket` or `/etc/systemd/oomd.conf`.

Verified by running `ananicy-cpp dump rules` against the CachyOS rules plus the
generated `ananicy.conf`: exit 0, 110 139 lines, config applied. The three
packages are built and the system closure evaluates.

**Still genuinely absent:**

- **podman.** One container scope was running on Arch (`podman-pause-…`).
  `podman` is not installed here and only docker is declared, and nothing in
  this repository references it, so the scope had no declared consumer. If that
  container is still wanted it needs naming.
- **The ephemeral runner controller** is now *declared but not enabled*; it
  needs three root-owned inputs first. See the next section.

Retiring CachyOS is therefore one change once that container question and the
`ted`/`bda` patch decision are settled: drop
`homeConfigurations."juan@framearch"`, delete subvolume `@` and `/EFI/cachyos`
plus the chainload entry, then simplify the leftovers — the NixOS refusal branch
in `nix-switch`, the `/usr/lib/systemd/user` default for `rexSystemUnit`, the
`enableMemoryfieldEmbed = true` default, and the heal instructions in
`docs/hosts.md`, `docs/nix-migration.md` and this file.

## 2026-12-20: cleanup pass, rollback kept

Removed, all outside the boot path:

- `/opt/cachy-llama` (1.7 GiB): the root-owned Arch llama.cpp build tree. It has
  no source in this repository, and no process, unit, `PATH` entry or config
  referenced it. The only surviving mention is the `chmod` in step 2 above.
- `~/.config/cachyos/`, `~/.config/cachyos-hello.json`, the old CachyLLama CLI
  cache, and `models.ini.bak-7.1.0-rc7-1-cachyos-rc`.
- the dead `source /usr/share/cachyos-fish-config/cachyos-config.fish` line in
  `~/.config/fish/local.fish`; that path does not exist on NixOS.

Kept deliberately, because `@` is still a bootable CachyOS root: subvolume `@`,
`/EFI/cachyos/grubx64.efi`, the `CachyOS (chainload)` entry in
`nixos/framearch/default.nix`, and a firmware entry labelled `cachyos`. An
initial pass deleted those three boot items on the assumption that `@` was
gone. It is not: `@` still carries `etc/arch-release`, the pacman database and
`/@/boot/vmlinuz-linux-cachyos`, and `/@/boot/grub/grub.cfg` still parses, so
the deletion would have removed the only in-band rollback on a machine reached
only over Tailscale. All three were restored the same day and the config was
re-applied (`just nixos-switch framearch`).

The firmware entry is now `Boot0004`, not `Boot0005`, because it was re-created
with `efibootmgr -c`. Nothing hardcodes the number: `framearchRemoteTrial`
resolves the label from the live table at run time, and the lookup was re-run
against it (`resolved=0004`). `BootOrder` is `0000,0004,0001,2001,2002,2003`,
NixOS first.

One deliberate difference from the pre-migration ESP: `/EFI/boot/bootx64.efi`,
the removable fallback path, is now the NixOS GRUB image rather than a copy of
the CachyOS stub. A firmware that ignores `BootOrder` therefore lands in NixOS,
whose menu still lists the chainload entry. The CachyOS stub is unchanged at
`/EFI/cachyos/grubx64.efi` (sha256 `6c65a20a…`).

Checked statically, no reboot: `grub-script-check` passes on both
`/boot/grub/grub.cfg` and `/@/boot/grub/grub.cfg`, the chainload entry is
present, and both EFI binaries are intact PE images. Pre-change copies of the ESP
directories, `grub.cfg` and the firmware variables are in
`/root/cachyos-boot-backup-20261220`; delete it after a reboot confirms the new
setup.

## 2026-12-25: CachyOS removed

`@`, its nested `@home-pre-nixos-install` snapshot, `@cache`, `@log`, `@tmp`,
`@root` and `@srv` are deleted, along with the `cachyos` firmware entry. Every
rollback step above that boots CachyOS no longer works: the ways back are an older
NixOS generation in GRUB, or physical access.

The btrfs default subvolume was `@`; it is now the top level (ID 5). NixOS mounts
its subvolumes by name and does not use the default.

Data that existed only there is in
`/mnt/ai_models/juan-backup/framearch-pre-nixos-rescue-20261225`. It contains
credentials. `/EFI/cachyos` is still on the ESP, unused.
