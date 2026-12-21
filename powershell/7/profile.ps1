# PowerShell Profile
# Source: ~/dotfiles/powershell/7/profile.ps1
#
# Performance budget: on this host every external process costs 40-100 ms
# (Defender realtime + EDR hooks), so this profile spawns nothing at startup
# unless it has to. Generated init scripts are cached *expanded* - see
# Initialize-GeneratedScript for why the tools' own "init" output is not
# cacheable as-is.

# ============================
# Session + paths
# ============================
$InteractiveSession = -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
$cacheRoot = Join-Path $env:LOCALAPPDATA "PowerShell"

# ============================
# PATH hygiene
# ============================
# Prepending is the only adjustment that earns per-shell cost. A prefix test is
# exact here because this profile is what puts these directories first, so a
# second `. $PROFILE` (the `rp` helper) hits the test instead of stacking a
# duplicate. The previous implementation scanned all ~70 entries twice and then
# rebuilt the whole value: measured 54-58 ms per shell, now 27-31 ms.
#
# PATH is deliberately NOT deduplicated any more. That pass existed because the
# profile used to call Get-Command for every tool, and each lookup walked the
# list; those probes are gone (see Tool resolution below), so nothing in a shell
# start pays for a fat PATH. The inherited duplicates stay harmless: the first
# occurrence wins, which is also the highest-priority one.
function Add-PrependedPath {
    param(
        [string]$Value,
        [string]$Directory
    )

    if ([string]::IsNullOrEmpty($Value)) {
        return $Directory
    }
    if ($Value.StartsWith($Directory + ';', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $Value
    }
    return "$Directory;$Value"
}

# Scoop pwsh takes priority over the old Program Files install.
$env:PATH = Add-PrependedPath $env:PATH "$env:USERPROFILE\scoop\apps\pwsh\current"

# uv tool installs (vibe, vibe-acp, and friends). The extension tool in
# pi-vibe-acp spawns `vibe-acp` by name, so this must be on PATH.
$uvTools = "$env:USERPROFILE\.local\bin"
if (Test-Path -LiteralPath $uvTools) {
    $env:PATH = Add-PrependedPath $env:PATH $uvTools
}

# ============================
# Tool resolution
# ============================
# Scoop exposes most tools as a shim in one directory, so resolving a name is
# one directory listing rather than a PATH walk. This matters because proving a
# tool is *absent* is the expensive case: a `Get-Command` miss or a scan of all
# 70 PATH entries costs ~95-107 ms here, while a couple of file stats costs ~1.
#
# Some apps are not shimmed at all - starship is exposed on PATH straight from
# scoop\apps\starship\current - so that layout is probed as well. Tools
# installed outside scoop are not found; everything this profile resolves comes
# from scoop. Aliases that only need a bare command name are unaffected, because
# they go through Set-Alias rather than this function.
$ScoopShims = Join-Path $env:USERPROFILE "scoop\shims"
$ScoopApps = Join-Path $env:USERPROFILE "scoop\apps"
$global:__ToolPathCache = @{}
$global:__ShimIndex = $null

function Get-ShimIndex {
    if ($null -eq $global:__ShimIndex) {
        $index = @{}
        if ([System.IO.Directory]::Exists($ScoopShims)) {
            foreach ($file in [System.IO.Directory]::EnumerateFiles($ScoopShims)) {
                if ([System.IO.Path]::GetExtension($file) -notin '.exe', '.cmd', '.bat') {
                    continue
                }
                $name = [System.IO.Path]::GetFileNameWithoutExtension($file)
                if (-not $index.ContainsKey($name)) {
                    $index[$name] = $file
                }
            }
        }
        $global:__ShimIndex = $index
    }
    return $global:__ShimIndex
}

function Get-ToolPath {
    param([Parameter(Mandatory)][string]$Name)

    if ($global:__ToolPathCache.ContainsKey($Name)) {
        return $global:__ToolPathCache[$Name]
    }

    $index = Get-ShimIndex
    $resolved = $null
    if ($index.ContainsKey($Name)) {
        $resolved = $index[$Name]
    } else {
        foreach ($extension in '.exe', '.cmd', '.bat') {
            $candidate = Join-Path $ScoopApps "$Name\current\$Name$extension"
            if ([System.IO.File]::Exists($candidate)) {
                $resolved = $candidate
                break
            }
        }
    }

    $global:__ToolPathCache[$Name] = $resolved
    return $resolved
}

# ============================
# Generated init caches
# ============================
# `starship init powershell` and `just --completions powershell` do NOT emit
# their init script: they emit a two-line stub that re-runs the tool and
# Invoke-Expressions the result. Caching that output therefore still spawns the
# tool on every single shell. Cache the expanded script instead.
#
# The marker line carries the tool binary's write timestamp, so upgrading a tool
# through scoop invalidates its cache automatically. Reading the timestamp is a
# file stat; the tool itself is never executed to check.
#
# The file is written as UTF-8 *with* BOM: Windows PowerShell 5.1 shares this
# cache and decodes BOM-less UTF-8 as the ANSI codepage, which corrupts the
# prompt glyphs and turns the init script into a parse error. Bump this marker
# version whenever the on-disk format changes.
$CacheFormat = "# dotfiles-pwsh-cache-v4"

function Initialize-GeneratedScript {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$ToolPath,
        [Parameter(Mandatory)][scriptblock]$Generate
    )

    if (-not (Test-Path -LiteralPath $cacheRoot)) {
        New-Item -ItemType Directory -Path $cacheRoot -Force | Out-Null
    }

    $stamp = 0
    try {
        $stamp = [System.IO.File]::GetLastWriteTimeUtc($ToolPath).Ticks
    } catch {
        # Unreadable binary: fall through with a zero stamp and regenerate.
    }
    $marker = "$CacheFormat tool-stamp=$stamp"

    $needsGeneration = $true
    if (Test-Path -LiteralPath $Path) {
        $firstLine = Get-Content -LiteralPath $Path -TotalCount 1 -ErrorAction Ignore
        $needsGeneration = ($firstLine -ne $marker)
    }

    if ($needsGeneration) {
        $body = & $Generate
        if ($null -ne $body -and "$body".Trim()) {
            Set-Content -LiteralPath $Path -Value ($marker, ($body | Out-String)) -Encoding utf8BOM
        }
    }

    if (Test-Path -LiteralPath $Path) {
        . $Path
    }
}

