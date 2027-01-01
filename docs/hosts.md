# Hosts

One row per machine: what it is, which profile it runs, and where its
truth lives. When a value can live in exactly one place, this file says
which. See also the [repository map](repository-map.md).

| Host | OS / arch | Profile | Role |
|---|---|---|---|
| fram | CachyOS in `@` + NixOS 27.05 in `@nixos` (same btrfs), x86_64 | `juan@fram` (both) | desktop (niri) + llama.cpp inference host; NixOS installed and default in `BootOrder`, CachyOS kept as the rollback |
| winx | NixOS WSL2, x86_64 | `juan@winx` | current terminal-only WSL sidecar; system modules live in `nixos/winx/` |
| maca | macOS, aarch64 | `juan@maca` | portable daily driver (OmniWM) |
| maca-aurora | Aurora NixOS, aarch64 (sketch) | `juan@maca-aurora` | Linux side of the same MacBook Air M5; not yet installed |
| leno | Debian 13, x86_64 | `juan@leno` | headless home server; minimal host baseline verified by Ansible |
| acer | Debian 13, x86_64 | `juan@acer` | deploy/backup server; application services documented in the infrastructure runbook |
| rasp | Pi 5 headless, aarch64 | `juan@rasp` | media, DNS, CI runners, deploy target |
| Windows laptop | Windows 11 | `bootstrap.ps1` + `just windows-deploy` | LeopardWM, WSL2; two- or three-monitor docks |

## Minimal Debian server profiles

The Debian profiles import the same `home/shell-base.nix` as the workstations:
Nushell, `just`, `gh`, `uv`, and Nix flake support, plus the shared non-secret
`10-dotfiles.conf`, Nushell `config.nu`/`env.nu`/`login.nu` (prompt, colors,
aliases, history) and the CLI tools they reference (`bat`, `fzf`, `neovim`,
`ripgrep`, `zoxide`). Run `just nushell-setup` after the first switch to
generate the zoxide/fzf integrations. Atuin is opted out (`DOTFILES_NU_ATUIN=0`)
because its shell integration starts a sync daemon. They do not import
workstation secrets, services, or agent tools. Use a Nerd Font in the
**connecting terminal** for the prompt icons; no server fonts are required.
Both profiles are build-checked by `just ci` on `x86_64-linux`;
their first generations were verified on 2026-12-09.

Both servers keep `/bin/bash` as the account shell and install the same
`~/.bash_login` hook. It sources the stock Debian `~/.profile` and hands only
an interactive SSH terminal with no command to the pinned
`~/.nix-profile/bin/nu`; SSH commands, file transfers, and local logins stay
in Bash. `.bashrc`, `.profile`, and the account shell are left to
the host. Use `ssh -t juan@<host> /bin/bash --noprofile -i` for an interactive
Bash session instead.

With the shared SSH config installed, `ssh acer` and `ssh leno`
both log in as `juan`. On other clients, specify `juan@` explicitly.
Run updates from `~/dotfiles` on the matching server; the switch checks the
short hostname, profile marker, and platform.

- **Acer:** update with `just nix-switch juan@acer`.
- **Leno:** update with `just nix-switch juan@leno`.

## Remote access (Rex)

Each server runs Rex as an enabled, lingering `rex.service` and reaches the
tailnet through its own embedded Tailscale node, so Rex clients connect to
HTTPS instead of an SSH endpoint. The `juan@<host>` profiles in `flake.nix`
declare it (`services.rex.tailscale.hostname`); `sshGuard` is off there because
those hosts have no managed `~/.ssh/config`:

| Host | Rex tailnet node | Endpoint |
|---|---|---|
| acer | `acer-rex` | `https://acer-rex.bonobo-fort.ts.net` |
| leno | `lenovo-lola-rex` | `https://lenovo-lola-rex.bonobo-fort.ts.net` |
| rasp | `rasp-rex` | `https://rasp-rex.bonobo-fort.ts.net` |

