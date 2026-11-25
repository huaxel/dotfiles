<#
.SYNOPSIS
    Measures the PowerShell startup and per-command hotpaths on this host.

.DESCRIPTION
    Answers two separate questions with numbers, because they have different
    fixes:

      1. How much does the profile add before you can type?
      2. What does each command cost after that?

    Measurement notes, learned the hard way on this host:

      * The profile gates its expensive blocks on `$InteractiveSession`. Any
        measurement that redirects stdout measures a *different, cheaper*
        profile, so startup is timed in a real (hidden) console window and
        wall-clocked from the parent process.
      * Process creation here costs tens of milliseconds, so the number of
        spawned tools - not the amount of work - dominates.

.PARAMETER Runs
    Samples per measurement. The median is reported; 1 is too noisy, 5 is enough.

.PARAMETER Repository
    Git repository used for the in-repo measurements. Defaults to the repository
    containing this script.

.EXAMPLE
    pwsh -NoProfile -File scripts/bench-pwsh-profile.ps1

.EXAMPLE
    pwsh -NoProfile -File scripts/bench-pwsh-profile.ps1 -Runs 3 -Repository ~/src/pi-vibe-acp
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 50)]
    [int]$Runs = 5,

    [string]$Repository = ''
)

$ErrorActionPreference = 'Stop'

$temp = Join-Path ([System.IO.Path]::GetTempPath()) 'bench-pwsh-profile'
New-Item -ItemType Directory -Path $temp -Force | Out-Null
$pwshExe = Join-Path $PSHOME 'pwsh.exe'

function Get-Median {
    param([double[]]$Samples)
    $sorted = $Samples | Sort-Object
    [math]::Round($sorted[[int]($sorted.Count / 2)], 0)
}

function Format-Row {
    param([string]$Label, [string]$Value, [string]$Unit = 'ms')
    '  {0,-28} {1,7} {2}' -f $Label, $Value, $Unit
}

# ------------------------------------------------------- cold start
# The child is dot-sourced in a real console window so the profile takes its
# interactive path. Two numbers are reported: the profile's own execution time
# (stable) and wall clock from process start (what you actually wait for).
#
# The target path is handed over in a file, not argv: $PROFILE lives under
# "OneDrive - Brussels Fiscalit\..." and the non-ASCII character does not
# survive Start-Process argument marshalling - it silently becomes a profile
# that fails to load, which makes the profile look free.
$startupHelper = Join-Path $temp 'startup.ps1'
Set-Content -LiteralPath $startupHelper -Value @'
param([string]$OutFile)
$interactive = -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
$targetFile = Join-Path $env:LOCALAPPDATA 'Temp\bench-pwsh-profile\target.txt'
$target = (Get-Content -LiteralPath $targetFile -Raw).Trim()
$sw = [System.Diagnostics.Stopwatch]::StartNew()
if ($target -ne 'none') { . $target }
$sw.Stop()
"$($sw.ElapsedMilliseconds)|$interactive" | Set-Content -LiteralPath $OutFile
'@
$targetFile = Join-Path $temp 'target.txt'

function Measure-Startup {
    param([string]$ProfilePath)

    Set-Content -LiteralPath $targetFile -Value $ProfilePath
    $inner = @()
    $wall = @()
    for ($i = 0; $i -le $Runs; $i++) {
        $out = Join-Path $temp 'startup-out.txt'
        Remove-Item -LiteralPath $out -ErrorAction Ignore
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Start-Process -FilePath $pwshExe -WindowStyle Hidden -Wait -ArgumentList @(
            '-NoLogo', '-NoProfile', '-File', $startupHelper, $out) | Out-Null
        $sw.Stop()
        $line = Get-Content -LiteralPath $out -ErrorAction Ignore
        if (-not $line) { throw "startup helper produced no timing for '$ProfilePath'" }
        $fields = $line -split '\|'
        if ($fields[1] -ne 'True') {
            throw "profile did not take the interactive path (got '$($fields[1])')"
        }
        if ($i -gt 0) {
            $inner += [int]$fields[0]
            $wall += [int]$sw.ElapsedMilliseconds
        }
    }
    [pscustomobject]@{
        Inner = Get-Median $inner
        Wall  = Get-Median $wall
    }
}

Write-Host "`ncold start" -ForegroundColor Cyan
$bare = Measure-Startup -ProfilePath 'none'
$profiled = Measure-Startup -ProfilePath (Join-Path $HOME 'dotfiles\powershell\7\profile.ps1')
Format-Row 'bare engine (wall)' $bare.Wall
Format-Row 'profile only' $profiled.Inner
Format-Row 'with profile (wall)' $profiled.Wall
Format-Row 'profile overhead (wall)' ($profiled.Wall - $bare.Wall)

