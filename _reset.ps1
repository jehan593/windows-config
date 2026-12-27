# ==============================================================================
# 1. SELF-ELEVATION BLOCK
# ==============================================================================
$ConfigPath = $env:WINDOWS_CONFIG_PATH
if (-not $ConfigPath) { $ConfigPath = $PSScriptRoot }

. "$ConfigPath\helpers\elevate.ps1"

try
{
    Assert-Elevated -ScriptPath $PSCommandPath -Title "Reset"
}
catch
{
    Write-Host "Elevation failed or was cancelled; reset stopped." -ForegroundColor Yellow
    exit 1
}

. "$ConfigPath\helpers\backup-wg-configs.ps1"
. "$ConfigPath\helpers\packages.ps1"
. "$ConfigPath\helpers\font-install.ps1"
. "$ConfigPath\helpers\wgm-helper.ps1"
. "$ConfigPath\helpers\wpm-helper.ps1"
. "$ConfigPath\helpers\registry-value.ps1"
. "$ConfigPath\helpers\config-merge.ps1"
. "$ConfigPath\helpers\repo-list.ps1"

# ==============================================================================
# 2. PRE-FLIGHT (CONFIRMATION BANNERS)
# ==============================================================================
Clear-Host
Write-Host ""
Write-Host " ┌──────────────────────────────────────────┐" -ForegroundColor Red
Write-Host " │           WINDOWS CONFIG RESET           │" -ForegroundColor Red
Write-Host " ├──────────────────────────────────────────┤" -ForegroundColor Red
Write-Host " │   This will UNDO everything setup did!   │" -ForegroundColor Yellow
Write-Host " └──────────────────────────────────────────┘" -ForegroundColor Red
Write-Host ""

$response = Read-Host "Are you sure you want to completely reset? (y/N)"
if ($response.Trim().ToLower() -notin @("y", "yes"))
{
    Write-Host "Aborted by user." -ForegroundColor Yellow
    exit
}

Write-Host "`nStarting Reset..." -ForegroundColor Gray

# ==============================================================================
# 3. DOTFILES & CONFIG LINKING UNLINK
# ==============================================================================
function Remove-Symlink {
    param([string]$Path)

    $item = Get-Item $Path -Force -ErrorAction SilentlyContinue
    if ($item.LinkType -ne "SymbolicLink") { Write-Host "Skipped (Not a symbolic link): $Path" -ForegroundColor Yellow; return }
    $isOurLink = $item.Target -like "*$ConfigPath*"
    $backupPath = "$Path.bak"
    try {
        Remove-Item $item.FullName -Force -ErrorAction Stop
        Write-Host "Unlinked: $Path" -ForegroundColor Green
    }
    catch {
        Write-Host "Failed to remove link: $Path. Error: $_" -ForegroundColor Red
        return
    }
    if ($isOurLink -and (Test-Path $backupPath)) {
        try {
            Rename-Item -Path $backupPath -NewName $item.Name -Force -ErrorAction Stop
            Write-Host "Restored original: $($item.Name)" -ForegroundColor Green
        }
        catch {
            Write-Host "Failed to restore backup from $backupPath. Error: $_" -ForegroundColor Red
        }
    }
}

$HomeSourceRoot = Join-Path $ConfigPath "home"

Write-Host "`n> Removing Links to Home Directory..." -ForegroundColor Blue
foreach ($item in (Get-ChildItem -Path $HomeSourceRoot -Recurse -File)) {
    $relativePath = $item.FullName.Substring($HomeSourceRoot.Length + 1)
    $destPath = Join-Path $HOME $relativePath
    Remove-Symlink $destPath
}

Write-Host "`n> Restoring Config Merges..." -ForegroundColor Blue
foreach ($result in (Restore-Settings)) {
    if ($result.Error) { Write-Host "Failed to restore $($result.Name): $($result.Error)" -ForegroundColor Red }
    elseif ($result.Restored) { Write-Host "Restored original: $($result.Path)" -ForegroundColor Green }
    else { Write-Host "No backup, left as is: $($result.Path)" -ForegroundColor Gray }
}

