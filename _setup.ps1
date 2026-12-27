# ==============================================================================
# 1. WINGET PACKAGES & SELF-ELEVATION
# ==============================================================================
param(
    [switch]$WingetDone
)

$ConfigPath = $PSScriptRoot

. "$ConfigPath\helpers\elevate.ps1"
. "$ConfigPath\helpers\packages.ps1"

# Run the winget phase before setup elevates. Packages can install per-user,
# while winget can request elevation itself when an individual machine-scope
# installer needs it. The rest of setup then runs elevated for registry,
# services, and symlink operations.
#
# A launch that starts elevated still runs the phase (winget cannot install
# user-scope packages from an admin context). The relaunch passes -WingetDone
# because 'wt new-tab' hands the tab to the running Terminal instance and so
# does not carry this process's environment.
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)

if (-not $WingetDone)
{
    Write-Host "`n>Winget Packages" -ForegroundColor Blue
    if ($isAdmin)
    {
        Write-Host "Running elevated: user-scope packages may fail. Run setup.bat without 'Run as administrator'." -ForegroundColor Yellow
    }

    # One 'winget export' instead of a 'winget list' spawn per app. If export
    # fails, fall back to checking each package individually.
    $exportFile = Join-Path $env:TEMP "winget_setup_export.json"
    $installedIds = $null
    try
    {
        winget export -o $exportFile -s winget --accept-source-agreements --disable-interactivity --nowarn 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0 -and (Test-Path $exportFile)) {
            $packages = @((Get-Content $exportFile -Raw | ConvertFrom-Json).Sources.Packages)
            if ($packages.Count -gt 0) { $installedIds = @($packages | ForEach-Object { $_.PackageIdentifier }) }
        }
    }
    catch { $installedIds = $null }
    Remove-Item $exportFile -Force -ErrorAction SilentlyContinue

    foreach ($app in (Get-WingetApps))
    {
        Write-Host "`n--- $app ---" -ForegroundColor DarkGray
        if ($installedIds) {
            $installed = $app -in $installedIds
        } else {
            $installed = winget list --id $app --source winget --exact 2>$null | Select-String -Pattern $app
        }

        if ($installed) {
            Write-Host "Already installed: $app" -ForegroundColor Green
        } else {
            winget install --id $app --exact --source winget --silent --accept-package-agreements --accept-source-agreements
            if ($LASTEXITCODE -eq 0) {
                Write-Host "Installed: $app" -ForegroundColor Green
            } else {
                Write-Host "Failed to install $app (winget exit code $LASTEXITCODE)" -ForegroundColor Red
            }
        }
    }
}

if (-not $isAdmin)
{
    Write-Host "`nContinuing setup in an elevated window..." -ForegroundColor Gray
}

try
{
    Assert-Elevated -ScriptPath $PSCommandPath -Title "Setup" -Arguments @("-WingetDone")
}
catch
{
    Write-Host "Elevation failed or was cancelled; setup stopped." -ForegroundColor Yellow
    exit 1
}

# ==============================================================================
# 2. PRE-FLIGHT
# ==============================================================================
Clear-Host
Write-Host ""
Write-Host " ┌──────────────────────────────────────────┐" -ForegroundColor Cyan
Write-Host " │           WINDOWS CONFIG SETUP           │" -ForegroundColor Cyan
Write-Host " └──────────────────────────────────────────┘" -ForegroundColor Cyan
Write-Host ""

# ==============================================================================
# 3. PACKAGE MANAGERS & CORE TOOLS
# ==============================================================================
. "$ConfigPath\helpers\registry-value.ps1"
. "$ConfigPath\helpers\config-merge.ps1"
. "$ConfigPath\helpers\font-install.ps1"
. "$ConfigPath\helpers\repo-list.ps1"

