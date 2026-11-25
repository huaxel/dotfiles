#Requires -Version 5.1

<#
.SYNOPSIS
    Reach the tailnet from Windows through the SOCKS5 proxy in the NixOS WSL distro.

.DESCRIPTION
    Boots the distro if needed, waits for 127.0.0.1:<Port>, then optionally runs
    a command with ALL_PROXY/NO_PROXY set for that process tree only.

    Nothing is written to the user environment on purpose. A machine-wide
    ALL_PROXY points every proxy-aware tool at a port that only exists while
    the distro is running, and WinINet/.NET consumers ignore it anyway, so the
    variable buys less than it costs. Scope it per invocation instead.

    The proxy itself is nixos-wsl/socks-proxy.nix. Always use the socks5h form:
    that is what makes the distro resolve the name.

.PARAMETER Command
    Command line to run with the proxy variables set. Omit to report status only.

.PARAMETER Distro
    WSL distro that hosts the proxy. Default: NixOS.

.PARAMETER Port
    Proxy port. Default: 1055.

.PARAMETER TimeoutSeconds
    How long to wait for the port after booting the distro. Default: 60.

.PARAMETER NoBoot
    Report/attach only; never start the distro.

.PARAMETER Register
    Drop a shortcut in the Startup folder that boots the distro at sign-in, so
    the proxy is up shortly after logon. Costs the distro's RAM for the whole
    session. A Startup shortcut, not a scheduled task: schtasks task creation
    returns "Access is denied" on this Intune-managed host.

.PARAMETER Unregister
    Remove that Startup shortcut.

.EXAMPLE
    .\scripts\wsl-proxy.ps1

.EXAMPLE
    .\scripts\wsl-proxy.ps1 -Command 'curl.exe -sSI https://framearch-juan.bonobo-fort.ts.net'

.EXAMPLE
    .\scripts\wsl-proxy.ps1 -Register
#>

param(
    [string]$Command = "",
    [string]$Distro = "NixOS",
    [int]$Port = 1055,
    [int]$TimeoutSeconds = 60,
    [switch]$NoBoot,
    [switch]$Register,
    [switch]$Unregister
)

$ErrorActionPreference = "Stop"
$startupDir = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Startup"
$shortcutPath = Join-Path $startupDir "wsl-socks-proxy-boot.lnk"

function Test-ProxyPort {
    param([int]$Port, [int]$TimeoutMs = 500)

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $pending = $client.BeginConnect("127.0.0.1", $Port, $null, $null)
        if (-not $pending.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($pending)
        return $true
    }
    catch {
        return $false
    }
    finally {
        $client.Close()
    }
}

function Wait-ProxyPort {
    param([int]$Port, [int]$TimeoutSeconds)

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        if (Test-ProxyPort -Port $Port) { return $true }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    return $false
}

if ($Register -and $Unregister) {
    throw "Choose -Register or -Unregister, not both."
}

if ($Unregister) {
    if (Test-Path -LiteralPath $shortcutPath) {
        Remove-Item -LiteralPath $shortcutPath -Force
        Write-Host "Removed startup shortcut '$shortcutPath'."
    }
    else {
        Write-Host "No startup shortcut at '$shortcutPath' to remove."
    }
    return
}

if ($Register) {
    if (-not (Test-Path -LiteralPath $startupDir)) {
        throw "Startup folder missing: $startupDir"
    }

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = Join-Path $env:SystemRoot "System32\wsl.exe"
    $shortcut.Arguments = "-d $Distro -e /bin/true"
    $shortcut.WindowStyle = 7
    $shortcut.Description = "Boot $Distro so the SOCKS5 proxy on 127.0.0.1:$Port is available"
    $shortcut.Save()

    Write-Host "Registered startup shortcut '$shortcutPath'."
    Write-Host "It boots $Distro at sign-in so 127.0.0.1:$Port is up (minimised window flash)."
    Write-Host "Remove it with: .\scripts\wsl-proxy.ps1 -Unregister"
    return
}

$up = Test-ProxyPort -Port $Port
if (-not $up -and -not $NoBoot) {
    Write-Host "Starting $Distro ..."
    & wsl.exe -d $Distro -e /bin/true
    if ($LASTEXITCODE -ne 0) {
        throw "wsl.exe -d $Distro failed with exit code $LASTEXITCODE."
    }
    $up = Wait-ProxyPort -Port $Port -TimeoutSeconds $TimeoutSeconds
}

if (-not $up) {
    throw "Nothing is listening on 127.0.0.1:$Port. Inspect with: wsl -d $Distro -u root -- systemctl status socks-proxy"
}

$proxyUrl = "socks5h://127.0.0.1:$Port"
$noProxy = "localhost,127.0.0.1,::1"

if (-not $Command) {
    Write-Host "SOCKS5 proxy is listening on $proxyUrl"
    Write-Host "Run something through it:  .\scripts\wsl-proxy.ps1 -Command '<command>'"
    Write-Host "Or scope it by hand:       `$env:ALL_PROXY='$proxyUrl'; `$env:NO_PROXY='$noProxy'"
    return
}

$saved = @{
    ALL_PROXY = $env:ALL_PROXY
    NO_PROXY  = $env:NO_PROXY
}

$exitCode = 0
try {
    $env:ALL_PROXY = $proxyUrl
    $env:NO_PROXY = $noProxy
    & cmd.exe /c $Command
    $exitCode = $LASTEXITCODE
}
finally {
    foreach ($name in $saved.Keys) {
        if ($null -eq $saved[$name]) {
            Remove-Item "Env:$name" -ErrorAction SilentlyContinue
        }
        else {
            Set-Item "Env:$name" $saved[$name]
        }
    }
}

exit $exitCode
