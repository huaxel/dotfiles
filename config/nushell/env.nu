# Nushell environment configuration
# Loaded before config.nu. Shared non-secret defaults come from
# ~/.config/environment.d/10-dotfiles.conf (tracked source:
# config/environment.d/10-dotfiles.conf, deployed by home/common.nix) and
# machine-local secrets from 99-environment.conf (decrypted by sops-nix).
# On Linux systemd applies both files to user sessions; env.nu also parses
# them directly so Nushell gets the values on hosts without systemd (e.g.
# macOS). Keep those files to bare `KEY=value` lines — no quotes, no $VAR
# expansion — because this parser takes values literally while systemd would
# strip quotes and expand variables.

# Nushell does not source Home Manager's POSIX session-variable script.
# Windows provides USERPROFILE instead of HOME; normalize it before deriving
# shared paths so the same profile works on native Windows and Unix.
$env.HOME = ($env.HOME? | default $env.USERPROFILE?)
# Respect existing XDG overrides; these defaults keep tool caches portable.
$env.XDG_CONFIG_HOME = ($env.XDG_CONFIG_HOME? | default ($env.HOME | path join ".config"))
$env.XDG_CACHE_HOME = ($env.XDG_CACHE_HOME? | default ($env.HOME | path join ".cache"))
$env.XDG_DATA_HOME = ($env.XDG_DATA_HOME? | default ($env.HOME | path join ".local" "share"))
$env.MANPAGER = "sh -c 'col -bx | bat -l man -p --theme=tokyonight_night'"
# LLAMA_*/MEMORYFIELD_* arrive via 10-dotfiles.conf (see header). $HOME-
# derived paths below can't live in that file (no $VAR expansion there).
$env.PYTHONPYCACHEPREFIX = ($env.HOME | path join ".cache/cpython")
$env.PI_CODING_AGENT_DIR = ($env.PI_CODING_AGENT_DIR? | default ($env.HOME | path join "dotfiles/pi/agent"))
$env.PI_CODING_AGENT_SESSION_DIR = ($env.PI_CODING_AGENT_SESSION_DIR? | default ($env.PI_CODING_AGENT_DIR | path join "sessions"))
$env.PRIME_AGENT_CODING_AGENT_DIR = ($env.HOME | path join "prime-agent/agent")
$env.BUN_INSTALL = ($env.HOME | path join ".bun")
# Nushell does not source POSIX session-variable scripts, and uv-managed Python
# (e.g. google-colab-cli) cannot verify HTTPS on NixOS without a CA bundle file.
# macOS is excluded: Apple's /usr/bin/curl switches to its LibreSSL backend when
# SSL_CERT_FILE is set, and the nix-darwin bundle duplicates every plain cert as
# a TRUSTED CERTIFICATE block, so LibreSSL aborts with "cert already in hash
# table". Apple tools use the keychain; Nix tools get NIX_SSL_CERT_FILE below.
if $nu.os-info.name not-in ["windows" "macos"] and ("/etc/ssl/certs/ca-certificates.crt" | path exists) {
    $env.SSL_CERT_FILE = ($env.SSL_CERT_FILE? | default "/etc/ssl/certs/ca-certificates.crt")
}

# fzf defaults stay in Nushell because they require quoting.
$env.FZF_DEFAULT_OPTS = "--height 40% --layout=reverse --border --preview 'bat --color=always --style=numbers --line-range=:500 {}' --preview-window=right:60%"
$env.FZF_CTRL_T_OPTS = "--preview 'bat --color=always --style=numbers --line-range=:500 {}' --preview-window=right:60%"
$env.FZF_CTRL_R_OPTS = "--preview 'echo {}' --preview-window=up:3:hidden:wrap --bind 'ctrl-/:toggle-preview'"
# Atuin owns Ctrl-R for history; disable fzf's Ctrl-R binding.
$env.FZF_CTRL_R_COMMAND = ""
# Alt-C (cd into subdir) tree preview.
$env.FZF_ALT_C_OPTS = "--preview 'ls -la {} | head -200' --preview-window=right:60%"

let preferred_path = [
    ($env.HOME | path join ".nix-profile" "bin")
    "/nix/var/nix/profiles/default/bin"
    ($env.HOME | path join ".local/bin")
    ($env.HOME | path join ".blood/bin")
    ($env.PI_CODING_AGENT_DIR | path join "bin")
    ($env.HOME | path join ".cargo/bin")
    ($env.HOME | path join "go/bin")
    ($env.HOME | path join ".opencode/bin")
    ($env.HOME | path join ".npm-global/bin")
    ($env.BUN_INSTALL | path join "bin")
    "/usr/local/bin"
]
$env.PATH = (
    ($env.PATH | where { |dir| $dir not-in $preferred_path })
    | prepend $preferred_path
    | uniq
)