# ------------------------------------------------------- spawn cost
Write-Host "`nprocess spawn baseline" -ForegroundColor Cyan
foreach ($tool in 'git', 'starship', 'eza', 'bat') {
    if (-not (Get-Command $tool -ErrorAction Ignore)) { continue }
    $samples = @()
    for ($i = 0; $i -le $Runs; $i++) {
        $samples += (Measure-Command { & $tool --version 2>&1 | Out-Null }).TotalMilliseconds
    }
    Format-Row "$tool --version" (Get-Median $samples[1..($samples.Count - 1)])
}

# ------------------------------------------------------- prompt
Write-Host "`nstarship prompt render (per command)" -ForegroundColor Cyan
if (Get-Command starship -ErrorAction Ignore) {
    $env:STARSHIP_CONFIG = Join-Path $HOME '.config\starship.toml'
    $render = { & starship prompt --terminal-width 120 --status 0 2>&1 | Out-Null }

    $samples = @()
    Push-Location $HOME
    try {
        for ($i = 0; $i -le $Runs; $i++) { $samples += (Measure-Command $render).TotalMilliseconds }
    } finally { Pop-Location }
    Format-Row 'outside a git repo' (Get-Median $samples[1..($samples.Count - 1)])

    if (-not $Repository) { $Repository = Split-Path -Parent $PSScriptRoot }
    if ($Repository -and (Test-Path -LiteralPath (Join-Path $Repository '.git'))) {
        $samples = @()
        Push-Location $Repository
        try {
            for ($i = 0; $i -le $Runs; $i++) { $samples += (Measure-Command $render).TotalMilliseconds }
        } finally { Pop-Location }
        Format-Row 'inside a git repo' (Get-Median $samples[1..($samples.Count - 1)])
    } else {
        Write-Host '  (no git repository found; pass -Repository)' -ForegroundColor DarkGray
    }
} else {
    Write-Host '  starship not installed' -ForegroundColor DarkGray
}

# ------------------------------------------------------- git scan
if ($Repository -and (Test-Path -LiteralPath (Join-Path $Repository '.git'))) {
    Write-Host "`ngit scan (what the prompt pays for)" -ForegroundColor Cyan
    Push-Location $Repository
    try {
        $status = Get-Median (1..$Runs | ForEach-Object {
            (Measure-Command { git status --porcelain=v2 --branch 2>&1 | Out-Null }).TotalMilliseconds
        })
        $revParse = Get-Median (1..$Runs | ForEach-Object {
            (Measure-Command { git rev-parse --show-toplevel 2>&1 | Out-Null }).TotalMilliseconds
        })
        Format-Row 'git status --porcelain' $status
        Format-Row 'git rev-parse' $revParse
        Format-Row 'tracked files' (git ls-files | Measure-Object).Count 'files'
    } finally { Pop-Location }
}

# ------------------------------------------------------- per-command hooks
Write-Host "`nper-command hooks" -ForegroundColor Cyan
if ($env:DOTFILES_ENABLE_ATUIN -eq '1' -and (Get-Command atuin -ErrorAction Ignore)) {
    $env:ATUIN_SESSION = 'bench'
    $samples = @()
    for ($i = 0; $i -le $Runs; $i++) {
        $samples += (Measure-Command { atuin history start --hook --command-from-env 2>&1 | Out-Null }).TotalMilliseconds
    }
    Format-Row 'atuin history start' (Get-Median $samples[1..($samples.Count - 1)])
} else {
    Write-Host '  atuin disabled (DOTFILES_ENABLE_ATUIN != 1)' -ForegroundColor DarkGray
}

if (Get-Command zoxide -ErrorAction Ignore) {
    $samples = @()
    for ($i = 0; $i -le $Runs; $i++) {
        $samples += (Measure-Command { zoxide add -- $HOME 2>&1 | Out-Null }).TotalMilliseconds
    }
    Format-Row 'zoxide add (per cd)' (Get-Median $samples[1..($samples.Count - 1)])
}

# ------------------------------------------------------- PATH
# Measured after the profile has run: deduplication happens there.
Write-Host "`nPATH (after profile)" -ForegroundColor Cyan
$pathReport = Join-Path $temp 'path-report.ps1'
Set-Content -LiteralPath $pathReport -Value @'
$entries = @($env:PATH -split ';' | Where-Object { $_.Trim() })
$normalized = @($entries | ForEach-Object { $_.Trim().TrimEnd('\') })
$dupes = @($normalized | Group-Object | Where-Object { $_.Count -gt 1 })
"$($entries.Count)|$($dupes.Count)|$($env:PATH.Length)"
'@
$report = & $pwshExe -NoLogo -File $pathReport
$fields = $report -split '\|'
Format-Row 'entries' $fields[0] 'entries'
Format-Row 'duplicate directories' $fields[1] 'dirs'
Format-Row 'characters' $fields[2] 'chars'
Write-Host ''
