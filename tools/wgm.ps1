param(
    [string]$Action,
    [string]$Name,
    [string]$SourcePath
)

$ConfigPath = $env:WINDOWS_CONFIG_PATH
. "$ConfigPath\helpers\dep-checker.ps1"

$missingDeps = @(_TestDependencies -Commands "gsudo", "fzf", "wireguard")
if ($missingDeps.Count -gt 0)
{
    Write-Host "Missing: $($missingDeps -join ', ')" -ForegroundColor Red
    Write-Host "Stopped." -ForegroundColor Red
    return
}

. "$ConfigPath\helpers\backup-wg-configs.ps1"
. "$ConfigPath\helpers\wgm-helper.ps1"

# --- Paths --------------------------------------------------------------------
$configsDir = "$env:LOCALAPPDATA\windows-config-files\wgm\configs"
New-Item -ItemType Directory -Path $configsDir -Force > $null
$warpConf   = "$configsDir\warp\warp.conf"

# --- Helpers ------------------------------------------------------------------

function _GetAllConfigs {
    [pscustomobject]@{ Name = "warp"; Path = $warpConf; Builtin = $true }
    Get-ChildItem "$configsDir\*.conf" -File -ErrorAction SilentlyContinue |
        Where-Object BaseName -ne "warp" | Sort-Object Name | ForEach-Object {
            [pscustomobject]@{ Name = $_.BaseName; Path = $_.FullName; Builtin = $false }
        }
}

function _PickConfig($Prompt, [switch]$ExcludeBuiltin) {
    $configs = @(_GetAllConfigs | Where-Object { !$ExcludeBuiltin -or !$_.Builtin })
    if (!$configs) {
        Write-Host "No profiles to remove." -ForegroundColor Yellow
        return
    }
    $selected = $configs.Name | fzf --prompt="$Prompt > " --reverse --height=40%
    if (!$selected) { Write-Host "Cancelled." -ForegroundColor Yellow; return }
    $configs | Where-Object Name -eq $selected | Select-Object -First 1
}

# --- Actions ------------------------------------------------------------------
function _WgOn
{
    $wgProfile = _PickConfig "Connect to"
    if (!$wgProfile) { return }

    $active = Get-WgmActiveTunnel
    if ($active) {
        if ($active -eq $wgProfile.Name) {
            Write-Host "'$active' is already active and running." -ForegroundColor Yellow
            return
        }
        
        Write-Host "Turning off active tunnel '$active' first." -ForegroundColor Yellow
        
        if (-not (Disconnect-WgmTunnel -TunnelName $active -UseGsudo)) {
            Write-Host "Failed to disconnect '$active'. Aborting profile switch." -ForegroundColor Red
            return
        }
        Write-Host "Disconnected from '$active'." -ForegroundColor Green
        if (-not (Wait-WgmTunnelState -ExpectedTunnel $null)) {
            Write-Host "'$active' still active." -ForegroundColor Yellow
        }
    }

    if (-not (Test-Path -LiteralPath $wgProfile.Path)) {
        if ($wgProfile.Builtin -and $wgProfile.Name -eq "warp") {
            Write-Host "Generating warp config with wgcf..." -ForegroundColor Yellow
            $warpDir = Split-Path $wgProfile.Path -Parent
            New-Item -ItemType Directory -Path $warpDir -Force | Out-Null
            Push-Location $warpDir
            try {
                wgcf register --accept-tos
                wgcf generate
                $generated = Join-Path $warpDir "wgcf-profile.conf"
                Move-Item $generated $wgProfile.Path -Force -ErrorAction Stop
                Write-Host "Warp config generated: $($wgProfile.Path)" -ForegroundColor Green
            } catch {
                Write-Host "wgcf failed: $($_.Exception.Message)" -ForegroundColor Red
                return
            } finally {
                Pop-Location
            }
        } else {
            Write-Host "Config file not found: $($wgProfile.Path)" -ForegroundColor Red
            return
        }
    }
 
    gsudo wireguard /installtunnelservice $wgProfile.Path
    
    if ($LASTEXITCODE -eq 0) {
        if (-not (Wait-WgmTunnelState -ExpectedTunnel $wgProfile.Name)) {
            Write-Host "'$($wgProfile.Name)' not active yet." -ForegroundColor Yellow
        }
        Write-Host "Connected to $($wgProfile.Name)" -ForegroundColor Green
    } else {
        Write-Host "Failed to connect to $($wgProfile.Name)." -ForegroundColor Red
    }
}

function _WgOff
{
    $active = Get-WgmActiveTunnel 
    if (-not $active) {
        Write-Host "No active tunnel found." -ForegroundColor Yellow
        return
    }    
    if (Disconnect-WgmTunnel -TunnelName $active -UseGsudo) {
        if (-not (Wait-WgmTunnelState -ExpectedTunnel $null)) {
            Write-Host "'$active' still active." -ForegroundColor Yellow
        }
        Write-Host "Disconnected from $active" -ForegroundColor Green
    } else {
        Write-Host "Disconnect failed" -ForegroundColor Red
    }
}