# macOS additions.
if $nu.os-info.name == "macos" {
    # Nushell does not source nix-darwin's set-environment, so the CA bundle
    # nix-darwin exports to zsh/bash never reaches it. Nix wrappers (notably
    # claude-code, which maps NIX_SSL_CERT_FILE to NODE_EXTRA_CA_CERTS) then
    # fall back to a CA store that fails on macOS with
    # UNABLE_TO_GET_ISSUER_CERT_LOCALLY. Match nix-darwin's path here.
    $env.NIX_SSL_CERT_FILE = ($env.NIX_SSL_CERT_FILE? | default "/etc/ssl/certs/ca-certificates.crt")
    # Drop the bundle if an older session inherited it; see the SSL_CERT_FILE
    # block above for why macOS curl rejects this file.
    if ($env.SSL_CERT_FILE? == "/etc/ssl/certs/ca-certificates.crt") {
        $env.SSL_CERT_FILE = null
    }
    let hm_bin = ($env.HOME | path join ".nix-profile" "bin")
    let system_bin = "/run/current-system/sw/bin"
    let legacy_nix = "/nix/var/nix/profiles/default/bin"
    let macos_tail = [
        "/opt/homebrew/bin"
        "/opt/homebrew/sbin"
        "/opt/local/bin"
        ($env.HOME | path join ".antigravity/antigravity/bin")
    ]
    # Keep Home Manager's CLI profile first, then nix-darwin's system profile
    # (which owns the Nix client and darwin-rebuild), then the legacy Nix
    # installer profile as fallback. Homebrew stays last for GUI and
    # macOS-integrated tools not provided by the profiles.
    $env.PATH = (
        ($env.PATH | where { |dir| ($dir not-in [$hm_bin $system_bin $legacy_nix $macos_tail]) })
        | prepend [$hm_bin $system_bin $legacy_nix]
        | append $macos_tail
        | uniq
    )

    if ("/usr/local/share/dotnet" | path exists) {
        $env.PATH = ($env.PATH | prepend "/usr/local/share/dotnet" | uniq)
        $env.DOTNET_ROOT = "/usr/local/share/dotnet"
    }
}

# ATOM_DATA_ROOT mirrors each machine's Home Manager module. Keep host-specific
# paths here because Nushell does not source hm-session-vars.sh on its own.
# `hostname -s` is a Unix flag; Windows hostname.exe takes no args.
if $nu.os-info.name != "windows" {
    let hostname_short = (hostname -s | str trim)
    if $hostname_short == "winx" {
        $env.ATOM_DATA_ROOT = "/mnt/c/Users/jbenjumeamoreno/atom-data"
    }
}

# HuggingFace cache — use fast storage when available.
if ("/mnt/ai_models" | path exists) {
    $env.HF_HOME = "/mnt/ai_models"
    $env.HF_HUB_CACHE = "/mnt/ai_models/models"
}

# Keep machine-specific secrets outside this repository. Treat the
# environment.d files as authoritative: remember their previously managed key
# names (never values), remove those inherited variables, then load the current
# assignments. This lets adding/removing any key in either file take effect on
# `exec nu` without disturbing unrelated environment variables. Later files
# win on duplicate keys, matching systemd directory semantics.
# A path can pass `path exists` and still be unreadable: sops-nix mounts the
# secrets file from a RAM disk on macOS, and after an unclean detach every read
# of it fails with "device not configured". A failed read counts as an absent
# file, so one dead mount cannot abort every shell start.
let env_sources = (["10-dotfiles.conf" "99-environment.conf"]
    | each { |name| $env.XDG_CONFIG_HOME | path join "environment.d" $name }
    | where { |p| $p | path exists }
    | each { |p| { path: $p, text: (try { open --raw $p } catch { "" }) } }
    | where { |source| $source.text | is-not-empty })
let managed_names_file = ($env.XDG_CACHE_HOME | path join "nushell" "environment.d-managed-keys")
let previous_secret_names = if ($managed_names_file | path exists) {
    open --raw $managed_names_file | lines | where { |name| $name | is-not-empty }
} else { [] }
# Commented-out `KEY=` lines name keys these files used to assign. Inherited
# copies of such retired keys (and of keys loaded on a previous start, per the
# manifest) must not survive a shell start: a parent process launched before
# an edit keeps the stale value in memory and passes it down to children.
let retired_secret_names = if ($env_sources | is-not-empty) {
    $env_sources
    | each { |source|
        $source.text
        | lines
        | each { |line| $line | str trim }
        | where { |line| $line | str starts-with "#" }
        | each { |line| $line | parse --regex '^#\s*(?<key>[A-Za-z_][A-Za-z0-9_]*)=' }
        | flatten
    }
    | flatten
    | each { |row| $row.key }
} else { [] }
let inherited_secret_names = (($previous_secret_names | append $retired_secret_names | uniq)
    | where { |name| $name in ($env | columns) })
if ($inherited_secret_names | is-not-empty) {
    hide-env ...$inherited_secret_names
}
let secrets = if ($env_sources | is-not-empty) {
    $env_sources
    | each { |source|
        $source.text
        | lines
        | each { |line| $line | str trim }
        | where { |line| ($line | is-not-empty) and not ($line | str starts-with "#") }
        | each { |line| $line | parse --regex '^(?<key>[A-Za-z_][A-Za-z0-9_]*)=(?<value>.*)$' }
        | flatten
    }
    | flatten
    # upsert = last assignment wins, matching systemd;
    # insert would abort on a duplicated key.
    | reduce --fold {} { |row, acc| $acc | upsert $row.key $row.value }
} else { {} }
if ($secrets | columns | length) > 0 {
    load-env $secrets
}
mkdir ($managed_names_file | path dirname)
($secrets | columns | str join "\n") | save --force $managed_names_file