$t3ThemeResult = Restore-T3Theme
if ($t3ThemeResult.Error) { Write-Host "Failed to restore $($t3ThemeResult.Name): $($t3ThemeResult.Error)" -ForegroundColor Red }
elseif ($t3ThemeResult.Restored) { Write-Host "Restored $($t3ThemeResult.Name): $($t3ThemeResult.Path)" -ForegroundColor Green }
else { Write-Host "No theme backup, left as is: $($t3ThemeResult.Path)" -ForegroundColor Gray }

function Remove-RegistryValues {
    param([array]$Values, [string]$RegPath, [string]$StopAt)

    if (-not (Test-Path $RegPath)) {
        Write-Host "Registry key not found: $(Split-Path $RegPath -Leaf) (Skipped)" -ForegroundColor Gray
        return
    }

    try {
        foreach ($entry in $Values) {
            $isDefaultValue = $entry.name -eq '(Default)'

            # No "default" field -> delete. "default" present -> restore it instead.
            if ($null -ne $entry.default) {
                $propType, $propValue = ConvertTo-RegistryTypedValue -Type $entry.type -RawValue $entry.default -EntryName $entry.name

                if ($isDefaultValue) {
                    Set-Item -Path $RegPath -Value $propValue | Out-Null
                } else {
                    New-ItemProperty -Path $RegPath -Name $entry.name -Value $propValue -PropertyType $propType -Force | Out-Null
                }
                Write-Host "Restored default value: $($entry.name)" -ForegroundColor Gray
            }
            elseif ($isDefaultValue) {
                # reg.exe /ve is the only way to delete a key's default value.
                $regExePath = $RegPath -replace '^([A-Z]+):\\', '$1\'
                reg.exe delete $regExePath /ve /f 2>$null | Out-Null
            }
            else {
                Remove-ItemProperty -Path $RegPath -Name $entry.name -Force -ErrorAction SilentlyContinue
            }
        }
        Write-Host "Reverted managed values at: $RegPath" -ForegroundColor Green

        # Only remove keys we created - never touch pre-existing content.
        $current = $RegPath
        while ($current -and $current -ne $StopAt -and (Test-Path $current)) {
            $item = Get-Item -Path $current
            if ($item.ValueCount -gt 0 -or $item.SubKeyCount -gt 0) { break }

            Remove-Item -Path $current -Force
            Write-Host "Removed now-empty key: $(Split-Path $current -Leaf)" -ForegroundColor Gray
            $current = Split-Path $current -Parent
        }
    }
    catch {
        Write-Host "Error clearing registry values for $(Split-Path $RegPath -Leaf): $_" -ForegroundColor Red
    }
}

$RegistryFile = Join-Path $ConfigPath "registry\registry.json"
$RegistryData = Get-Content $RegistryFile -Raw | ConvertFrom-Json
$RegistryHives = @('HKLM', 'HKCU')

Write-Host "`n> Removing/Resetting Registry Values" -ForegroundColor Blue

foreach ($hive in $RegistryHives) {
    $entries = $RegistryData.$hive
    if (-not $entries) { continue }

    $hiveStopAt = "${hive}:\"
    # Deepest keys first so children are cleared before parents.
    $sortedEntries = $entries | Sort-Object { ($_.path -split '\\').Count } -Descending

    foreach ($entry in $sortedEntries) {
        $regPath = "${hive}:\$($entry.path)"
        Remove-RegistryValues -Values $entry.values -RegPath $regPath -StopAt $hiveStopAt
        Write-Host ""
    }
}

foreach ($keyboard in 'Registry::HKEY_USERS\.DEFAULT\Control Panel\Keyboard', 'HKCU:\Control Panel\Keyboard') {
    New-ItemProperty -Path $keyboard -Name InitialKeyboardIndicators -PropertyType String -Value '0' -Force | Out-Null
}