# ============================
# Starship Prompt
# ============================
$UsingAtuin = $env:DOTFILES_ENABLE_ATUIN -eq '1'

# ============================
# Prompt
# ============================
# Native prompt is the default: it renders in ~11 ms against starship's ~101 ms
# (measured here, both in a git repo) because it reads .git/HEAD instead of
# running a process. starship stays wired up as the fallback - set
# DOTFILES_NATIVE_PROMPT=0 and reload (`rp`) to go back - so this stays a
# one-line rollback rather than a rewrite if anything about the layout is wrong.
#
# DOTFILES_NATIVE_PROMPT=0 -> starship, DOTFILES_NATIVE_PROMPT=1 (or unset) -> native.
$NativePrompt = $env:DOTFILES_NATIVE_PROMPT -ne '0'

if ($InteractiveSession -and -not $NativePrompt) {
    $env:STARSHIP_CONFIG = "$env:USERPROFILE\.config\starship.toml"
    $starship = Get-ToolPath 'starship'
    if ($starship) {
        Initialize-GeneratedScript -Path (Join-Path $cacheRoot 'starship-init.ps1') -ToolPath $starship -Generate {
            $expanded = & $starship init powershell --print-full-init | Out-String

            # The generated module shells out to `starship prompt --continuation`
            # while loading, which is a ~73 ms spawn on every shell. The value is
            # just a string, so compute it here (during cache generation, where a
            # spawn is already happening) and bake it in. If the generated shape
            # ever changes, leave it alone rather than guess at a rewrite.
            $continuation = (& $starship prompt --continuation | Out-String).TrimEnd("`r", "`n")
            $pattern = '(?s)Set-PSReadLineOption -ContinuationPrompt \(\s*Invoke-Native .*?"--continuation"\s*\)\s*\)'
            if ([regex]::Matches($expanded, $pattern).Count -eq 1) {
                $literal = $continuation.Replace("'", "''")
                $expanded = [regex]::Replace($expanded, $pattern, "Set-PSReadLineOption -ContinuationPrompt '$literal'")
            }

            $expanded
        }
    }
}

