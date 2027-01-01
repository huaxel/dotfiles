#!/usr/bin/env bash
# just doctor — read-only health check for the CURRENT machine.
# Unlike `just ci` (repository state, same everywhere), this inspects
# machine-local state: tools, keys, env materialization, VPN, backups.
# It never changes anything: no builds, no activations, no network writes.
# Exit 0 when nothing needs attention, 1 when a ❌ item is present
# (⚠️ warnings never fail the run).
set -uo pipefail

DOTFILES_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$DOTFILES_DIR" || exit 1

failures=0
warnings=0

ok()    { echo "  ✅ $*"; }
warn()  { echo "  ⚠️  $*"; warnings=$((warnings + 1)); }
fail()  { echo "  ❌ $*"; failures=$((failures + 1)); }
section() { echo ""; echo "=== $* ==="; }

# Every Home Manager profile writes ~/.config/host-profile on activation
# (flake.nix), and `just nix-switch` refuses a marker naming another host.
# Use it instead of guessing from OS/arch: acer and leno are both
# x86_64-linux minimal server profiles, and fram can run either standalone
# Home Manager or the NixOS system layer.
host_key=""
host_marker="$HOME/.config/host-profile"
if [[ -r "$host_marker" ]]; then
    candidate=$(tr -d '[:space:]' < "$host_marker")
    case "$candidate" in
        juan@acer|juan@leno|juan@fram|juan@winx|juan@maca|juan@rasp) host_key=$candidate ;;
    esac
fi
short_host=$(hostname -s 2>/dev/null || hostname)
if [[ -z $host_key ]]; then
    case "$(uname -s):$short_host" in
        Linux:acer)  host_key="juan@acer" ;;
        Linux:leno)  host_key="juan@leno" ;;
        Linux:fram)  host_key="juan@fram" ;;
        Linux:rasp*) host_key="juan@rasp" ;;
        Darwin:maca) host_key="juan@maca" ;;
    esac
fi

# ── 1. Repo ──────────────────────────────────────────────────────────
section "Repo"
if ! git rev-parse --git-dir >/dev/null 2>&1; then
    fail "not a git checkout — reinstall from github.com/huaxel/dotfiles"
else
    branch=$(git branch --show-current 2>/dev/null || echo "?")
    echo "  branch: $branch ($(git log --oneline -1 | cut -c1-60))"
    if git status --porcelain 2>/dev/null | grep -v '^??' >/dev/null; then
        warn "uncommitted tracked changes — commit or stash before switching profiles"
    else
        ok "worktree clean"
    fi
    if git rev-parse --abbrev-ref '@{u}' >/dev/null 2>&1; then
        behind=$(git rev-list --count HEAD..'@{u}' 2>/dev/null || echo 0)
        ahead=$(git rev-list --count '@{u}'..HEAD 2>/dev/null || echo 0)
        if [ "$behind" -gt 0 ]; then
            warn "$behind commit(s) behind upstream — run: git pull"
        elif [ "$ahead" -gt 0 ]; then
            warn "$ahead local commit(s) not pushed"
        else
            ok "in sync with upstream"
        fi
    else
        warn "no upstream tracking branch"
    fi
fi

# ── 2. Nix ───────────────────────────────────────────────────────────
section "Nix"
if ! command -v nix >/dev/null 2>&1; then
    fail "nix not installed — see README bootstrap"
