# Secrets (sops + age)

This directory contains **encrypted** secrets that sync across machines via git.

## How it works

1. **Encrypt** a secret file with `sops --encrypt`
2. **Commit** the `.enc` file to this repo
3. **Pull** on another machine
4. Home Manager materializes secrets on Unix; on Windows run
   `scripts/deploy-secrets.ps1` (or the full `scripts/deploy-windows.ps1`)

## Secret sources

| Encrypted file | Decrypts to | Used by |
| --- | --- | --- |
| `environment.d.enc` | `~/.config/environment.d/99-environment.conf` | All shells (Nushell + Fish fallback). systemd `environment.d` loads it for user sessions on Linux; Nushell/Fish/PowerShell also parse it directly where systemd is absent. Also the **single** synced source for Pi's static API-key providers (OPENCODE_KEY, CURSOR_API_KEY, NOUS_API_KEY, …) across machines. |
| `pi-quota-sessions.json.enc` | `~/dotfiles/pi/agent/quota-sessions.json` | Pi quota/sessions |
| `llama-webui-config.json.enc` | `~/.config/llama.cpp/webui-config.json` | llama.cpp Web UI |

JIT allowlists use a narrower SOPS recipient rule for operator machines only.
They are not materialized by Home Manager and the runner hosts do not need age
keys; Ansible decrypts on the controller and sends the plaintext only to the
protected dispatcher config directory.

> **`pi/agent/auth.json` is NOT synced.** OpenAI Codex (and other OAuth
> providers such as `meta` and `commandcode`) use **single-use refresh tokens**
> that rotate on every refresh. Sharing one credential across machines desyncs
> them — whichever machine refreshes first invalidates the others'
> refresh tokens (`refresh_token_reused`). Instead, each machine owns its own
> gitignored `pi/agent/auth.json` and runs `/login openai-codex` (and any other
> OAuth provider) independently. Static API-key providers continue to work
> across machines via the synced `environment.d` env vars.

> `environment.d.enc` is the **single** secret source for shell environment
> variables. The old `env.fish.enc` has been removed; its keys were merged into
> `environment.d.enc` (26 keys total).

## Quick start

### 1. Add your age key to the repo (for other machines)

The public key from `~/.config/sops/age/keys.txt` is already in `.sops.yaml`.
For other machines to decrypt, add their public keys to `.sops.yaml`:

```yaml
# Recipient → machine map (keep in sync; `just check-secrets` enforces it):
# - age1th8kfs5kh6pj7t9d0tgnkjdvnafz8v2v8aulumkwj3jrda38qs4q2xmecw = nixos-wsl — verified 2026-12-04
# - age1<other-machine-key> = <host> — verified YYYY-MM-DD
creation_rules:
  - path_regex: secrets/.*$
    age: >
      age1th8kfs5kh6pj7t9d0tgnkjdvnafz8v2v8aulumkwj3jrda38qs4q2xmecw,
      age1<other-machine-key>
```

Every recipient must be documented in a `# <key> = <host> — verified DATE`
comment (folded-string form: sops < 3.10 cannot parse a YAML list here, and
the fleet mixes sops versions — see `just check-secrets --labels`). Mark keys
you cannot tie to a live private key as `# UNCONFIRMED: <why>` so they stay
visible until resolved or removed.

### 1b. Remove a machine key (retired / lost / compromised host)

Do one key per commit so a mistaken deletion reverts cleanly:

```bash
# 1. Delete the key's line from .sops.yaml
# 2. Re-encrypt every secret with the reduced recipient set:
sops updatekeys secrets/environment.d.enc secrets/llama-webui-config.json.enc secrets/pi-quota-sessions.json.enc
# 3. Verify the remaining machines still decrypt (this host + one remote):
just check-secrets
ssh <another-host> 'bash -lc "sops --decrypt ~/dotfiles/secrets/environment.d.enc > /dev/null && echo ok"'
# 4. Commit .sops.yaml + all re-encrypted .enc files together
```

If the removed host is merely offline (not retired), confirm it can no
longer decrypt before relying on the rotation: anyone holding the old
`.enc` blobs plus the removed private key can still read *old* plaintext.
Rotation protects future edits, not already-distributed ciphertext.

**One recipient set covers every secret.** All keys in `.sops.yaml` are
recipients of every file under `secrets/`, so one compromised or decommissioned
host decrypts all of them. That is a deliberate trade: `environment.d` already
holds the broadest credential set, and per-file rules fail loudly at activation
time on hosts that lack a key. The controls that matter are keeping age private
keys at `0600`, removing a host's recipient in its own commit when it retires,
and treating any host loss as a reason to rotate.

### 2. Create / edit a secret file

The canonical shell-secret file is the systemd `environment.d` file:

```bash
# Edit the decrypted plaintext at the deployed path:
$EDITOR ~/.config/environment.d/99-environment.conf
# Syntax: one KEY=value per line; comments start with #
#   OPENAI_API_KEY=sk-...
#   ANTHROPIC_API_KEY=sk-ant-...
```

### 3. Re-encrypt and commit

From the repo root, refresh only the ciphertext you intend to change:

```sh
python3 scripts/update-secret.py environment.d
git status --short
git add -- secrets/environment.d.enc
git diff --cached --stat
git commit
```

The other supported names are `llama-webui-config.json` and `pi-quota-sessions.json`.
The command requires the key to decrypt the existing file. Identical plaintext
leaves its ciphertext byte-for-byte unchanged. For `environment.d` it reports
changed key names, never values, and refuses removed or disabled keys unless
you explicitly pass `--allow-key-drop`. It does not stage files or commit them.
Ordinary commits only check what you staged; they do not sync secrets.

### 4. Use it in your shell

- **Linux**: systemd loads `~/.config/environment.d/` for user sessions
  automatically — log out/in (or start a new session) after activation.
- **Nushell / Fish**: also parse the file directly at startup, so the keys are
  available even without a full session restart.
- **PowerShell**: `powershell/Load-Secrets.ps1` sources the same file.

## Files

- `*.enc` — encrypted secrets (committed to git)
- `~/.config/environment.d/99-environment.conf` — decrypted shell secrets (never committed, 600 permissions)
- `~/.config/secrets/` — decrypted app-specific secrets (never committed)