Write-Host "`n>Windows Optional Features" -ForegroundColor Blue
$removeCapabilities = @(
    'Microsoft.Wallpapers.Extended'
    'Hello.Face'
    'Browser.InternetExplorer'
    'MathRecognizer'
    'Microsoft.Windows.Notepad.System'
    'App.StepsRecorder'
    'Media.WindowsMediaPlayer'
    'Microsoft.Windows.PowerShell.ISE'
)
$dism = "$env:SystemRoot\System32\dism.exe"
Write-Host "Checking installed Windows capabilities..." -ForegroundColor Gray
$inventory = & $dism /English /Online /Get-Capabilities
if ($LASTEXITCODE -ne 0 -or -not ($inventory -match '^Capability Identity : ')) {
    Write-Warning "DISM could not list capabilities (exit $LASTEXITCODE). See $env:SystemRoot\Logs\DISM\dism.log"
}
else {
    $found = $false
    $name = $null
    foreach ($line in $inventory) {
        if ($line -match '^Capability Identity : (\S+)') { $name = $Matches[1] }
        if (!$name -or $line.Trim() -ne 'State : Installed') { continue }
        $id = ($name -split '~', 2)[0] -replace '^Hello\.Face\.\d+$', 'Hello.Face'
        if ($id -notin $removeCapabilities) { continue }

        $found = $true
        Write-Host "Removing $id..." -ForegroundColor Yellow
        & $dism /English /Online /Remove-Capability "/CapabilityName:$name" /NoRestart
        if ($LASTEXITCODE -eq 3010) { Write-Warning "Restart required for $id" }
        elseif ($LASTEXITCODE -ne 0) { Write-Warning "DISM failed to remove $id (exit $LASTEXITCODE)" }
    }
    if (!$found) { Write-Host "All selected features already absent." -ForegroundColor Green }
}

Write-Host "`n>PowerShell Modules" -ForegroundColor Blue

# Latest versions come from one batched Find-Module call for all installed
# modules instead of one gallery negotiation per module. Updates go through
# Install-Module directly - Update-Module would re-query the gallery a second
# time per module before touching anything.
$installedModules = @{}
foreach ($module in (Get-PsModules))
{
    $installedModules[$module] = Get-Module -ListAvailable -Name $module | Sort-Object Version -Descending | Select-Object -First 1
}

$checkedNames   = @($installedModules.Keys | Where-Object { $installedModules[$_] })
$latestModules  = @{}
$updateCheckFailed = $false
$updateCheckError  = $null
if ($checkedNames.Count -gt 0)
{
    try
    {
        $found = Find-Module -Name $checkedNames -ErrorAction Stop
        foreach ($entry in @($found)) { $latestModules[$entry.Name] = $entry.Version }
    }
    catch
    {
        $updateCheckFailed = $true
        $updateCheckError  = $_.Exception.Message
    }
}

foreach ($module in (Get-PsModules))
{
    Write-Host "`n--- $module ---" -ForegroundColor DarkGray

    $installed = $installedModules[$module]

    if ($installed)
    {
        if ($updateCheckFailed)
        {
            Write-Host "Could not check for updates ($updateCheckError). Keeping installed v$($installed.Version)." -ForegroundColor Yellow
            continue
        }

        try
        {
            $latest = $latestModules[$module]
            if ($latest -and $latest -gt $installed.Version)
            {
                Write-Host "Updating: $module (v$($installed.Version) -> v$($latest))" -ForegroundColor Yellow
                Install-Module -Name $module -Force -Scope CurrentUser -AllowClobber -AcceptLicense -SkipPublisherCheck -ErrorAction Stop
                Write-Host "Updated: $module to v$($latest)" -ForegroundColor Green
            }
            else
            {
                Write-Host "Already installed and up to date: $module (v$($installed.Version))" -ForegroundColor Green
            }
        }
        catch
        {
            Write-Host "Could not check for updates ($($_.Exception.Message)). Keeping installed v$($installed.Version)." -ForegroundColor Yellow
        }
        continue
    }

    try
    {
        Install-Module -Name $module -Force -Scope CurrentUser -AllowClobber -AcceptLicense -SkipPublisherCheck -ErrorAction Stop
        Write-Host "Installed: $module" -ForegroundColor Green
    }
    catch
    {
        Write-Host "$($_.Exception.Message)" -ForegroundColor Red
    }
}

try
{
    Import-Module Terminal-Icons -ErrorAction Stop
    $nordThemePath = "$ConfigPath\data\ps-modules\Terminal-Icons\nord.psd1"
    Add-TerminalIconsColorTheme -Path $nordThemePath -Force
    Set-TerminalIconsTheme -ColorTheme 'Nord'
    Write-Host "Terminal-Icons configured with Nord theme" -ForegroundColor Green
}
catch
{
    Write-Host "$($_.Exception.Message)" -ForegroundColor Red
}