else
    echo "  nix: $(nix --version | head -1)"
    case ":$PATH:" in
        *":$HOME/.nix-profile/bin:"*) ok "profile bin on PATH" ;;
        *) warn "\$HOME/.nix-profile/bin not on PATH — open a login shell" ;;
    esac
    # A self-installed copy earlier on PATH (e.g. ~/.local/bin from a tool's own
    # updater) shadows the profile binary and pins an old version silently. Only
    # list CLIs whose version must follow the flake.
    nix_managed_bins=()
    for bin in "${nix_managed_bins[@]}"; do
        resolved=$(command -v "$bin" 2>/dev/null) || continue
        resolved=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' \
            "$resolved" 2>/dev/null || echo "$resolved")
        case "$resolved" in
            /nix/store/*) ok "$bin resolves to the Nix store" ;;
            *) warn "$bin resolves to $resolved, not the Nix store — remove it so the flake owns the version" ;;
        esac
    done
    system=$(nix eval --impure --raw --expr 'builtins.currentSystem' 2>/dev/null || echo unknown)
    if [[ -z $host_key ]]; then
        warn "no recognised ~/.config/host-profile marker on '$short_host' — pick a profile from flake.nix manually"
    else
        case "$host_key:$short_host" in
            juan@acer:acer|juan@leno:leno) ;;
            juan@acer:*|juan@leno:*)
                warn "host-profile marker '$host_key' disagrees with hostname '$short_host' — nix-switch will refuse" ;;
        esac
        case "$host_key" in
            juan@acer|juan@leno|juan@rasp) suggest_cmd="just nix-switch $host_key" ;;
            juan@fram|juan@winx)
                if [[ -e "${NIX_SWITCH_NIXOS_MARKER:-/run/current-system}" ]]; then
                    suggest_cmd="just nixos-switch"
                else
                    suggest_cmd="just nix-switch $host_key"
                fi ;;
            juan@maca) suggest_cmd="just darwin-switch" ;;
        esac
        echo "  system $system, profile $host_key → activation command: $suggest_cmd"
    fi
fi

# ── 2b. Command ownership ────────────────────────────────────────────
# The manifest is checked statically by check-macos; this catches the machine.
# An interactive zsh puts /opt/homebrew/bin ahead of ~/.nix-profile/bin, so a
# formula installed by hand (or by another agent) silently wins for the same
# command Nix already provides. Reported per formula, not per command: one
# formula owns a dozen binaries and the fix is one `brew uninstall`.
section "Command ownership"
if ! command -v brew >/dev/null 2>&1; then
    echo "  n/a (no Homebrew on this host)"
else
    brew_prefix=$(brew --prefix 2>/dev/null)
    if [ -n "$brew_prefix" ] && [ -d "$brew_prefix/bin" ] && [ -d "$HOME/.nix-profile/bin" ]; then
        while IFS=$'\t' read -r level message; do
            [ -z "${message:-}" ] && continue
            case "$level" in
                FAIL) fail "$message" ;;
                WARN) warn "$message" ;;
                OK)   ok "$message" ;;
            esac
        done < <(python3 - "$brew_prefix/bin" "$HOME/.nix-profile/bin" "$PATH" <<'PY'
import os, re, sys

brew_bin, nix_bin, path = sys.argv[1:4]
# Prerequisites installed before Home Manager exists; documented, deliberate.
BOOTSTRAP = {"age", "git", "sops"}

def owner(entry: str) -> str | None:
    """Formula owning a Homebrew bin symlink, e.g. ../Cellar/poppler/26.11.0/bin/pdftotext."""
    try:
        target = os.path.realpath(os.path.join(brew_bin, entry))
    except OSError:
        return None
    parts = target.split(os.sep)
    for marker in ("Cellar", "opt"):
        if marker in parts:
            index = parts.index(marker)
            if index + 1 < len(parts):
                return parts[index + 1]
    return None

duplicates = set(os.listdir(brew_bin)) & set(os.listdir(nix_bin))
by_formula: dict[str, list[str]] = {}
for command in duplicates:
    formula = owner(command)
    if formula and formula not in BOOTSTRAP:
        by_formula.setdefault(formula, []).append(command)

if not by_formula:
    print("OK\tno Homebrew formula shadows a Nix-provided command")
else:
    paths = path.split(":")
    brew_first = brew_bin in paths and (nix_bin not in paths or paths.index(brew_bin) < paths.index(nix_bin))
    winner = "Homebrew's copy runs" if brew_first else "the Nix copy runs"
    for formula in sorted(by_formula):
        commands = ", ".join(sorted(by_formula[formula])[:6])
        if len(by_formula[formula]) > 6:
            commands += f" +{len(by_formula[formula]) - 6} more"
        print(f"WARN\t{formula} is installed outside Nix and duplicates a Home Manager command ({commands}) - {winner}")
PY
                   )
    else
        echo "  n/a (need both a Homebrew prefix and a Nix profile)"
    fi
fi

# ~/.local/bin precedes ~/.nix-profile/bin in PATH, so a hand-installed binary
# or app-installed CLI there silently wins over Nix. Match basenames and flag
# anything that is not a Nix-store link; Llama.app owns its own llama CLI.
if [ -d "$HOME/.local/bin" ] && [ -d "$HOME/.nix-profile/bin" ]; then
    while IFS=$'\t' read -r level message; do
        [ -z "${message:-}" ] && continue
        case "$level" in
            FAIL) fail "$message" ;;
            WARN) warn "$message" ;;
            OK)   ok "$message" ;;
        esac
    done < <(python3 - "$HOME/.local/bin" "$HOME/.nix-profile/bin" "$PATH" <<'PY'
import os, sys

local_bin, nix_bin, path = sys.argv[1:4]
# Symlinks owned by an application rather than installed by hand.
APP_MANAGED = {"llama": os.path.expanduser("~/.llama-app/")}
nix_names = set(os.listdir(nix_bin))
local_names = set(os.listdir(local_bin))

issues: list[str] = []
for name in sorted(local_names):
    if name.endswith(".hm-backup"):
        continue
    entry = os.path.join(local_bin, name)
    if os.path.islink(entry) and not os.path.exists(entry):
        issues.append(f"WARN\tbroken symlink in ~/.local/bin: {name} -> {os.readlink(entry)}")
        continue
    if name not in nix_names:
        continue
    if os.path.islink(entry) and os.readlink(entry).startswith("/nix/store/"):
        continue
    real = os.path.realpath(entry)
    # A link into ~/.nix-profile/bin resolves to the Nix store too; Home
    # Manager owns it, so it is not a hand-installed shadow.
    if real.startswith("/nix/store/"):
        continue
    allow = APP_MANAGED.get(name)
    if allow and real.startswith(allow):
        continue
    paths = path.split(":")
    local_first = local_bin in paths and (nix_bin not in paths or paths.index(local_bin) < paths.index(nix_bin))
    winner = "local copy runs" if local_first else "Nix copy runs"
    issues.append(f"WARN\t~/.local/bin/{name} shadows Nix ({real}) - {winner}")

if issues:
    print("\n".join(issues))
else:
    print("OK\tno ~/.local/bin entry shadows a Nix-provided command or is broken")
PY
                   )
else
    echo "  n/a (need both ~/.local/bin and a Nix profile)"
fi

# ── 2c. macOS app ownership ──────────────────────────────────────────
# Machine state can drift from darwin/maca.nix when a cask is installed by
# hand or an App Store app is added outside programs.mas. Read-only audit.
section "macOS app ownership"
if [ "$(uname)" = "Darwin" ] && command -v brew >/dev/null 2>&1; then
    while IFS=$'\t' read -r level message; do
        [ -z "${message:-}" ] && continue
        case "$level" in
            FAIL) fail "$message" ;;
            WARN) warn "$message" ;;
            OK)   ok "$message" ;;
        esac
    done < <(python3 - "$DOTFILES_DIR/darwin/maca.nix" <<'PY'
import os, re, subprocess, sys

darwin = sys.argv[1]
try:
    text = open(darwin, encoding="utf-8").read()
except OSError as exc:
    print(f"WARN\tcannot read darwin/maca.nix: {exc}")
    sys.exit(0)

homebrew = re.search(r"homebrew\s*=\s*\{(?P<body>.*?)\n  \};", text, re.S)
casks_block = re.search(r"casks\s*=\s*\[(?P<body>.*?)\];", homebrew.group("body"), re.S) if homebrew else None
declared_casks = set(re.findall(r'"([^"]+)"', casks_block.group("body"))) if casks_block else set()
mas_block = re.search(r"programs\.mas\s*=\s*\{(?P<body>.*?)\n  \};", text, re.S)
packages_block = re.search(r"packages\s*=\s*\{(?P<body>.*?)\};", mas_block.group("body"), re.S) if mas_block else None
declared_mas = {name: app_id for name, app_id in re.findall(r'"([^"]+)"\s*=\s*(\d+);', packages_block.group("body"))} if packages_block else {}

env = {**os.environ, "HOMEBREW_NO_AUTO_UPDATE": "1"}
brew = subprocess.run(["brew", "list", "--cask"], capture_output=True, text=True, env=env)
if brew.returncode != 0:
    print(f"WARN\tbrew list --cask failed: {brew.stderr.strip().splitlines()[-1] if brew.stderr.strip() else 'unknown error'}")
else:
    installed_casks = set(brew.stdout.split())
    extra = sorted(installed_casks - declared_casks)
    missing = sorted(declared_casks - installed_casks)
    if extra:
        print("WARN\tHomebrew casks installed but not declared: " + ", ".join(extra))
    if missing:
        print("WARN\tHomebrew casks declared but not installed: " + ", ".join(missing))
    if not extra and not missing:
        print(f"OK\tHomebrew casks match darwin/maca.nix ({len(declared_casks)} declared)")

if not declared_mas:
    pass
else:
    try:
        mas = subprocess.run(["mas", "list"], capture_output=True, text=True)
    except FileNotFoundError:
        print("WARN\tmas is not installed; cannot verify App Store apps")
    else:
        if mas.returncode != 0:
            print("WARN\tmas list failed (signed in to the App Store?)")
        else:
            installed_mas = {}
            for line in mas.stdout.splitlines():
                match = re.match(r'^\s*(\d+)\s+(.*?)\s+\([^)]*\)\s*$', line)
                if match:
                    installed_mas[match.group(1)] = match.group(2).strip()
            extra_mas = sorted(set(installed_mas) - set(declared_mas.values()))
            missing_mas = sorted(set(declared_mas.values()) - set(installed_mas))
            for app_id in missing_mas:
                name = next(n for n, i in declared_mas.items() if i == app_id)
                print(f"WARN\tdeclared App Store app not installed: {name} ({app_id})")
            for app_id in extra_mas:
                print(f"WARN\tApp Store app installed outside programs.mas: {installed_mas[app_id]} ({app_id})")
            if not extra_mas and not missing_mas:
                print(f"OK\tApp Store apps match darwin/maca.nix ({len(declared_mas)} declared)")
PY
                   )
else
    echo "  n/a (macOS with Homebrew only)"
fi

# ── 3. Secrets ───────────────────────────────────────────────────────
section "Secrets"
key="$HOME/.config/sops/age/keys.txt"
if [ -f "$key" ]; then
    # BSD `stat -f` and GNU `stat -c` disagree, and `-f %Lp` on macOS prints
    # filesystem information instead of failing, so the old fallback chain
    # printed a file listing where the mode belonged. Ask Python once.
    perms=$(python3 -c 'import os, stat, sys
print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode))[2:])' "$key" 2>/dev/null || echo "?")
    if [ "$perms" = "600" ]; then ok "age key present (0600)"; else warn "age key is mode $perms, want 600"; fi
    if command -v sops >/dev/null 2>&1; then
        if sops --decrypt secrets/environment.d.enc >/dev/null 2>&1; then
            ok "sample secret decrypts"
        else
            fail "cannot decrypt secrets/environment.d.enc — wrong key? see secrets/README.md"
        fi
    else
        warn "sops not installed — skipping decrypt smoke test"
    fi
else
    fail "no age key at ~/.config/sops/age/keys.txt — restore before bootstrap"
fi

# ── 4. Shell environment ─────────────────────────────────────────────
section "Shell environment"
for f in "$HOME/.config/environment.d/10-dotfiles.conf" "$HOME/.config/environment.d/99-environment.conf"; do
    if [ -s "$f" ]; then ok "$(basename "$f") materialized ($(wc -l <"$f" | tr -d ' ') lines)";
    else fail "missing or empty: $f — Home Manager activation or secret deploy incomplete"; fi
done

# ── 5. Nushell setup ─────────────────────────────────────────────────
section "Nushell"
if ! command -v nu >/dev/null 2>&1; then
    fail "nu not installed"
elif ! scripts/nu-health.sh >/tmp/doctor-nu-health.log 2>&1; then
    fail "nu-health reported errors (see below)"; sed 's/^/    /' /tmp/doctor-nu-health.log | head -n 12
else
    ok "nu-health clean"
fi
rm -f /tmp/doctor-nu-health.log

# ── 6. Pi ────────────────────────────────────────────────────────────
section "Pi"
if [ -x bin/pi-healthcheck ]; then
    # Informational: pi-healthcheck grades cost/storage harshly by design;
    # only a hard tool failure counts against doctor.
    if bin/pi-healthcheck 2>/dev/null | tail -n 14; then
        ok "pi-healthcheck ran (see grades above; storage/cost Fs are advisory)"
    else
        fail "bin/pi-healthcheck errored — run it directly for details"
    fi
else
    warn "bin/pi-healthcheck not executable"
fi

# ── 7. Network / VPN ─────────────────────────────────────────────────
section "Network"
if command -v tailscale >/dev/null 2>&1; then
    if tailscale status --json >/dev/null 2>&1; then
        peer_count=$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(len(json.load(sys.stdin).get("Peer", {})))' 2>/dev/null || echo "?")
        ok "tailscale up ($peer_count peer(s))"
    else
        warn "tailscale installed but not connected — run: tailscale up"
    fi
else
    warn "tailscale not installed (needed for cross-host services)"
fi

# ── 8. WSL (only inside WSL) ─────────────────────────────────────────
if grep -qi microsoft /proc/version 2>/dev/null; then
    section "WSL"
    if scripts/wsl-vpn-setup.sh status 2>&1 | tail -n 5; then
        ok "vpn status readable (see above)"
    else
        warn "wsl-vpn-setup.sh status failed"
    fi
fi

# ── 9. Backup destination (macOS workstation path) ───────────────────
if [ "$(uname)" = "Darwin" ]; then
    section "Backup"
    if [ -d "/Volumes/KingstonPhotos" ]; then
        ok "backup volume mounted"
    else
        warn "backup volume absent — connect KingstonPhotos or run just backup-preflight to verify"
    fi
fi

# ── 10. Sustained CPU ────────────────────────────────────────────────
# Six stale `saurex` test clients once held ~97% CPU each for two days. Nothing
# named them: `just ci` went from 112 s to 4 h 32 m and two gate runs were
# killed by timeout before `uptime` was ever read. Report, do not kill: a long
# build or a training run looks the same from here, and only the owner knows.
section "CPU"
runaway=$(python3 - <<'PY'
import os, subprocess

def seconds(etime: str) -> int:
    """`ps` etime: MM:SS, HH:MM:SS, or DD-HH:MM:SS."""
    days, _, rest = etime.rpartition("-")
    parts = [int(p) for p in rest.split(":")]
    while len(parts) < 3:
        parts.insert(0, 0)
    hours, minutes, secs = parts
    return (int(days) if days else 0) * 86400 + hours * 3600 + minutes * 60 + secs

rows = subprocess.run(
    ["ps", "-Ao", "uid=,pid=,etime=,pcpu=,comm="], capture_output=True, text=True
).stdout.splitlines()
for row in rows:
    fields = row.split(None, 4)
    if len(fields) < 5:
        continue
    uid, pid, etime, pcpu, comm = fields
    try:
        if int(uid) != os.getuid() or float(pcpu) < 50:
            continue
        age = seconds(etime)
    except ValueError:
        continue
    if age < 3600:
        continue
    name = os.path.basename(comm.strip())
    # `pcpu` is what it is using now, not a lifetime average: report the age
    # separately so a 35-hour-old app caught in a spin does not read as 35
    # hours of spinning.
    print(f"{name} (pid {pid}) is using {float(pcpu):.0f}% CPU, alive {age // 3600}h{age % 3600 // 60:02d}m")
PY
)
if [ -z "$runaway" ]; then
    ok "no process older than an hour is burning more than half a core"
else
    while IFS= read -r line; do warn "$line"; done <<< "$runaway"
fi

# ── Summary ──────────────────────────────────────────────────────────
echo ""
if [ "$failures" -gt 0 ]; then
    echo "❌ $failures problem(s), $warnings warning(s) — see above"
    exit 1
fi
if [ "$warnings" -gt 0 ]; then
    echo "⚠️  $warnings warning(s), no blockers"
    exit 0
fi
echo "🟢  healthy"