function _WgAdd
{
    param([string]$Name, [string]$SourcePath)

    if (-not $Name -or -not $SourcePath) {
        Write-Host "Usage: wgm add <name> <path-to-conf>" -ForegroundColor Yellow
        return
    }
    
    $Name = $Name.ToLower().Trim()
    if ($Name -eq "warp") {
        Write-Host "'warp' is a built-in profile and cannot be overwritten." -ForegroundColor Red
        return
    }

    if (!$Name -or $Name.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) {
        Write-Host "Invalid name '$Name'" -ForegroundColor Red
        return
    }

    try {
        $src = Resolve-Path -LiteralPath $SourcePath -ErrorAction Stop
        # Copy to an exact filename. Never replace a profile or copy into a folder.
        [IO.File]::Copy($src.ProviderPath, "$configsDir\$Name.conf")
        Write-Host "Added profile '$Name'." -ForegroundColor Green
    } catch {
        Write-Host "Error copying file: $_" -ForegroundColor Red
    }
}

function _WgRemove
{
    $profileToRemove = _PickConfig "Remove profile" -ExcludeBuiltin
    if (!$profileToRemove) { return }
    $selected = $profileToRemove.Name
    $target = $profileToRemove.Path
    if (Test-Path -LiteralPath $target) {
        $backupRoot = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "windows-config-backup\wgm"
        if (-not (Backup-Configs -SourcePath $target -BackupDir $backupRoot)) { return }
        if (-not (Remove-WgmTunnelServices -ConfigsDir $configsDir -ProfileName $selected -UseGsudo)) {
            Write-Host "Profile kept because service cleanup failed." -ForegroundColor Red
            return
        }

        try {
            Remove-Item -LiteralPath $target -Force -ErrorAction Stop
            Write-Host "Removed profile: '$selected'." -ForegroundColor Green
        } catch {
            Write-Host "Failed to delete configuration file: $_" -ForegroundColor Red
        }
    } else {
        Write-Host "Config file not found: $target" -ForegroundColor Red
    }
}

function _WgStatus
{
    $configs = _GetAllConfigs
    $runningSvcs = Get-Service -Name "WireGuardTunnel*" -ErrorAction SilentlyContinue |
                   Where-Object { $_.Status -eq "Running" } |
                   ForEach-Object { $_.Name -replace '^WireGuardTunnel\$', '' }

    if ($runningSvcs) {
        foreach ($svc in $runningSvcs) {
            Write-Host "Connected: $svc" -ForegroundColor Green
        }
    } else {
        Write-Host "No active tunnel" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "Registered profiles:"

    foreach ($cfg in $configs) {
        $avail        = Test-Path -LiteralPath $cfg.Path
        $status_label = if ($avail) { "Available" } else { "Missing" }
        $tag          = if ($cfg.Builtin) { " [warp]" } else { "" }
        $active_marker = if ($runningSvcs -contains $cfg.Name) { " (active)" } else { "" }
        $msg_line     = "  {0}: {1}{2}{3}" -f $status_label, $cfg.Name, $tag, $active_marker

        if ($avail) {
            Write-Host $msg_line -ForegroundColor Green
        } else {
            Write-Host $msg_line -ForegroundColor Red
        }
    }
}

function _WgList
{
    $configs = _GetAllConfigs
    $active = Get-WgmActiveTunnel
    $nameWidth = ($configs | ForEach-Object { $_.Name.Length } | Measure-Object -Maximum).Maximum

    Write-Host ""
    foreach ($cfg in $configs) {
        $paddedName = $cfg.Name.PadRight($nameWidth)
        if ($cfg.Name -eq $active) { Write-Host "$paddedName  (active)" -ForegroundColor Green }
        else { Write-Host $paddedName }
    }
}

# ==============================================================================
# DISPATCH ENTRY
# ==============================================================================

switch ($Action) {
    "on"     { _WgOn }
    "off"    { _WgOff }
    "add"    { _WgAdd -Name $Name -SourcePath $SourcePath }
    "rm"     { _WgRemove } 
    "status" { _WgStatus }
    "ls"     { _WgList }
    default {
        Write-Host ">WireGuard Manager" -ForegroundColor Blue
        Write-Host "Usage: wgm <action> [arguments]" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "Actions:"
        Write-Host "  on       - Connect to a tunnel"
        Write-Host "  off      - Disconnect active tunnel"
        Write-Host "  add      - Add a new profile (wgm add <name> <path>)"
        Write-Host "  rm       - Remove a WireGuard Profile"
        Write-Host "  status   - Show tunnel status and all profiles"
        Write-Host "  ls       - List profile names (* marks the active one)"
        Write-Host ""
    }
}