# ============================
# Native prompt (default)
# ============================
if ($InteractiveSession -and $NativePrompt) {
    # Colours mirror starship.toml: os/user #7aa2f7, hostname #f7768e,
    # directory #9aa5ce, branch #7aa2f7, time #565f89, character #c0caf5.
    #
    # Escape sequences are built once here, not per prompt: a PowerShell
    # function call costs ~0.5 ms and each [Convert]::ToInt32 a little more, so
    # the obvious "helper per colour" version measured 11.8 ms per render. The
    # constants below bring it to ~2 ms, which is the whole reason this prompt
    # exists (starship: 49 ms, all of it process startup).
    $esc = [string][char]27
    $global:__Ansi = @{
        Reset = "$esc[0m"
        Blue  = "$esc[38;2;122;162;247m"
        Grey  = "$esc[38;2;154;165;206m"
        Red   = "$esc[38;2;247;118;142m"
        Dim   = "$esc[38;2;86;95;137m"
        Text  = "$esc[38;2;192;202;245m"
        Fill  = "$esc[1;30m"
    }
    $global:__AnsiPlain = "$esc\x5b[0-9;]*m"

    # Reads the branch from .git/HEAD instead of running git: the whole point of
    # this prompt. Walks up to the repository root, understands a .git *file*
    # (worktree or submodule), and shows a short SHA when HEAD is detached.
    function Get-GitBranchName {
        param([string]$Path)

        $directory = $Path
        $gitDirectory = $null
        for ($depth = 0; $depth -lt 40; $depth++) {
            $candidate = Join-Path $directory '.git'
            if ([System.IO.Directory]::Exists($candidate)) {
                $gitDirectory = $candidate
                break
            }
            if ([System.IO.File]::Exists($candidate)) {
                $pointer = [System.IO.File]::ReadAllText($candidate).Trim()
                if ($pointer.StartsWith('gitdir:')) {
                    $gitDirectory = $pointer.Substring(7).Trim()
                    if (-not [System.IO.Path]::IsPathRooted($gitDirectory)) {
                        $gitDirectory = Join-Path $directory $gitDirectory
                    }
                }
                break
            }
            $parent = Split-Path -Parent $directory
            if (-not $parent -or $parent -eq $directory) { break }
            $directory = $parent
        }

        if (-not $gitDirectory) { return $null }
        $head = Join-Path $gitDirectory 'HEAD'
        if (-not [System.IO.File]::Exists($head)) { return $null }

        $line = ([System.IO.File]::ReadAllText($head)).Trim()
        if ($line.StartsWith('ref: refs/heads/')) { return $line.Substring(16) }
        if ($line -match '^ref: refs/tags/(?<tag>.+)$') { return $Matches['tag'] }
        if ($line.Length -ge 7) { return $line.Substring(0, 7) }
        return $null
    }

    function global:prompt {
        $ansi = $global:__Ansi
        # These Nerd Font glyphs live outside the BMP (U+F0372 is astral), so they
        # need ConvertFromUtf32: [char]0xF0372 throws "Cannot convert value" and the
        # error aborts prompt rendering, leaving PowerShell's plain PS> fallback.
        $osGlyph = if ($IsWindows) { [char]::ConvertFromUtf32(0xF0372) + ' ' } else { [char]::ConvertFromUtf32(0xF17C) + ' ' }

        $segments = "$($ansi.Blue)$osGlyph$($ansi.Reset) " +
            "$($ansi.Blue)$env:USERNAME$($ansi.Red)@$env:COMPUTERNAME$($ansi.Reset) "

        $displayPath = $PWD.Path
        if ($displayPath.StartsWith($HOME, [System.StringComparison]::OrdinalIgnoreCase)) {
            $displayPath = '~' + $displayPath.Substring($HOME.Length)
        }
        $segments += "$($ansi.Grey)$displayPath$($ansi.Reset)"

        $branch = Get-GitBranchName $PWD.Path
        if ($branch) {
            $segments += " $($ansi.Blue) $branch$($ansi.Reset)"
        }

        # Tail is "at HH:MM " = 9 visible characters, so its width needs no regex.
        $tail = "$($ansi.Dim)at $((Get-Date).ToString('HH:mm'))$($ansi.Reset) "
        # Space by default so a narrow pane still separates the branch from 'at'.
        $dots = ' '
        $width = 0
        try { $width = $Host.UI.RawUI.WindowSize.Width } catch { }
        if ($width -gt 0) {
            $used = ($segments -replace $global:__AnsiPlain, '').Length + 9 + 1
            if ($width -gt $used) {
                $dots = "$($ansi.Fill)$('.' * ($width - $used))$($ansi.Reset)"
            }
        }

        return "$segments$dots$tail`n$($ansi.Text)$([char]0x276F)$($ansi.Reset) "
    }
}