The client-side labels (`acerpepe`, `lenovo-lola`, `rasp`) are per-client Rex
state, not tracked here, and two of them predate the host names they reach
(`acerpepe` → acer, `lenovo-lola` → leno). Check a fleet with `rex hosts check`, and confirm a
server is answering over the tailnet rather than SSH with
`rex -S https://<node>.bonobo-fort.ts.net whoami` (`"transport": "tailscale"`).
SSH remains the path for administration, deploys and transfers; only Rex uses
the tailnet.

Three different names sit on some hosts, deliberately: OS hostname, Tailscale
OS node and Rex node. `leno` / `lenovo-lola` / `lenovo-lola-rex` and
`rasp` / `rasp` / `rasp-rex`. `lenovo-lola` is kept as the OS tailnet name
because the SSH config and backup targets use it. `liedelpi` survives in two
places: the k3s node name (`node-name: liedelpi` in
`/etc/rancher/k3s/config.yaml`, which the cluster's local-path volumes are
keyed to) and a compatibility `Host liedelpi` alias in a client's
untracked `~/.ssh/config.local`, so homelab scripts written before the rename
still reach rasp.

## Profile guard

`just nix-switch <profile>` refuses a host key that belongs to another machine.
Every profile writes `~/.config/host-profile` on activation, and a switch that
disagrees with that marker stops before it touches `$HOME` or this host's
units. An OS/arch probe covers a machine that has never been activated, but it
cannot tell two `x86_64-linux` boxes apart — which is how a `juan@winx`
switch once ran on fram and took `rex.service` down. If a machine's key
genuinely changes (renamed or reused hardware), delete `~/.config/host-profile`
and switch again; the next activation records the new key.

On Fram NixOS and NixOS WSL, `just nixos-switch` selects the system from
its running hostname and kernel. The system generation includes Home Manager.
Unknown hosts and explicit targets that disagree with the running host are
rejected before `sudo`. `just nix-switch` is for standalone Home Manager, such
as Fram's CachyOS boot or macOS.

## Per-host notes

- **fram** owns the external Halo Box llama-server build
  (`halo-box/strix-llama.cpp`, managed outside Home Manager), `/mnt/ai_models` (ext4, UUID
  `fcef66f9…`), the Home Manager `memoryfield-embed` user service, and the
  Niri session. Its system half exists as `nixosConfigurations.fram`
  (`nixos/fram/`) and was **installed on 2026-12-07** into the `@nixos`
  subvolume of the same btrfs, sharing `@home` but not the Nix store; CachyOS
  in `@` remains bootable. NixOS first boot and Home Manager activation were
  verified on 2026-12-08. See the [migration runbook](nixos-framearch-migration.md)
  for the layout, boot results, and remaining service work. Bar: Noctalia experiment in progress, waybar kept as the
  revert path (`config-linux/niri/config.kdl`).