Remove-ItemProperty -Path 'Registry::HKEY_USERS\S-1-5-20\Software\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Settings' -Name DownloadMode -ErrorAction SilentlyContinue

Set-SettingsHomeVisibility -Reset
& "$ConfigPath\helpers\scheduled-tasks.ps1" -Reset
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ConfigPath\helpers\set-store-settings.ps1" -Reset

# Restore the default Windows UAC notification level.
$uacKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
Set-ItemProperty -Path $uacKey -Name PromptOnSecureDesktop -Type DWord -Value 1
Set-ItemProperty -Path $uacKey -Name ConsentPromptBehaviorAdmin -Type DWord -Value 5

# ==============================================================================
# 4. ASSETS & THEMING ROLLBACK
# ==============================================================================
Write-Host "`n> Martian Mono Font " -ForegroundColor Blue

$windowsFontDir = "$env:WINDIR\Fonts"
$fontsRegPath   = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"

foreach ($font in Get-ChildItem -Path $windowsFontDir -Filter "MartianMono*" -ErrorAction SilentlyContinue) {
    try {
        $regName = Get-FontRegistryName $font.Name
        
        Remove-ItemProperty -Path $fontsRegPath -Name $regName -ErrorAction SilentlyContinue
        Remove-Item $font.FullName -Force -ErrorAction Stop
        Write-Host "Removed: $($font.Name)" -ForegroundColor Gray
    }
    catch {
        Write-Host "Failed to remove: $($font.Name)" -ForegroundColor Yellow
    }
}

Remove-Item "$env:LOCALAPPDATA\windows-config-files\martianmono.version" -Force -ErrorAction SilentlyContinue

Write-Host "`n>Windows Terminal Nord Theme" -ForegroundColor Blue
$wtFragmentPath = "$env:LOCALAPPDATA\Microsoft\Windows Terminal\Fragments\nord"

if (Test-Path $wtFragmentPath)
{
    try {
        Remove-Item $wtFragmentPath -Recurse -Force -ErrorAction Stop
        Write-Host "Removed Nord theme fragment folder" -ForegroundColor Green
    }
    catch {
        Write-Host "Failed to remove Nord theme fragment folder: $($_.Exception.Message)" -ForegroundColor Red
    }
}
else
{
    Write-Host "Nord theme fragment not found (Skipped)" -ForegroundColor Gray
}

Write-Host "`n> Removing Cloned Repos" -ForegroundColor Blue

foreach ($entry in (Get-RepoList)) {
    $repo = Get-RepoEntry $entry
    $repoPath = $repo.Path

    if (-not (Test-Path $repoPath)) {
        Write-Host "$($repo.Name) not found, skipping." -ForegroundColor Yellow
        continue
    }

    $confirm = Read-Host "Remove $($repo.Name) ($($repo.DisplayPath))? (y/N)"
    if ($confirm.Trim().ToLower() -in @("y", "yes")) {
        try {
            Remove-Item $repoPath -Recurse -Force -ErrorAction Stop
            Write-Host "Removed $($repo.Name)." -ForegroundColor Green
        }
        catch {
            Write-Host "Failed to remove $($repo.Name): $($_.Exception.Message)" -ForegroundColor Red
        }
    } else {
        Write-Host "Skipping removal of $($repo.Name)." -ForegroundColor Yellow
    }
}

# ==============================================================================
# 5. WIREGUARD MANAGER ROLLBACK
# ==============================================================================
Write-Host "`n> WireGuard Manager Rollback" -ForegroundColor Blue

$wgmConfDir = "$env:LOCALAPPDATA\windows-config-files\wgm\configs"
$wgmDir     = "$env:LOCALAPPDATA\windows-config-files\wgm"
$wgmBackup  = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "windows-config-backup\wgm"

$wgmCleanupOk = Remove-WgmTunnelServices -ConfigsDir $wgmConfDir