# ==============================================================================
# 4. DOTFILES & CONFIG LINKING
# ==============================================================================

function Set-Symlink {
    param([string]$Path, [string]$Target)

    try {
        $parent = Split-Path $Path
        if ($parent) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }

        if (Test-Path $Path -PathType Any) {
            $existing = Get-Item $Path -Force
            if ($existing.LinkType -eq "SymbolicLink" -and $existing.Target -eq $Target) { 
                Write-Host "Already linked: $Path" -ForegroundColor Green
                return 
            }
            
            Remove-Item -Path "$Path.bak" -Recurse -Force -ErrorAction SilentlyContinue
            Rename-Item -Path $Path -NewName "$Path.bak" -Force -ErrorAction Stop
        }
        New-Item -ItemType SymbolicLink -Path $Path -Value $Target -Force -ErrorAction Stop | Out-Null
        Write-Host "Linked: $Path -> $Target" -ForegroundColor Green
    }
    catch {
        Write-Host "Failed to set symlink at '$Path'. Error: $($_.Exception.Message)" -ForegroundColor Red
    }
}

$HomeSourceRoot = Join-Path $ConfigPath "home"

Write-Host "`n>Linking Files to Home Directory..." -ForegroundColor Blue
foreach ($item in (Get-ChildItem -Path $HomeSourceRoot -Recurse -File)) {
    $relativePath = $item.FullName.Substring($HomeSourceRoot.Length + 1)
    $destPath = Join-Path $HOME $relativePath
    Set-Symlink -Path $destPath -Target $item.FullName
}

function Set-RegistryValues {
    param([string]$RegPath, [array]$Values)

    try {
        # New-Item -Force on a path that already exists wipes ALL of that key's
        # existing values and subkeys - only call it when the key is genuinely new.
        if (-not (Test-Path $RegPath)) {
            New-Item -Path $RegPath -Force -ErrorAction Stop | Out-Null
        }

        $failed = $false
        foreach ($entry in $Values) {
            try {
                $propType, $propValue = ConvertTo-RegistryTypedValue -Type $entry.type -RawValue $entry.value -EntryName $entry.name

                # The unnamed default value requires Set-Item.
                if ($entry.name -eq '(Default)') {
                    Set-Item -Path $RegPath -Value $propValue -ErrorAction Stop | Out-Null
                } else {
                    New-ItemProperty -Path $RegPath -Name $entry.name -Value $propValue -PropertyType $propType -Force -ErrorAction Stop | Out-Null
                }
            }
            catch {
                $failed = $true
                Write-Warning "Failed to set $RegPath\$($entry.name): $($_.Exception.Message)"
            }
        }
        if (!$failed) { Write-Host "Registry values applied to: $RegPath" -ForegroundColor Green }
    }
    catch {
        Write-Host "Failed to apply registry values to ${RegPath}: $($_.Exception.Message)" -ForegroundColor Red
    }
}

$RegistryFile = Join-Path $ConfigPath "registry\registry.json"
$RegistryData = Get-Content $RegistryFile -Raw | ConvertFrom-Json
$RegistryHives = @('HKLM', 'HKCU')

Write-Host "`n> Applying Registry Values" -ForegroundColor Blue

foreach ($hive in $RegistryHives) {
    $entries = $RegistryData.$hive
    if (-not $entries) { continue }

    foreach ($entry in $entries) {
        $regPath = "${hive}:\$($entry.path)"
        Set-RegistryValues -RegPath $regPath -Values $entry.values
    }
}

# Enable Num Lock at sign-in and for the current user.
foreach ($keyboard in 'Registry::HKEY_USERS\.DEFAULT\Control Panel\Keyboard', 'HKCU:\Control Panel\Keyboard') {
    Set-RegistryValues -RegPath $keyboard -Values @(
        @{ name = 'InitialKeyboardIndicators'; type = 'String'; value = '2' }
    )
}

# Delivery Optimization stores the peer sharing toggle under Network Service.
Set-RegistryValues -RegPath 'Registry::HKEY_USERS\S-1-5-20\Software\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Settings' -Values @(
    @{ name = 'DownloadMode'; type = 'DWord'; value = 0 }
)

