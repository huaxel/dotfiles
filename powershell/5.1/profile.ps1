# PowerShell 5.1 Profile
# Source: ~/dotfiles/powershell/5.1/profile.ps1

$InteractiveSession = -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected

# Starship Prompt
#
# `starship init powershell` does not print the init script: it prints a stub
# that re-runs starship and Invoke-Expressions the result. Caching that stub
# still spawns starship on every shell, so cache the expanded script instead.
# The cache is shared with the pwsh 7 profile - the marker line is identical.
$env:STARSHIP_CONFIG = "$env:USERPROFILE\.config\starship.toml"

function Initialize-StarshipCache {
    param([string]$ToolPath, [string]$CachePath)

    $cacheDir = Split-Path -Parent $CachePath
    if (-not (Test-Path -LiteralPath $cacheDir)) {
        New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
    }

    # The marker carries the binary's timestamp, so upgrading starship through
    # scoop invalidates the cache without executing it. The version must match
    # the pwsh 7 profile exactly: both shells share this file, and a mismatch
    # would make them regenerate it for each other on every start.
    $marker = "# dotfiles-pwsh-cache-v4 tool-stamp=$([System.IO.File]::GetLastWriteTimeUtc($ToolPath).Ticks)"
    $cached = $null
    if (Test-Path -LiteralPath $CachePath) {
        $cached = Get-Content -LiteralPath $CachePath -TotalCount 1 -ErrorAction SilentlyContinue
    }

    if ($cached -ne $marker) {
        $body = & $ToolPath init powershell --print-full-init | Out-String

        # The generated module shells out to `starship prompt --continuation`
        # while loading (~73 ms per shell). Bake the string in instead; if the
        # generated shape changes, leave it alone rather than guess. Must stay
        # identical to the pwsh 7 profile so the shared cache does not flip-flop.
        $continuation = (& $ToolPath prompt --continuation | Out-String).TrimEnd("`r", "`n")
        $pattern = '(?s)Set-PSReadLineOption -ContinuationPrompt \(\s*Invoke-Native .*?"--continuation"\s*\)\s*\)'
        if ([regex]::Matches($body, $pattern).Count -eq 1) {
            $literal = $continuation.Replace("'", "''")
            $body = [regex]::Replace($body, $pattern, "Set-PSReadLineOption -ContinuationPrompt '$literal'")
        }

        if ($body.Trim()) {
            # UTF-8 *with* BOM is mandatory: 5.1 decodes BOM-less UTF-8 as the
            # ANSI codepage, corrupting the prompt glyphs into parse errors.
            $encoding = New-Object System.Text.UTF8Encoding($true)
            [System.IO.File]::WriteAllText($CachePath, "$marker`r`n$body", $encoding)
        }
    }

    if (Test-Path -LiteralPath $CachePath) {
        . $CachePath
    }
}

if ($InteractiveSession) {
    $starshipCommand = Get-Command starship -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($starshipCommand) {
        Initialize-StarshipCache -ToolPath $starshipCommand.Source `
            -CachePath (Join-Path $env:LOCALAPPDATA "PowerShell\starship-init.ps1")
    }
}

# PSReadLine. PredictionSource requires newer PSReadLine than some Windows
# PowerShell 5.1 installations provide, so keep it optional.
if ($InteractiveSession -and (Get-Command Set-PSReadLineOption -ErrorAction SilentlyContinue)) {
    try { Set-PSReadLineOption -PredictionSource History -ErrorAction Stop } catch {}
    Set-PSReadLineOption -EditMode Windows
    Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete
}

# Aliases. Windows PowerShell 5.1 ships `cat` as an AllScope alias, so
# overriding it needs -Force -Option AllScope; guard on the target existing so
# a missing tool never aborts the profile.
function Set-ProfileAlias {
    param([string]$Name, [string]$Value)
    if (-not (Get-Command $Value -ErrorAction SilentlyContinue)) { return }
    Set-Alias -Name $Name -Value $Value -Force -Option AllScope -Scope Global
}

Set-ProfileAlias vim nvim
Set-ProfileAlias vi nvim
Set-ProfileAlias g git
Set-ProfileAlias cat bat

# Utility Functions
function .. { Set-Location .. }
function ... { Set-Location ../.. }
function gs { git status -sb }
function gl { git log --oneline --graph --decorate -20 }
function gca($msg) { git add -A; git commit -m $msg }
function ep { code $PROFILE }
function rp { . $PROFILE }

# llama.cpp inference server
function llama-serve {
  & "$env:USERPROFILE\.config\llama.cpp\start-server.ps1" @args
}

# Environment Variables
$DotfilesRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$env:PI_CODING_AGENT_DIR = (Join-Path $DotfilesRoot "pi\agent")
$env:PI_CODING_AGENT_SESSION_DIR = (Join-Path $DotfilesRoot "pi\agent\sessions")

$SecretsLoader = Join-Path $DotfilesRoot "powershell\Load-Secrets.ps1"
if (Test-Path -LiteralPath $SecretsLoader) {
    . $SecretsLoader
    Import-DotfilesSecrets
}

# Window Title
$host.ui.RawUI.WindowTitle = "PowerShell 5.1 | $env:USERNAME@$env:COMPUTERNAME"
