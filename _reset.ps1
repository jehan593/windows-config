# ==============================================================================
# 1. SELF-ELEVATION BLOCK
# ==============================================================================
param([switch]$ElevatedReset)
$ConfigPath = $PSScriptRoot

. "$ConfigPath\helpers\elevate.ps1"

try
{
    Assert-Elevated -ScriptPath $PSCommandPath -Title "Reset" -Arguments @('-ElevatedReset')
}
catch
{
    Write-Host "Elevation failed or was cancelled; reset stopped." -ForegroundColor Yellow
    exit 1
}

. "$ConfigPath\helpers\backup-wg-configs.ps1"
. "$ConfigPath\helpers\reset-tools.ps1"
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
$script:resetFailures = [Collections.Generic.List[string]]::new()
Clear-Host
Write-Host ""
Write-Host " ┌──────────────────────────────────────────┐" -ForegroundColor Red
Write-Host " │           WINDOWS CONFIG RESET           │" -ForegroundColor Red
Write-Host " ├──────────────────────────────────────────┤" -ForegroundColor Red
Write-Host " │   Restore settings and remove links      │" -ForegroundColor Yellow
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
. "$ConfigPath\helpers\dotfiles.ps1"

Invoke-ResetStep 'Dotfile inventory' {
    $source = Join-Path $ConfigPath 'home'
    foreach ($item in Get-ChildItem -LiteralPath $source -Recurse -File) {
        $relative = [IO.Path]::GetRelativePath($source, $item.FullName)
        Invoke-ResetStep "Link $relative" {
            Remove-Symlink -Path (Join-Path $HOME $relative) -Target $item.FullName
        }
    }
}

function Show-ConfigRestore($Result) {
    if ($Result.Error) { throw $Result.Error }
    switch ($Result.Status) {
        'Restored' { Write-Host "Restored original: $($Result.Path)" -ForegroundColor Green }
        'Merged'   { Write-Host "Restored managed settings and kept later edits: $($Result.Path)" -ForegroundColor Green }
        'Edited'   { Write-Warning "Kept changed or missing file and any backups: $($Result.Path)" }
        'Skipped'  { Write-Host "Nothing to restore: $($Result.Path)" -ForegroundColor Gray }
        default    { throw 'Unexpected settings restore result' }
    }
}

Write-Host '> Restoring config merges' -ForegroundColor Blue
Invoke-ResetStep 'Application settings' {
    foreach ($result in Restore-Settings) {
        Invoke-ResetStep $result.Name { Show-ConfigRestore $result }
    }
}
Invoke-ResetStep 'T3 Code theme' { Show-ConfigRestore (Restore-T3Theme) }

function Restore-RegistryValues([string]$RegPath, [array]$Values) {
    foreach ($entry in $Values) {
        Invoke-ResetStep "$RegPath\$($entry.name)" {
            $status = Set-TrackedRegistryValue $RegPath $entry.name -Reset
            if ($status -eq 'Restored') { Write-Host "Restored $RegPath\$($entry.name)" -ForegroundColor Green }
            if ($status -eq 'Edited') { Write-Host "Kept later change to $RegPath\$($entry.name)" -ForegroundColor Gray }
        }
    }
}

Write-Host '> Restoring saved registry preferences. Untracked values are left alone.' -ForegroundColor Blue
Invoke-ResetStep 'Registry manifest' {
    $registryData = Get-Content -LiteralPath "$ConfigPath\registry\registry.json" -Raw | ConvertFrom-Json
    foreach ($hive in 'HKLM','HKCU') {
        if (!$registryData.$hive) { throw "Missing $hive registry entries" }
        foreach ($group in $registryData.$hive) {
            Restore-RegistryValues "$($hive):\$($group.path)" $group.values
        }
    }
}
Restore-RegistryValues 'Registry::HKEY_USERS\S-1-5-20\Software\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Settings' @(
    @{ name = 'DownloadMode' }
)
Restore-RegistryValues 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' @(
    @{ name = 'PromptOnSecureDesktop' }
    @{ name = 'ConsentPromptBehaviorAdmin' }
)
Invoke-ResetStep 'Start shortcut' { $null = Set-StartSettingsShortcut -Reset }
Invoke-ResetStep 'Notification icons' { Set-NotificationIconPreferences -Reset }
Invoke-ResetStep 'Microsoft Store preferences' {
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ConfigPath\helpers\set-store-settings.ps1" -Reset
    if ($LASTEXITCODE -notin 0, 3) { throw "Store helper exited with $LASTEXITCODE" }
}

# ==============================================================================
# 4. ASSETS AND CLONED REPOSITORIES
# ==============================================================================
$configScriptsDir = "$env:LOCALAPPDATA\windows-config-files"
Write-Host '> Martian Mono fonts' -ForegroundColor Blue
Invoke-ResetStep 'Martian Mono fonts' {
    Remove-ManagedFonts "$env:WINDIR\Fonts" 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts' "$configScriptsDir\martianmono.version"
}