$wgmConfFiles = if (Test-Path $wgmConfDir) { Get-ChildItem -Path $wgmConfDir -Filter "*.conf" -File -ErrorAction SilentlyContinue } else { $null }
if ($wgmConfFiles) {
    Write-Host "Found configuration files. Creating backup..." -ForegroundColor Gray
    if (Backup-Configs -SourcePath $wgmConfDir -BackupDir $wgmBackup) {
        Write-Host "Configurations backed up safely to: Documents\windows-config-backup\wgm" -ForegroundColor Green
    } else {
        Write-Host "Warning: Failed to backup configs." -ForegroundColor Red
    }
} else {
    Write-Host "No WireGuard profile configs to back up (Skipped)" -ForegroundColor Gray
}

if (-not $wgmCleanupOk) {
    Write-Warning "Keeping local WGM data because service cleanup failed."
} elseif (Test-Path $wgmDir) {
    try {
        Remove-Item $wgmDir -Recurse -Force -ErrorAction Stop
        Write-Host "Removed local WGM data" -ForegroundColor Green
    }
    catch {
        Write-Host "Failed to purge local WGM data: $($_.Exception.Message)" -ForegroundColor Red
    }
} else {
    Write-Host "WGM directory not found (Skipped)" -ForegroundColor Gray
}

# ==============================================================================
# 6. WIREPROXY MANAGER ROLLBACK
# ==============================================================================
Write-Host "`n>Wireproxy Manager Rollback" -ForegroundColor Blue

$configScriptsDir = "$env:LOCALAPPDATA\windows-config-files"
$wpmDir           = "$configScriptsDir\wpm"
$wpmConf          = "$wpmDir\configs"
$backupDir        = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "windows-config-backup\wpm"

$services = Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*-wpm" }
$skipWpmCleanup = $false

if ($services) {
    $ans = Read-Host "Existing WPM tunnels found. Remove tunnels and backup configs? (y/N)"
    if ($ans.Trim().ToLower() -notin @("y", "yes")) {
        Write-Host "Wireproxy service removal skipped by user" -ForegroundColor Yellow
        $skipWpmCleanup = $true
    }
    else {
        $wpmConfFiles = if (Test-Path $wpmConf) { Get-ChildItem -Path $wpmConf -Filter "*.conf" -File -ErrorAction SilentlyContinue } else { $null }
        if ($wpmConfFiles) {
            Write-Host "Backing up Wireproxy configuration files..." -ForegroundColor Gray
            if (Backup-Configs -SourcePath $wpmConf -BackupDir $backupDir) {
                Write-Host "WPM configurations backed up safely to: Documents\windows-config-backup\wpm" -ForegroundColor Green
            }
            else {
                Write-Host "Failed to back up WPM configs" -ForegroundColor Red
            }
        } else {
            Write-Host "No Wireproxy configs to back up (Skipped)" -ForegroundColor Gray
        }

        foreach ($svc in $services) {
            if (Remove-WpmService -ServiceName $svc.Name) { Write-Host "Removed service: $($svc.Name)" -ForegroundColor Green }
            else { Write-Host "Failed to remove service: $($svc.Name)" -ForegroundColor Red }
        }
    }
}