- **winx** is the WSL sidecar. `nixosConfigurations.winx` combines
  `nixos/winx/` with `home/winx.nix`. Run `just nixos-build winx` for a
  build without activation; run `just nixos-switch` from inside WSL to apply
  both layers. The system and Home Manager share `nixos-unstable`, and the
  WSL module follows NixOS-WSL `main`. Advance both with
  `just nix-update nixpkgs nixos-wsl`, then build before switching. Updates
  to shared `nixpkgs` also affect other host builds. `system.stateVersion`
  remains `26.05` for compatibility, and the switch leaves `/etc/nixos`
  unchanged. After switching, check
  `systemctl status home-manager-juan tailscaled socks-proxy` and
  `systemctl --user status rex`. If needed, use
  `sudo nixos-rebuild switch --rollback` to restore the prior system. If the
  prior system was channel-based, reactivate the previous standalone Home
  Manager generation to restore the old user package profile as well. The
  [retired sync script](https://github.com/huaxel/dotfiles/blob/f0be05007b232236d4970ed82b77a30b8f78c4a2/scripts/nixos-wsl-sync.sh)
  is retained in Git history for old channel-based installations; do not
  copy current flake modules over an old `/etc/nixos`. `vm.swappiness=10` is
  declared in `configuration.nix`
  because `.wslconfig` keeps swap as an emergency-only 16 GB. Disk hygiene is
  `scripts/compact-wsl.sh`, run inside the distro: it keeps the last 5
  system/home-manager generations, runs `nix-collect-garbage`, prunes
  npm/pip/uv caches and journals, then `fstrim`s. Its `--set-sparse` step says
  WSL disables managed sparse mode without `--allow-unsafe`, which needs no
  action here: the VHDX is already sparse and the root mount carries
  `discard`, so the trim alone returns the blocks to Windows. For Windows-side
  tailnet access it also runs a loopback SOCKS5 proxy on `127.0.0.1:1055`
  (`nixos/winx/socks-proxy.nix`), which is where `*.ts.net` names resolve;
  `scripts/wsl-proxy.ps1` boots the distro, waits for the port, and runs one
  command with `ALL_PROXY=socks5h://127.0.0.1:1055` and `NO_PROXY` scoped to it
  (`-Register` adds a Startup shortcut; `schtasks` task creation is
  policy-blocked on this host). Nothing is set machine-wide: a global
  `ALL_PROXY` would point every proxy-aware tool at a port that exists only
  while the distro runs, and WinINet/.NET clients ignore it anyway.
- **maca** runs the nix-darwin system layer (`darwinConfigurations.maca`,
  active as a system generation; update with `just darwin-switch`) plus Home
  Manager. Homebrew is for GUI/macOS-integrated casks only (no CLI duplicates
  of the Nix profile); Home Manager keeps the standalone `~/.nix-profile`
  layout (`useUserPackages = false`). sops-nix needs the launchd
  bootout-then-bootstrap workaround in `home/maca.nix`.
- **rasp** deliberately skips `linux-desktop.nix` (headless). Home-server
  deploy target for `just register-project` / `just deploy-server`.
- **Windows laptop** is deployed by `deploy-windows.ps1` (symlink → junction
  → copy fallback) plus Scoop for packages. Two targets are generated instead
  of linked: the PowerShell profiles are stubs that dot-source the tracked
  files (Documents is OneDrive-redirected), and Windows Terminal settings are
  deep-merged so local profiles and keybindings survive; machine-local
  profiles and tab order live in the gitignored
  `windows-terminal/settings.local.json`. LeopardWM’s profile targets the
  focused monitor so window placement can adapt between the home and work docks.
  The gate runs here too (`just ci`, `just ci-public`), but only once Scoop and
  pip supply what Windows ships without: `shellcheck`, `deno`, `sops`, and
  `python3 -m pip install --user pyyaml`. `ci-strict` stays Linux/macOS-only
  (`nix`, `rsync`). Two host limits skip loudly instead of passing silently:
  this account has no symlink privilege (Developer Mode is off), and rsync has
  no Scoop manifest, so the backup-suite test cannot run. sops also needs
  `SOPS_AGE_KEY_FILE` set explicitly — the `check-secrets` recipe does it, the
  same way `scripts/deploy-secrets.ps1` already had to.
  Shell defaults differ by entry point: Windows Terminal's default profile and
  the Rex app's New Tab both start Nushell, but a bare shell pane the Rex
  **server** creates (CLI `rex new`/`rex split`, or a remote client) always gets
  PowerShell 7. `rex.exe` never reads the app's `config.ini`, and no shell
  variable reaches it (`SHELL=nu.exe` in the server's environment changes
  nothing), so a restart does not help — use `rex new -- nu` instead. Those
  PowerShell panes stay usable because the profile has its own native prompt.

## Where truth lives

- **Shared non-secret env** → `config/environment.d/10-dotfiles.conf`
  (deployed by `home/common.nix`, read by Nushell and systemd).
- **Secrets** → `secrets/*.enc` (sops+age, per-host recipients in
  `.sops.yaml`), materialized to `~/.config/environment.d/99-environment.conf`.
- **Host-specific paths/services** → the host's `home/*.nix` module only.
  Never in shell configs (they read env.d) and never hardcoded per machine
  in shared files — use `$HOME`-relative or `hostname` branches as a last
  resort, and say why in a comment.
- **New machines** follow README's backup/restore flow; add the row here
  when the host is real, not before.