Set-SettingsHomeVisibility
Set-Service -Name DiagTrack -StartupType Disabled
Stop-Service -Name DiagTrack
& "$ConfigPath\helpers\scheduled-tasks.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ConfigPath\helpers\set-store-settings.ps1"

Set-MpPreference -SubmitSamplesConsent 2

# Add Settings beside Power without replacing other Start folder shortcuts.
$startKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Start'
$places = [byte[]](Get-ItemProperty $startKey -ErrorAction SilentlyContinue).VisiblePlaces
$settingsId = ([guid]'52730886-51AA-4243-9F7B-2776584659D4').ToByteArray()
if (-not $places -or -not [Convert]::ToHexString($places).Contains([Convert]::ToHexString($settingsId))) {
    New-ItemProperty $startKey -Name VisiblePlaces -PropertyType Binary -Value ([byte[]]($places + $settingsId)) -Force | Out-Null
}

foreach ($desktop in [Environment]::GetFolderPath('DesktopDirectory'), [Environment]::GetFolderPath('CommonDesktopDirectory')) {
    if (!$desktop) { continue }
    $shortcut = Join-Path $desktop 'Microsoft Edge.lnk'
    if (Test-Path -LiteralPath $shortcut -PathType Leaf) {
        Remove-Item -LiteralPath $shortcut -Force
    }
}

# Show Windows Security and both registered forms of Safely Remove Hardware.
Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction SilentlyContinue |
    Where-Object {
        $exe = $_.GetValue('ExecutablePath')
        $exe -like '*\SecurityHealthSystray.exe' -or
            ($exe -like '*\explorer.exe' -and ($_.GetValue('IconGuid') -eq '{7820AE78-23E3-4229-82C1-E41CB67D5B9C}' -or $_.GetValue('UID') -eq 1124))
    } |
    ForEach-Object { Set-ItemProperty -LiteralPath $_.PSPath -Name IsPromoted -Type DWord -Value 1 }

$apps = (New-Object -ComObject Shell.Application).Namespace('shell:AppsFolder')
foreach ($app in $apps.Items()) {
    if ($app.Name -in 'Microsoft Store', 'Copilot', 'Microsoft Copilot', 'Microsoft Edge', 'Outlook', 'Outlook (new)', 'Outlook (classic)', 'Microsoft Outlook') {
        $app.Verbs() | Where-Object { $_.Name.Replace('&', '') -eq 'Unpin from taskbar' } |
            ForEach-Object { $_.DoIt() }
    }
}

Write-Host "`n> Applying Config Merges" -ForegroundColor Blue

foreach ($result in (Set-Settings)) {
    if (-not $result.Success) { Write-Host "$($result.Name): $($result.Error)" -ForegroundColor Red }
    elseif ($result.Changed) { Write-Host "Updated $($result.Name): $($result.Path)" -ForegroundColor Green }
    else { Write-Host "Already set: $($result.Name)" -ForegroundColor Green }
}

$t3ThemeResult = Set-T3Theme
if (-not $t3ThemeResult.Success) { Write-Host "$($t3ThemeResult.Name): $($t3ThemeResult.Error)" -ForegroundColor Red }
elseif ($t3ThemeResult.Changed) { Write-Host "Set $($t3ThemeResult.Name): $($t3ThemeResult.Path)" -ForegroundColor Green }
else { Write-Host "Already set: $($t3ThemeResult.Name)" -ForegroundColor Green }

# ==============================================================================
# 5. ASSETS & THEMING
# ==============================================================================
Write-Host "`n> Installing Martian Mono Nerd Font" -ForegroundColor Blue

$fontResult = Install-MartianMonoFont
if (-not $fontResult.Success) {
    Write-Host "Font installation failed: $($fontResult.Error)" -ForegroundColor Red
}
elseif ($fontResult.UpToDate) {
    Write-Host "Font already up to date." -ForegroundColor Green
}
else {
    foreach ($name in $fontResult.Installed)     { Write-Host "Installed: $name" -ForegroundColor Gray }
    foreach ($name in $fontResult.Updated)       { Write-Host "Updated: $name" -ForegroundColor Gray }
    foreach ($name in $fontResult.SkippedInUse)  { Write-Host "In use, skipped: $name" -ForegroundColor Yellow }
    if ($fontResult.RebootCleanup.Count -gt 0)   { Write-Host "Old copies pending deletion at next reboot." -ForegroundColor Yellow }
    Write-Host "Font setup complete." -ForegroundColor Green
}

