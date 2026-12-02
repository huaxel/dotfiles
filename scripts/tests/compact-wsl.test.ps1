#Requires -Version 5.1
# The wsl function shadows the executable. Never run real cleanup or shutdown.
$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'compact-wsl.ps1'
$fixture = Join-Path ([System.IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
$env:LOCALAPPDATA = $fixture
$env:USERPROFILE = $fixture
$state = @{ Calls = @(); CleanupExit = 0; CleanupText = '' }
function wsl {
    $state.Calls += ($args -join ' ')
    $global:LASTEXITCODE = 0
    if ($args[0] -eq '--distribution') {
        $state.CleanupText = $input -join "`n"
        $global:LASTEXITCODE = $state.CleanupExit
    }
}

& $scriptPath -Distro 'Fixture Distro'
# PowerShell consumes the first -- for functions, unlike for native executables.
$expected = '--distribution Fixture Distro bash -s -- --windows-cleanup-only', '--shutdown', '--manage Fixture Distro --set-sparse true'
if (($state.Calls -join '|') -ne ($expected -join '|')) { throw "Unexpected WSL calls: $($state.Calls)" }
if (-not $state.CleanupText.Contains('WINDOWS_CLEANUP_ONLY=false')) { throw 'Shared cleanup script was not sent to WSL' }

$state.Calls = @()
& $scriptPath -Distro 'Fixture Distro' -SkipLinuxCleanup
if (($state.Calls -join '|') -ne ($expected[1..2] -join '|')) { throw "SkipLinuxCleanup routed incorrectly: $($state.Calls)" }

$state.Calls = @()
$state.CleanupExit = 7
try {
    & $scriptPath -Distro 'Fixture Distro'
    throw 'Expected a cleanup failure'
} catch {
    if ($_.Exception.Message -notlike '*WSL cleanup failed with exit code 7*') { throw }
}
if (($state.Calls -join '|') -ne $expected[0]) { throw "Shutdown or VHDX work followed a cleanup failure: $($state.Calls)" }

$state.Calls = @()
try {
    & $scriptPath -Distro 'Fixture Distro' -ExportFallback
    throw 'Expected explicit destructive confirmation to be required'
} catch {
    if ($_.Exception.Message -notlike '*ConfirmDestructive*') { throw }
}
if ($state.Calls.Count) { throw "WSL was called before destructive confirmation: $($state.Calls)" }
Write-Output 'WSL compaction routing tests passed'