Write-Host '> Windows Terminal' -ForegroundColor Blue
Invoke-ResetStep 'Terminal settings' {
    $settingsPath = "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
    Write-Host "Terminal settings: $(Restore-TerminalFile $settingsPath -Settings)"
}
Invoke-ResetStep 'Nord fragment' {
    $fragmentPath = "$env:LOCALAPPDATA\Microsoft\Windows Terminal\Fragments\nord\nord.json"
    Write-Host "Nord fragment: $(Restore-TerminalFile $fragmentPath)"
}

Write-Host '> Checking cloned repositories' -ForegroundColor Blue
Invoke-ResetStep 'Repository list' {
    foreach ($entry in Get-RepoList) {
        Invoke-ResetStep "Repository $entry" { Remove-SetupRepo (Get-RepoEntry $entry) }
    }
}

# ==============================================================================
# 5. TUNNELS AND GITGET
# ==============================================================================
$backupRoot = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "windows-config-backup"
Write-Host '> WireGuard Manager' -ForegroundColor Blue
Invoke-ResetStep 'WGM' {
    if (!(Remove-TunnelManager wgm $configScriptsDir $backupRoot)) { throw 'Cleanup incomplete. Kept local data.' }
}
Write-Host '> Wireproxy Manager' -ForegroundColor Blue
$wpmRemoved = Invoke-ResetStep 'WPM' {
    $removed = Remove-TunnelManager wpm $configScriptsDir $backupRoot
    if ($false -eq $removed) { throw 'Cleanup incomplete. Kept local data.' }
    $removed
}
if (!$wpmRemoved) {
    Write-Host 'Leaving WPM data and Wireproxy in place.' -ForegroundColor Yellow
} else {
    $wireproxyBinDir = "$configScriptsDir\bin"
    Invoke-ResetStep 'Legacy Wireproxy files' {
        Remove-ResetFile "$wireproxyBinDir\wireproxy.exe"
        Remove-ResetFile "$wireproxyBinDir\wireproxy.version"
        if ((Test-Path -LiteralPath $wireproxyBinDir) -and !(Get-ChildItem -LiteralPath $wireproxyBinDir -Force)) {
            [IO.Directory]::Delete($wireproxyBinDir)
        }
    }
    Invoke-ResetStep 'Legacy Wireproxy PATH' {
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $parts = $userPath -split ';'
        if ($wireproxyBinDir -in $parts) {
            [Environment]::SetEnvironmentVariable('Path', (($parts -ne $wireproxyBinDir) -join ';'), 'User')
        }
    }
}

Write-Host '> GitGet tools' -ForegroundColor Blue
Invoke-ResetStep 'GitGet' {
    $removed = Remove-GitGetData -Tool "$ConfigPath\tools\gitget.ps1" -BackupRoot $backupRoot -KeepWireproxy:(!$wpmRemoved)
    if ($false -eq $removed) { throw 'Backup or removal failed. Kept remaining data for retry.' }
}

# ==============================================================================
# 6. INIT CACHES AND ENVIRONMENT
# ==============================================================================
Write-Host '> Clearing init caches' -ForegroundColor Blue
foreach ($cache in 'ps-cache\starship_init.ps1','ps-cache\zoxide_init.ps1','ps-cache\betterfox_user.js',
    'ps-cache\betterfox_etag.txt','winget_search_cache.txt') {
    Invoke-ResetStep "Cache $cache" { Remove-ResetFile (Join-Path $configScriptsDir $cache) }
}
Invoke-ResetStep 'Empty configuration directory' {
    if ((Test-Path -LiteralPath $configScriptsDir) -and !(Get-ChildItem -LiteralPath $configScriptsDir -Force)) {
        [IO.Directory]::Delete($configScriptsDir)
    }
}
Restore-RegistryValues 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' @(
    @{ name = 'WINDOWS_CONFIG_PATH' }
)

if ($script:resetFailures.Count) {
    Write-Host ">>> RESET INCOMPLETE ($($script:resetFailures.Count) failed) <<<" -ForegroundColor Red
    foreach ($failure in $script:resetFailures) { Write-Host "  - $failure" -ForegroundColor Red }
} else { Write-Host '>>> RESET FINISHED <<<' -ForegroundColor Green }
Write-Host "Note: Uninstall these manually if you no longer use them:" -ForegroundColor Yellow
foreach ($app in (Get-WingetApps)) { Write-Host "  • $app" -ForegroundColor Yellow }
foreach ($module in (Get-PsModules)) { Write-Host "  • $module (PowerShell module)" -ForegroundColor Yellow }
Write-Host "  • PowerShell 7" -ForegroundColor Yellow
Write-Host ""
Write-Host "Restart Explorer or sign out and sign back in to apply some registry tweaks." -ForegroundColor Gray
Write-Host ""
# The launcher exits on elevation handoff. Keep that new window open for errors too.
if ($ElevatedReset -or !$script:resetFailures.Count) { Pause }
if ($script:resetFailures.Count) { exit 1 }
exit 0
