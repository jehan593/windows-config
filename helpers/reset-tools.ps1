function Remove-TunnelManager {
    param(
        [Parameter(Mandatory)][ValidateSet('wgm','wpm')][string]$Manager,
        [Parameter(Mandatory)][string]$DataRoot,
        [Parameter(Mandatory)][string]$BackupRoot
    )

    try {
        $dir = Join-Path $DataRoot $Manager
        if ($Manager -eq 'wpm') {
            $services = Get-CimInstance Win32_Service -Filter "Name LIKE '%-wpm'" -ErrorAction Stop
            if ($services) {
                $answer = Read-Host "Existing WPM tunnels found. Back up configs and remove tunnels? (y/N)"
                if ($answer.Trim() -notin @("y", "yes")) { return $false }
            }
        }

        # Back up the whole tree, including WARP account files and inactive profiles.
        $hasData = Test-Path -LiteralPath $dir -ErrorAction Stop
        if ($hasData -and -not (Backup-Configs -SourcePath $dir -BackupDir (Join-Path $BackupRoot $Manager))) {
            return $false
        }
        if ($Manager -eq 'wgm') {
            if (-not (Remove-WgmTunnelServices -ConfigsDir (Join-Path $dir 'configs'))) { return $false }
        } else {
            foreach ($service in $services) {
                if (-not (Remove-WpmService -ServiceName $service.Name)) { return $false }
            }
        }
        if ($hasData) {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
            Write-Host "Removed local $Manager data" -ForegroundColor Green
        }
        return $true
    } catch {
        Write-Warning "Could not finish $Manager cleanup: $_"
        return $false
    }
}

function Remove-GitGetData {
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$BackupRoot,
        [switch]$KeepWireproxy
    )

    $dir = Join-Path $env:LOCALAPPDATA 'windows-config-files\gitget'
    $config = Join-Path $dir 'config.json'
    try {
        if (-not (Test-Path -LiteralPath $dir -ErrorAction Stop)) { return }
        if (-not (Backup-Configs -SourcePath $config -BackupDir (Join-Path $BackupRoot 'gitget'))) { return }
        if ($KeepWireproxy) {
            Write-Warning "Skipping GitGet removal to keep Wireproxy available for WPM."
            return
        }
        $answer = Read-Host "Remove gitget-managed apps and their config? (y/N)"
        if ($answer.Trim() -notin @("y", "yes")) { return }

        $before = Get-Content -LiteralPath $config -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        if ($before.apps -isnot [Collections.IDictionary]) { throw "Invalid GitGet config." }
        if (-not (Test-Path -LiteralPath $Tool -PathType Leaf -ErrorAction Stop)) { throw "GitGet tool missing." }
        & $Tool rm -All
        if (-not $?) { throw "GitGet removal failed." }
        $after = Get-Content -LiteralPath $config -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        if ($after.apps -isnot [Collections.IDictionary] -or $after.apps.psbase.Count) {
            throw "GitGet did not finish removing tracked apps."
        }

        # Keep tracking until the last cleanup step. Leave user backups alone.
        foreach ($name in 'apps', 'bin', 'cache', 'downloads') {
            $path = Join-Path $dir $name
            if (Test-Path -LiteralPath $path -ErrorAction Stop) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
            }
        }
        Remove-Item -LiteralPath $config -Force -ErrorAction Stop
        if (-not (Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)) {
            Remove-Item -LiteralPath $dir -ErrorAction Stop
        }
    } catch {
        Write-Warning "GitGet cleanup incomplete: $_"
    }
}
