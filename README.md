# Dotfiles

Personal cross-platform configuration: Nix/Home Manager on Unix, native scripts on Windows. See the [repository map](docs/repository-map.md) for structure and boundaries; homelab operations live in the private [homelab repo](https://github.com/huaxel/homelab).

## Quick start

Use a full Git clone and Python 3 so bootstrap can restore the [pinned skill catalogs](skills/README.md#pinned-skill-catalogs) offline.

```bash
# macOS or Linux
git clone https://github.com/huaxel/dotfiles.git ~/dotfiles
cd ~/dotfiles && ./bootstrap.sh
```

```powershell
# Windows
git clone https://github.com/huaxel/dotfiles.git $HOME\dotfiles
cd $HOME\dotfiles; .\bootstrap.ps1
```

Unix bootstrap selects a standalone Home Manager profile only for `mac-juan`, `framearch-juan`, or `liedelpi`. On a renamed or new host, set `NIX_PROFILE` explicitly to the intended profile. On NixOS (including WSL), use `just nixos-switch` instead. On `acerpepe` and `lenovo-lola`, skip workstation bootstrap and follow the [minimal Debian server instructions](docs/hosts.md#minimal-debian-server-profiles).

Optional workstation tools (SAP CLI, Wrangler, and others) are separate from
Unix bootstrap. Install them when needed with `bash scripts/install-cli-extras.sh`.

**Existing age key?** Restore it to `~/.config/sops/age/keys.txt` before bootstrap. Otherwise, a new key is generated and must be added to `.sops.yaml` before secrets can be decrypted. See [Secrets](secrets/README.md).

Linux bootstrap leaves host-specific `/etc` configuration untouched. Use `INSTALL_SYSTEM_CONFIG=1 ./bootstrap.sh` only on the designated inference host. See [Hosts](docs/hosts.md) for per-machine setup.

## Useful commands

```bash
nix develop .#ci -c just ci  # full checks with pinned tools on Unix
just ci                 # full local checks with tools already on PATH
just ci-strict          # fail if required check tools are missing
just nix-switch <host>  # activate a Home Manager profile
just windows-deploy     # deploy Windows configuration
just nu-health          # check Nushell configuration
just pi-healthcheck     # check Pi setup (--json supported)
just pi-sessions-sync --dry-run  # preview merging Pi sessions with framearch hub
just pi-sessions-sync   # pull/push sessions; conflicts kept as .conflict-<host>
just pi-sessions-link-legacy  # preview symlinks for legacy per-cwd sessions
just pi-sessions-status # per-host counts and pending sync work (read-only)
just pi-sessions-sync-all  # merge every machine into the hub, then relink
just check-windows      # static Windows/WSL checks
```

Nix build and switch commands use the working-tree contents of files known to
Git; they do not add untracked files for you. To test a new module before
staging its contents, run `git add -N -- path/to/module.nix`. Select only the
source files you intend to expose: flake inputs can be copied into the Nix store.

Nushell is the default interactive shell. Bash remains available for non-interactive SSH and as a fallback. llama.cpp model paths are maintained in `llama-models.ini` and rendered during activation. See [`config/llama.cpp/MODELS.md`](config/llama.cpp/MODELS.md).

## New Mac checklist

Back up and restore machine-local state with `just backup-preflight`, `just backup-workstation`, and `scripts/restore-from-kingston.sh`. Backups contain private keys: use an encrypted destination and test a restore before relying on it. `BACKUP_VOLUME` names the mounted volume itself — the mount point, not a backup path or a directory inside one — and each run writes into a new `projects/backup-<host>-<date>` directory that must not exist yet. A symlinked, nested, or pre-existing destination is therefore refused instead of redirecting the copies, and a retry under a name that already exists stops and asks for a fresh one rather than touching an earlier snapshot.

On macOS the volume's encryption must be reported by a `diskutil` call that succeeds and answers unambiguously. `ALLOW_UNENCRYPTED_BACKUP=1` accepts an unverified volume for one run with a warning, but never relaxes the mount, containment, or freshness checks. The guarantee is point-in-time: those checks describe the volume and destination at the moment they ran, so a volume unplugged or replaced mid-copy goes undetected, and files that change during the copy (live app state, SQLite WAL files) are captured as of whenever rsync read them rather than as of one instant. Restore age, SSH, and GPG keys **before** bootstrap; sign into accounts and recreate machine-local OAuth after. See the backup scripts for safeguards and options.

## Secrets and local state

SOPS/age secrets are materialized by Home Manager or `scripts/deploy-secrets.ps1`. Full key, editing, and rotation instructions are in [`secrets/README.md`](secrets/README.md). Never commit plaintext secrets or machine-local credentials; OAuth tokens are per-machine and are not synced.

For WSL VPN/mount operations, see `scripts/wsl-vpn-setup.sh`. Both compaction entry points share Linux cleanup in `scripts/compact-wsl.sh`; `scripts/compact-wsl.ps1` uses the narrower cleanup scope and documents the Windows VHDX safeguards.