if ($skipWpmCleanup) {
    Write-Host "Leaving WPM directory and binary in place (active service was not removed)" -ForegroundColor Yellow
}
else {
    if (Test-Path $wpmDir) {
        try {
            Remove-Item $wpmDir -Recurse -Force -ErrorAction Stop
            Write-Host "Removed WPM application directory data" -ForegroundColor Green
        }
        catch {
            Write-Host "Failed to remove WPM application directory data: $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    $wireproxyBinDir = "$env:LOCALAPPDATA\windows-config-files\bin"
    # Legacy wireproxy install location (pre-gitget). Removed on every reset.
    $wireproxyExe    = Join-Path $wireproxyBinDir "wireproxy.exe"
    if (Test-Path $wireproxyExe) {
        try {
            Remove-Item $wireproxyExe -Force -ErrorAction Stop
            Write-Host "Deleted legacy wireproxy binary from: $wireproxyExe" -ForegroundColor Green
        }
        catch {
            Write-Host "Failed to delete wireproxy binary. File might be locked." -ForegroundColor Red
        }
    }

    Remove-Item "$wireproxyBinDir\wireproxy.version" -Force -ErrorAction SilentlyContinue

    if ((Test-Path $wireproxyBinDir) -and -not (Get-ChildItem $wireproxyBinDir -Force -ErrorAction SilentlyContinue)) {
        Remove-Item $wireproxyBinDir -Force -ErrorAction SilentlyContinue
    }

    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if ($userPath -like "*$wireproxyBinDir*") {
        $newPath = ($userPath -split ';' | Where-Object { $_ -and $_ -ne $wireproxyBinDir }) -join ';'
        [Environment]::SetEnvironmentVariable("Path", $newPath, "User")
        Write-Host "Removed wireproxy bin directory from User PATH" -ForegroundColor Green
    }

    if ((Test-Path $configScriptsDir) -and -not (Get-ChildItem $configScriptsDir -Force)) {
        Remove-Item $configScriptsDir -Force -ErrorAction SilentlyContinue
        Write-Host "Cleaned empty root config directory" -ForegroundColor Gray
    }
}

# ==============================================================================
# 6b. GITGET CONFIG BACKUP
# ==============================================================================
$gitgetConf = "$env:LOCALAPPDATA\windows-config-files\gitget\config.json"
if (Test-Path $gitgetConf) {
    $gitgetBackupDir = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "windows-config-backup\gitget"
    New-Item -ItemType Directory -Force -Path $gitgetBackupDir | Out-Null
    $gitgetBackup = Join-Path $gitgetBackupDir "config.json"
    try {
        Copy-Item -LiteralPath $gitgetConf -Destination $gitgetBackup -Force -ErrorAction Stop
        Write-Host "GitGet config backed up to: Documents\windows-config-backup\gitget\config.json" -ForegroundColor Green
    }
    catch {
        Write-Host "Failed to back up GitGet config: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# ==============================================================================
# 6c. GITGET-MANAGED APPS PURGE
# ==============================================================================
Write-Host "`n>Gitget Tools" -ForegroundColor Blue

# gitget cleans up after itself: it knows which payload dirs it put on the
# PATH and which files it owns. Reset only asks it to remove everything.
$ans = Read-Host "Remove gitget-managed apps and their config? (y/N)"
if ($ans.Trim().ToLower() -notin @("y", "yes")) {
    Write-Host "gitget removal skipped by user" -ForegroundColor Yellow
}
else {
    $gitgetTool = "$ConfigPath\tools\gitget.ps1"
    if (Test-Path $gitgetTool) {
        & $gitgetTool rm -All
    }
    else {
        Write-Host "gitget tool not found - removing its data directory only" -ForegroundColor Yellow
    }

    # Remove gitget tracking config now that payloads are gone.
    Remove-Item "$env:LOCALAPPDATA\windows-config-files\gitget" -Recurse -Force -ErrorAction SilentlyContinue
}

# ==============================================================================
# 7. INIT CACHES CLEANUP
# ==============================================================================
Write-Host "`n> Clearing Init Caches" -ForegroundColor Blue

$cacheFiles = @(
    "$env:LOCALAPPDATA\windows-config-files\ps-cache\starship_init.ps1",
    "$env:LOCALAPPDATA\windows-config-files\ps-cache\zoxide_init.ps1",
    "$env:LOCALAPPDATA\windows-config-files\ps-cache\betterfox_user.js",
    "$env:LOCALAPPDATA\windows-config-files\ps-cache\betterfox_etag.txt",
    "$env:LOCALAPPDATA\windows-config-files\winget_search_cache.txt"
)

foreach ($cache in $cacheFiles) {
    if (Test-Path $cache) {
        try {
            Remove-Item $cache -Force -ErrorAction Stop
            Write-Host "Cleared: $(Split-Path $cache -Leaf)" -ForegroundColor Green
        }
        catch {
            Write-Host "Failed to clear: $(Split-Path $cache -Leaf)" -ForegroundColor Red
        }
    }else{
        Write-Host "Not found: $(Split-Path $cache -Leaf)" -ForegroundColor Gray
    }
}

# ==============================================================================
# 8. GLOBAL ENVIRONMENT VARIABLES CLEANUP
# ==============================================================================
Write-Host "`n>Global Environment Variables" -ForegroundColor Blue

try
{
    $machineVar = [System.Environment]::GetEnvironmentVariable("WINDOWS_CONFIG_PATH", [System.EnvironmentVariableTarget]::Machine)
    
    if ($machineVar)
    {
        [System.Environment]::SetEnvironmentVariable("WINDOWS_CONFIG_PATH", $null, [System.EnvironmentVariableTarget]::Machine)
        Write-Host "Removed WINDOWS_CONFIG_PATH from Machine registry scope" -ForegroundColor Green
    }
    else
    {
        Write-Host "WINDOWS_CONFIG_PATH not found in Machine registry scope (Skipped)" -ForegroundColor Gray
    }
}
catch
{
    Write-Host "Failed to remove environment variable: $_" -ForegroundColor Red
}

# ==============================================================================
# 9. WINDOWS TERMINAL CONFIGURATION RESET
# ==============================================================================
Write-Host "`n>Windows Terminal Configuration" -ForegroundColor Blue

$wtSettingsPath = "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
$fallbackPs5Guid = "{61c54bbd-c2c6-5271-96e7-009a87ff44bf}"

if (-not (Test-Path $wtSettingsPath))
{
    Write-Host "Windows Terminal settings footprint not found (Skipped)" -ForegroundColor Gray
}
else
{
    try
    {
        $settings = Get-Content $wtSettingsPath -Raw | ConvertFrom-Json
        
        $settings.profiles | Add-Member -NotePropertyName "defaults" -NotePropertyValue ([PSCustomObject]@{}) -Force
        Write-Host "Cleared customized terminal profile theme/font defaults" -ForegroundColor Green

        $profileList = if ($settings.profiles.list) { @($settings.profiles.list) } else { @() }
        $nativePs5Profile = $profileList | Where-Object { $_.name -like "*Windows PowerShell*" } | Select-Object -First 1
        
        $restoreGuid = if ($nativePs5Profile.guid) { $nativePs5Profile.guid } else { $fallbackPs5Guid }
        
        $settings | Add-Member -NotePropertyName "defaultProfile" -NotePropertyValue $restoreGuid -Force
        Write-Host "Restored terminal default profile launcher target" -ForegroundColor Green

        $settings | ConvertTo-Json -Depth 20 | Set-Content $wtSettingsPath -Encoding UTF8
        Write-Host "Saved reverted terminal JSON settings" -ForegroundColor Green
    }
    catch
    {
        Write-Host "Failed to modify Windows Terminal configuration file: $_" -ForegroundColor Red
    }
}

# ==============================================================================
# 10. RESET COMPLETE
# ==============================================================================
Write-Host "`n>>> RESET COMPLETE <<<`n" -ForegroundColor Green
Write-Host "Note: Uninstall these manually if you no longer use them:" -ForegroundColor Yellow
foreach ($app in (Get-WingetApps)) { Write-Host "  • $app" -ForegroundColor Yellow }
foreach ($module in (Get-PsModules)) { Write-Host "  • $module (PowerShell module)" -ForegroundColor Yellow }
Write-Host "  • PowerShell 7" -ForegroundColor Yellow
Write-Host ""
Write-Host "Restart Explorer or sign out and sign back in to apply some registry tweaks." -ForegroundColor Gray
Write-Host ""
Pause
