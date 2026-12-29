# ==============================================================================
# wgm-helper.ps1
# ==============================================================================
function Get-WgmActiveTunnel {
    $tunnel = wg show interfaces 2>$null | Select-Object -First 1
    if ($null -eq $tunnel) { return $null }
    return $tunnel.Trim()
}

function Wait-WgmTunnelState {
    param(
        [string]$ExpectedTunnel,
        [int]$TimeoutMs = 8000,
        [int]$PollMs = 200
    )
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    do {
        $active = Get-WgmActiveTunnel
        if ($ExpectedTunnel) {
            if ($active -eq $ExpectedTunnel) { return $true }
        } elseif (-not $active) {
            return $true
        }
        Start-Sleep -Milliseconds $PollMs
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Remove-WgmTunnelServices {
    param(
        [Parameter(Mandatory)][string]$ConfigsDir,
        [string]$ProfileName,
        [switch]$UseGsudo
    )

    try {
        $services = Get-CimInstance Win32_Service -Filter "Name LIKE 'WireGuardTunnel$%'" -ErrorAction Stop
        foreach ($service in $services) {
            $name = $service.Name.Substring('WireGuardTunnel$'.Length)
            if ($ProfileName -and $name -ne $ProfileName) { continue }

            # Check the registered path even when the config no longer exists.
            if ($service.PathName -notmatch '\s/tunnelservice\s+"?([^"]+)"?$') { continue }
            $config = $Matches[1]
            $expected = Join-Path $ConfigsDir "$name.conf"
            if ($name -eq 'warp') { $expected = Join-Path $ConfigsDir 'warp\warp.conf' }
            if ($config -ne $expected) { continue }

            if (-not (Disconnect-WgmTunnel -TunnelName $name -UseGsudo:$UseGsudo) -or
                (Get-CimInstance Win32_Service -Filter "Name LIKE 'WireGuardTunnel$%'" -ErrorAction Stop | Where-Object Name -eq $service.Name)) {
                throw "Failed to uninstall WireGuard tunnel '$name'."
            }
        }
        return $true
    } catch {
        Write-Warning "WGM cleanup failed: $_"
        return $false
    }
}

function Disconnect-WgmTunnel {
    param(
        [Parameter(Mandatory)][string]$TunnelName,
        [switch]$UseGsudo
    )
    if ($UseGsudo -and (Get-Command gsudo -ErrorAction SilentlyContinue))
    {
        gsudo wireguard /uninstalltunnelservice $TunnelName | Out-Host
    }
    else
    {
        wireguard /uninstalltunnelservice $TunnelName | Out-Host
    }

    return ($LASTEXITCODE -eq 0)
}