# ============================
# Tool integrations
# ============================
# All of these hand out key handlers or completers, so they must run before the
# PSReadLine block below decides which chords belong to whom.
if ($InteractiveSession) {
    $zoxide = Get-ToolPath 'zoxide'
    if ($zoxide) {
        Initialize-GeneratedScript -Path (Join-Path $cacheRoot 'zoxide-init.ps1') -ToolPath $zoxide -Generate {
            $hook = if ($PSVersionTable.PSVersion.Major -ge 7) { 'pwd' } else { 'prompt' }
            & $zoxide init powershell --hook $hook
        }
    }

    # 34 ms of the startup budget for tab-completing `just` flags. Opt in when
    # you are writing recipes: $env:DOTFILES_ENABLE_JUST_COMPLETION = '1'.
    if ($env:DOTFILES_ENABLE_JUST_COMPLETION -eq '1') {
        $just = Get-ToolPath 'just'
        if ($just) {
            Initialize-GeneratedScript -Path (Join-Path $cacheRoot 'just-completions.ps1') -ToolPath $just -Generate {
                # `--completions powershell` only prints the two-line stub below, so
                # capture the completions the stub would have expanded to.
                $env:JUST_COMPLETE = 'powershell'
                try {
                    & $just
                } finally {
                    Remove-Item Env:\JUST_COMPLETE -ErrorAction Ignore
                }
            }
        }
    }

    # Atuin replaces PSConsoleHostReadLine and spawns `atuin history start` for
    # every accepted command line - measured at ~110 ms per command here, which
    # is the single largest per-command cost. Opt in, do not default it:
    #   $env:DOTFILES_ENABLE_ATUIN = '1'
    if ($UsingAtuin) {
        $atuin = Get-ToolPath 'atuin'
        if ($atuin) {
            Initialize-GeneratedScript -Path (Join-Path $cacheRoot 'atuin-init.ps1') -ToolPath $atuin -Generate {
                & $atuin init powershell
            }
        }
    }

    # 766 KB / 4751 lines of static flag completion for one command, parsed on
    # every shell start. Opt in when tab-completing uv actually helps:
    #   $env:DOTFILES_ENABLE_UV_COMPLETION = '1'
    if ($env:DOTFILES_ENABLE_UV_COMPLETION -eq '1') {
        $uv = Get-ToolPath 'uv'
        if ($uv) {
            Initialize-GeneratedScript -Path (Join-Path $cacheRoot 'uv-completion.ps1') -ToolPath $uv -Generate {
                & $uv generate-shell-completion powershell
            }
        }
    }
}

# ============================
# PSReadLine Configuration
# ============================
if ($InteractiveSession) {
    # Keep the history file small enough for fast startup and prediction.
    Set-PSReadLineOption -MaximumHistoryCount 2000
    Set-PSReadLineOption -HistoryNoDuplicates
    Set-PSReadLineOption -PredictionSource History
    Set-PSReadLineOption -PredictionViewStyle ListView
    Set-PSReadLineOption -EditMode Windows

    Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete
    Set-PSReadLineKeyHandler -Chord 'Ctrl+d' -Function DeleteChar

    if (-not $UsingAtuin) {
        Set-PSReadLineKeyHandler -Key UpArrow -Function HistorySearchBackward
        Set-PSReadLineKeyHandler -Key DownArrow -Function HistorySearchForward

        # fzf history picker. Bound here, after tool init, so nothing silently
        # rebinds Ctrl+r over it (Atuin used to win this chord).
        Set-PSReadLineKeyHandler -Chord 'Ctrl+r' -ScriptBlock {
            $historyPath = (Get-PSReadLineOption).HistorySavePath
            $command = Get-Content -LiteralPath $historyPath |
                Select-Object -Unique |
                fzf --height 40% --reverse
            if ($command) {
                [Microsoft.PowerShell.PSConsoleReadLine]::RevertLine()
                [Microsoft.PowerShell.PSConsoleReadLine]::Insert($command)
            }
        }
    }
}