Write-Host "`n> Windows Terminal Nord Theme" -ForegroundColor Blue

$nordJson = Join-Path $PSScriptRoot "data\Windows-Terminal\nord.json"
$wtFragmentPath = "$env:LOCALAPPDATA\Microsoft\Windows Terminal\Fragments\nord"

try {
    New-Item -ItemType Directory -Path $wtFragmentPath -Force | Out-Null
    Copy-Item -Path $nordJson -Destination (Join-Path $wtFragmentPath "nord.json") -Force -ErrorAction Stop
    Write-Host "Nord theme fragment deployed" -ForegroundColor Green
}
catch {
    Write-Host "Failed to deploy Nord theme fragment: $($_.Exception.Message)" -ForegroundColor Red
}

Write-Host "`n> Cloning Repos" -ForegroundColor Blue

foreach ($entry in (Get-RepoList)) {
    $repo = Get-RepoEntry $entry
    $repoPath = $repo.Path
    $displayPath = $repo.DisplayPath

    if (Test-Path (Join-Path $repoPath ".git")) {
        Write-Host "$($repo.Name) already cloned at $displayPath" -ForegroundColor Green
    }
    elseif (Test-Path $repoPath) {
        Write-Host "Destination $displayPath already exists, skipping $($repo.Name)" -ForegroundColor Yellow
    }
    else {
        Write-Host "Cloning $($repo.Name)..." -ForegroundColor Yellow
        git clone --depth 1 $repo.Url $repoPath
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Cloned $($repo.Name) to $displayPath" -ForegroundColor Green
        }
        else {
            Write-Host "Failed to clone $($repo.Url)" -ForegroundColor Red
        }
    }
}

# ==============================================================================
# 5.5. WALLPAPER SLIDESHOW
# ==============================================================================
Write-Host "`n> Wallpaper Slideshow" -ForegroundColor Blue

try {
    $wallpaperDir = Join-Path $HOME 'Pictures\my-wallpapers'
    $images = Get-ChildItem -LiteralPath $wallpaperDir -File -ErrorAction Stop |
        Where-Object { $_.Extension -in '.jpg', '.jpeg', '.png', '.bmp' }
    if (-not $images) { throw "No images found in $wallpaperDir" }

    Add-Type -Path "$ConfigPath\helpers\WallpaperSlideshow.cs" -ErrorAction Stop
    [WallpaperSlideshow]::SetFolder($wallpaperDir, 600000)
    Write-Host "Wallpaper slideshow configured: $wallpaperDir (10 min interval)" -ForegroundColor Green
}
catch {
    Write-Warning "Failed to configure wallpaper slideshow: $($_.Exception.Message)"
}

# Windows PowerShell provides the WinRT projection used by LockScreen.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ConfigPath\helpers\set-lock-screen.ps1" "$wallpaperDir\lock_screen"
if ($LASTEXITCODE -ne 0) { Write-Warning "Failed to set lock screen picture." }

try {
    $picture = & "$ConfigPath\helpers\set-account-picture.ps1" "$wallpaperDir\win7-account-pictures"
    Write-Host "Account picture: $picture" -ForegroundColor Green
}
catch {
    Write-Warning "Failed to set account picture: $($_.Exception.Message)"
}

# ==============================================================================
# 6. TOOLS & SCRIPTS
# ==============================================================================
. "$ConfigPath\helpers\gitget-apps.ps1"

Write-Host "`n>Gitget Tools" -ForegroundColor Blue

# One invocation tracks and installs the whole manifest: the tool is parsed
# once and shares its GitHub session, instead of a 'gitget add' per app.
$gitgetAppSpecs = @(Get-GitgetApps)
if ($gitgetAppSpecs.Count -gt 0) {
    & "$ConfigPath\tools\gitget.ps1" add -AppSpecs $gitgetAppSpecs
}


Write-Host "`n>Windows Terminal Configuration" -ForegroundColor Blue

try
{
    $wtSettingsPath = "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
    $wtDir          = Split-Path $wtSettingsPath
    New-Item -ItemType Directory -Path $wtDir -Force | Out-Null

    $pwsh7Guid      = "{574e775e-4f2a-5b96-ac1e-a2962a402336}"
    $targetDefaults = [PSCustomObject]@{ colorScheme = "Nord"; cursorShape = "filledBox"; font = [PSCustomObject]@{ face = "MartianMono Nerd Font Mono"; size = 9 } }

    if (-not (Test-Path $wtSettingsPath))
    {
        $settings = [PSCustomObject]@{
            defaultProfile = $pwsh7Guid
            profiles       = [PSCustomObject]@{ defaults = $targetDefaults; list = @() }
        }
    }
    else
    {
        Copy-Item $wtSettingsPath "$wtSettingsPath.bak" -Force -ErrorAction Stop
        $settings = Get-Content $wtSettingsPath -Raw | ConvertFrom-Json
        $settings.profiles | Add-Member -NotePropertyName "defaults" -NotePropertyValue $targetDefaults -Force
        $settings | Add-Member -NotePropertyName "defaultProfile" -NotePropertyValue $pwsh7Guid -Force
    }

    $azure = 'Windows.Terminal.Azure'
    $sources = @($settings.disabledProfileSources | Where-Object { $_ -and $_ -ne $azure }) + $azure
    $settings | Add-Member -NotePropertyName disabledProfileSources -NotePropertyValue $sources -Force
    $settings.profiles.list = @($settings.profiles.list | Where-Object { $_.source -ne $azure })
    $settings | ConvertTo-Json -Depth 20 | Set-Content $wtSettingsPath -Encoding UTF8 -ErrorAction Stop
    Write-Host "Windows Terminal settings updated" -ForegroundColor Green
}
catch
{
    Write-Host "Failed to update Windows Terminal settings: $_" -ForegroundColor Red
}

# ==============================================================================
# 6.5. ENV VARIABLES
# ==============================================================================
Write-Host "`n>Environment Variables" -ForegroundColor Blue

try
{
    $env:WINDOWS_CONFIG_PATH = $ConfigPath
    [System.Environment]::SetEnvironmentVariable("WINDOWS_CONFIG_PATH", $ConfigPath, [System.EnvironmentVariableTarget]::Machine)
    Write-Host "WINDOWS_CONFIG_PATH set to: $ConfigPath" -ForegroundColor Green
}
catch
{
    Write-Host "Failed to commit global Machine environment variable: $_" -ForegroundColor Red
}

# ==============================================================================
# 7. FINALIZATION
# ==============================================================================
Write-Host "`n>Execution Policy Validation" -ForegroundColor Blue

$effectivePolicy = Get-ExecutionPolicy -Scope CurrentUser

if ($effectivePolicy -in @('Bypass', 'Unrestricted', 'RemoteSigned'))
{
    Write-Host "Execution policy is already sufficient for CurrentUser ($effectivePolicy)" -ForegroundColor Green
}
else
{
    # A higher-precedence policy scope can make Set-ExecutionPolicy report an
    # error even though the CurrentUser value is written, so judge the result
    # instead of the exception.
    try { Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction Stop }
    catch { }

    $effectivePolicy = Get-ExecutionPolicy -Scope CurrentUser
    if ($effectivePolicy -in @('Bypass', 'Unrestricted', 'RemoteSigned'))
    {
        Write-Host "Execution policy set to $effectivePolicy (CurrentUser)" -ForegroundColor Green
    }
    else
    {
        Write-Host "Execution policy not applied (CurrentUser: $effectivePolicy)" -ForegroundColor Yellow
    }
}

# ==============================================================================
# COMPLETION REPORT
# ==============================================================================
Write-Host ""
Write-Host " ┌──────────────────────────────────────────┐" -ForegroundColor Cyan
Write-Host " │              SETUP COMPLETE              │" -ForegroundColor Cyan
Write-Host " └──────────────────────────────────────────┘" -ForegroundColor Cyan
Write-Host ""
Write-Host " • Repos cloned to: $(@(Get-RepoList | ForEach-Object { (Get-RepoEntry $_).Dest -replace [regex]::Escape($HOME), '~' } | Sort-Object -Unique) -join ', ')" -ForegroundColor Gray
Write-Host " • Please restart your terminal application to apply active PATH environment changes." -ForegroundColor Gray
Write-Host " • Restart Explorer or sign out and sign back in to apply some registry tweaks." -ForegroundColor Gray
Write-Host ""

Pause