# ============================
# FZF helpers
# ============================
function fd() {
    $dir = Get-ChildItem -Directory -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object { $_.FullName } |
        fzf --height 40% --reverse
    if ($dir) { Set-Location $dir }
}

function ff() {
    fzf --height 60% --reverse --preview 'bat --color=always --style=numbers --line-range=:500 {}' |
        ForEach-Object { Invoke-Item $_ }
}

# ============================
# Aliases
# ============================
Set-Alias -Name vim -Value nvim
Set-Alias -Name vi -Value nvim
Set-Alias -Name g -Value git
Set-Alias -Name cat -Value bat
if (Get-ToolPath 'eza') {
    Set-Alias -Name ls -Value eza
}
function ll { eza -la @args }

# ============================
# Modern Tool Aliases
# ============================
if (Get-ToolPath 'procs') {
    Set-Alias -Name ps -Value procs
}
if (Get-ToolPath 'dust') {
    Set-Alias -Name du -Value dust
}
if (Get-ToolPath 'duf') {
    Set-Alias -Name df -Value duf
}
if (Get-ToolPath 'glow') {
    Set-Alias -Name md -Value glow
}

# ============================
# Yazi Integration
# ============================
function y() {
    $tmp = New-TemporaryFile
    yazi $args --cwd-file $tmp
    if (Test-Path $tmp) {
        $cwd = Get-Content $tmp
        Remove-Item $tmp
        if ($cwd -ne "") {
            Set-Location $cwd
        }
    }
}

# ============================
# Utility Functions
# ============================
function .. { Set-Location .. }
function ... { Set-Location ../.. }
function .... { Set-Location ../../.. }

function ep { code $PROFILE }
function rp { . $PROFILE }

function mkcd($dir) { mkdir $dir -ErrorAction SilentlyContinue; Set-Location $dir }

function gs { git status -sb }
function gl { git log --oneline --graph --decorate -20 }
function gca($msg) { git add -A; git commit -m $msg }

function killp($name) {
    $proc = Get-Process | Where-Object { $_.Name -like "*$name*" }
    if ($proc) {
        $proc | Stop-Process -Force
        Write-Host "Killed $($proc.Name)" -ForegroundColor Green
    }
}

function extract($file) {
    switch ($file) {
        (*.zip) { Expand-Archive $file }
        (*.tar.gz) { tar -xzf $file }
        (*.tar) { tar -xf $file }
        (*.7z) { 7z x $file }
        default { Write-Host "Unknown archive type" }
    }
}

function weather($city = "Brussels") {
    curl -s "wttr.in/$city?format=3"
}

# ============================
# Environment Variables
# ============================
$DotfilesRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$env:BAT_THEME = "tokyonight_night"
$env:EZA_CONFIG_DIR = "$env:USERPROFILE\.config\eza"
$env:PI_CODING_AGENT_DIR = (Join-Path $DotfilesRoot "pi\agent")
$env:PI_CODING_AGENT_SESSION_DIR = (Join-Path $DotfilesRoot "pi\agent\sessions")

$SecretsLoader = Join-Path $DotfilesRoot "powershell\Load-Secrets.ps1"
if (Test-Path -LiteralPath $SecretsLoader) {
    . $SecretsLoader
    Import-DotfilesSecrets
}

# ============================
# Window Title
# ============================
$host.ui.RawUI.WindowTitle = "PowerShell | $env:USERNAME@$env:COMPUTERNAME"

# ============================
# Welcome Message
# ============================
if ($InteractiveSession) {
    Write-Host "`n  PowerShell $($PSVersionTable.PSVersion)" -ForegroundColor Cyan
    Write-Host "  $(Get-Location)" -ForegroundColor Yellow
    $hint = if ($UsingAtuin) { "Ctrl+r for atuin search" } else { "Ctrl+r for history" }
    Write-Host "  Tip: $hint, 'fd' for dir search, 'ff' for file search" -ForegroundColor Gray
    Write-Host ""
}
