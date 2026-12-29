# ==============================================================================
# 1. WINGET PACKAGES & SELF-ELEVATION
# ==============================================================================
param([string]$WingetResults)

$ConfigPath = $PSScriptRoot
. "$ConfigPath\helpers\elevate.ps1"
. "$ConfigPath\helpers\packages.ps1"
. "$ConfigPath\helpers\setup.ps1"

$script:setupResults = [Collections.Generic.List[object]]::new()
$colors = @{ Succeeded='Green'; Current='DarkGray'; Present='DarkGray'; Restart='Yellow'; Skipped='Yellow'; Warning='Yellow'; Failed='Red' }

function Add-SetupResult($Section, $Name, $Status, $Detail = '') {
    $script:setupResults.Add((New-SetupResult $Section $Name $Status $Detail))
    Write-Host "[$Status] $Name $Detail" -ForegroundColor $colors[$Status]
}

# A failure is local to this operation. Native commands check their exit code
# immediately. Actions that return nothing have completed successfully.
function Invoke-SetupStep($Section, $Name, [scriptblock]$Action) {
    $ErrorActionPreference = 'Stop'
    try {
        $status = & $Action
        if (!$status) { $status = 'Succeeded' }
        if ($status -isnot [string] -or !$colors.ContainsKey($status)) { throw 'Unexpected setup step result' }
        Add-SetupResult $Section $Name $status
    }
    catch { Add-SetupResult $Section $Name Failed $_.Exception.Message }
}

# Install user-scope apps before elevation. A Windows Terminal tab may reuse
# an existing environment, so carry the results on the command line.
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if ($WingetResults) {
    try {
        foreach ($row in (ConvertFrom-WinGetReport $WingetResults)) { $script:setupResults.Add($row) }
    }
    catch {
        Write-Host "Cannot read the previous WinGet results. $_" -ForegroundColor Red
        exit 1
    }
}
else {
    Write-Host '>WinGet Packages' -ForegroundColor Blue
    if ($isAdmin) {
        Write-Warning "Running elevated. User-scope packages may fail. Launch setup.bat normally."
    }
    Invoke-SetupWinGet | ForEach-Object { Add-SetupResult $_.Section $_.Name $_.Status $_.Detail }
    $WingetResults = ConvertTo-WinGetReport $script:setupResults
}

try {
    if (!$isAdmin) { Write-Host 'Continuing setup in an elevated window...' -ForegroundColor Gray }
    Assert-Elevated -ScriptPath $PSCommandPath -Title 'Setup' -Arguments @('-WingetResults', $WingetResults)
}
catch {
    Write-Host "Elevation failed or was cancelled. Setup stopped. $_" -ForegroundColor Red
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
    Add-SetupResult Features 'DISM inventory' Failed "Cannot list capabilities (exit $LASTEXITCODE)"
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
        if ($LASTEXITCODE -eq 3010) { Add-SetupResult Features $id Restart }
        elseif ($LASTEXITCODE -ne 0) { Add-SetupResult Features $id Failed "DISM exit $LASTEXITCODE" }
        else { Add-SetupResult Features $id Succeeded }
    }
    if (!$found) { Add-SetupResult Features 'Selected features absent' Current }
}

Write-Host "`n>PowerShell Modules" -ForegroundColor Blue

Invoke-SetupModules | ForEach-Object { Add-SetupResult $_.Section $_.Name $_.Status $_.Detail }

Invoke-SetupStep Modules 'Terminal-Icons Nord theme' {
    Import-Module Terminal-Icons -ErrorAction Stop
    $nordThemePath = "$ConfigPath\data\ps-modules\Terminal-Icons\nord.psd1"
    $wanted = Import-PowerShellDataFile -LiteralPath $nordThemePath
    $current = (Get-TerminalIconsTheme).Color
    if ($current.Name -eq 'Nord' -and (_ValueMatches $current.Types $wanted.Types)) { return 'Current' }
    Add-TerminalIconsColorTheme -LiteralPath $nordThemePath -Force
    Set-TerminalIconsTheme -ColorTheme 'Nord'
}

# ==============================================================================
# 4. DOTFILES & CONFIG LINKING
# ==============================================================================
. "$ConfigPath\helpers\dotfiles.ps1"
$HomeSourceRoot = Join-Path $ConfigPath 'home'
Write-Host "`n>Linking Files to Home Directory..." -ForegroundColor Blue
try {
    foreach ($item in (Get-ChildItem -LiteralPath $HomeSourceRoot -Recurse -File -ErrorAction Stop)) {
        $relativePath = $item.FullName.Substring($HomeSourceRoot.Length + 1)
        $destPath = Join-Path $HOME $relativePath
        $status = Set-Symlink -Path $destPath -Target $item.FullName
        $script:setupResults.Add((New-SetupResult Dotfiles $relativePath $status))
    }
}
catch { Add-SetupResult Dotfiles 'Home files' Failed $_.Exception.Message }

function Set-RegistryValues {
    param([string]$RegPath, [array]$Values)

    try {
        # Never recreate an existing registry key with -Force.
        if (!(Test-Path -LiteralPath $RegPath -ErrorAction Stop)) {
            New-Item -Path $RegPath -Force -ErrorAction Stop | Out-Null
        }
        $key = Get-Item -LiteralPath $RegPath -ErrorAction Stop
        $names = $key.GetValueNames()
        foreach ($entry in $Values) {
            $label = "$RegPath\$($entry.name)"
            try {
                $type, $value = ConvertTo-RegistryTypedValue -Type $entry.type -RawValue $entry.value -EntryName $entry.name
                $name = if ($entry.name -eq '(Default)') { '' } else { $entry.name }
                if ($name -in $names -and $key.GetValueKind($name).ToString() -eq $type -and
                    [Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($key.GetValue($name), $value)) {
                    $script:setupResults.Add((New-SetupResult Registry $label Current))
                    continue
                }
                if ($name -eq '') {
                    Set-Item -LiteralPath $RegPath -Value $value -ErrorAction Stop | Out-Null
                } else {
                    New-ItemProperty -LiteralPath $RegPath -Name $name -Value $value -PropertyType $type -Force -ErrorAction Stop | Out-Null
                }
                Add-SetupResult Registry $label Succeeded
            }
            catch { Add-SetupResult Registry $label Failed $_.Exception.Message }
        }
    }
    catch { Add-SetupResult Registry $RegPath Failed $_.Exception.Message }
}

Write-Host "`n> Applying Registry Values" -ForegroundColor Blue
try {
    $registryData = Get-Content -LiteralPath "$ConfigPath\registry\registry.json" -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    foreach ($hive in 'HKLM','HKCU') {
        if (!$registryData.$hive) { throw "Missing $hive registry entries" }
        foreach ($entry in $registryData.$hive) {
            Set-RegistryValues -RegPath "${hive}:\$($entry.path)" -Values $entry.values
        }
    }
}
catch { Add-SetupResult Registry 'registry.json' Failed $_.Exception.Message }

# Delivery Optimization stores the peer sharing toggle under Network Service.
Set-RegistryValues -RegPath 'Registry::HKEY_USERS\S-1-5-20\Software\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Settings' -Values @(
    @{ name = 'DownloadMode'; type = 'DWord'; value = 0 }
)

# Interface type 71 is Wi-Fi. Windows rejects unsupported adapters and policy-blocked changes.
try {
    foreach ($adapter in Get-NetAdapter -Physical -ErrorAction Stop | Where-Object InterfaceType -eq 71) {
        netsh.exe wlan set randomization enabled=yes "interface=$($adapter.Name)" | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Add-SetupResult Windows $adapter.Name Warning 'Random hardware addresses unavailable'
        } else { Add-SetupResult Windows $adapter.Name Succeeded 'Random hardware addresses enabled' }
    }
}
catch { Add-SetupResult Windows 'Wi-Fi randomization' Warning $_.Exception.Message }

Invoke-SetupStep Windows 'Store preferences' {
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ConfigPath\helpers\set-store-settings.ps1" | Out-Host
    if ($LASTEXITCODE -eq 3) { return 'Skipped' }
    if ($LASTEXITCODE -ne 0) { throw "Store helper exited with $LASTEXITCODE" }
}
Invoke-SetupStep Windows 'Defender sample submission' {
    if ((Get-MpPreference).SubmitSamplesConsent -eq 2) { return 'Current' }
    Set-MpPreference -SubmitSamplesConsent 2
}

Invoke-SetupStep Windows 'Start Settings shortcut' {
    $startKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Start'
    $places = [byte[]](Get-ItemProperty $startKey).VisiblePlaces
    $settingsId = ([guid]'52730886-51AA-4243-9F7B-2776584659D4').ToByteArray()
    if ($places -and [Convert]::ToHexString($places).Contains([Convert]::ToHexString($settingsId))) { return 'Current' }
    New-ItemProperty $startKey -Name VisiblePlaces -PropertyType Binary -Value ([byte[]]($places + $settingsId)) -Force | Out-Null
}

Invoke-SetupStep Windows 'Edge shortcuts' {
    foreach ($desktop in [Environment]::GetFolderPath('DesktopDirectory'), [Environment]::GetFolderPath('CommonDesktopDirectory')) {
        if (!$desktop) { continue }
        $shortcut = Join-Path $desktop 'Microsoft Edge.lnk'
        if (Test-Path -LiteralPath $shortcut -PathType Leaf) { Remove-Item -LiteralPath $shortcut -Force }
    }
}

Invoke-SetupStep Windows 'Notification icons' {
    Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' |
        Where-Object {
            $exe = $_.GetValue('ExecutablePath')
            $_.GetValue('IsPromoted') -ne 1 -and (
                $exe -like '*\SecurityHealthSystray.exe' -or
                ($exe -like '*\explorer.exe' -and ($_.GetValue('IconGuid') -eq '{7820AE78-23E3-4229-82C1-E41CB67D5B9C}' -or $_.GetValue('UID') -eq 1124)))
        } |
        ForEach-Object { Set-ItemProperty -LiteralPath $_.PSPath -Name IsPromoted -Type DWord -Value 1 }
}

Invoke-SetupStep Windows 'Taskbar pins' {
    $apps = (New-Object -ComObject Shell.Application).Namespace('shell:AppsFolder')
    foreach ($app in $apps.Items()) {
        if ($app.Name -in 'Microsoft Store', 'Copilot', 'Microsoft Copilot', 'Microsoft Edge', 'Outlook', 'Outlook (new)', 'Outlook (classic)', 'Microsoft Outlook') {
            $app.Verbs() | Where-Object { $_.Name.Replace('&', '') -eq 'Unpin from taskbar' } |
                ForEach-Object { $null = $_.DoIt() }
        }
    }
}

Write-Host "`n> Applying Config Merges" -ForegroundColor Blue
foreach ($result in @(Set-Settings; Set-T3Theme)) {
    if ($result.Skipped) { Add-SetupResult Configuration $result.Name Skipped $result.Error }
    elseif (!$result.Success) { Add-SetupResult Configuration $result.Name Failed $result.Error }
    elseif ($result.Changed) { Add-SetupResult Configuration $result.Name Succeeded $result.Path }
    else { Add-SetupResult Configuration $result.Name Current }
}

# ==============================================================================
# 5. ASSETS & THEMING
# ==============================================================================
Write-Host "`n> Installing Martian Mono Nerd Font" -ForegroundColor Blue
$fontResult = Install-MartianMonoFont -Update
if (!$fontResult.Success) {
    Add-SetupResult Fonts 'Martian Mono' Failed $fontResult.Error
}
elseif ($fontResult.UpToDate) { Add-SetupResult Fonts 'Martian Mono' Current }
else {
    $detail = "$($fontResult.Installed.Count) installed, $($fontResult.Updated.Count) updated"
    if ($fontResult.RebootCleanup.Count) { Add-SetupResult Fonts 'Martian Mono' Restart "$detail. Old copies pending deletion" }
    else { Add-SetupResult Fonts 'Martian Mono' Succeeded $detail }
}

Invoke-SetupStep Terminal 'Nord theme fragment' {
    $nordJson = Join-Path $ConfigPath 'data\Windows-Terminal\nord.json'
    $fragment = "$env:LOCALAPPDATA\Microsoft\Windows Terminal\Fragments\nord\nord.json"
    if ((Test-Path -LiteralPath $fragment) -and (Get-FileHash -LiteralPath $fragment).Hash -eq (Get-FileHash -LiteralPath $nordJson).Hash) {
        return 'Current'
    }
    $null = [IO.Directory]::CreateDirectory((Split-Path $fragment))
    Copy-Item -LiteralPath $nordJson -Destination $fragment -Force
}

Write-Host "`n> Cloning Repos" -ForegroundColor Blue
foreach ($entry in (Get-RepoList)) {
    $repo = Get-RepoEntry $entry
    Invoke-SetupStep Repositories $repo.DisplayPath {
        if (Test-Path -LiteralPath (Join-Path $repo.Path '.git')) { return 'Present' }
        if (Test-Path -LiteralPath $repo.Path) { return 'Skipped' }
        git clone --depth 1 $repo.Url $repo.Path | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "git clone exited with $LASTEXITCODE" }
    }
}

Write-Host "`n> Wallpaper Slideshow" -ForegroundColor Blue
$wallpaperDir = Join-Path $HOME 'Pictures\my-wallpapers'
Invoke-SetupStep Personalization 'Wallpaper slideshow' {
    $images = Get-ChildItem -LiteralPath $wallpaperDir -File |
        Where-Object { $_.Extension -in '.jpg', '.jpeg', '.png', '.bmp' }
    if (!$images) { throw "No images found in $wallpaperDir" }
    Add-Type -Path "$ConfigPath\helpers\WallpaperSlideshow.cs"
    if ([WallpaperSlideshow]::IsConfigured($wallpaperDir, 600000)) { return 'Current' }
    [WallpaperSlideshow]::SetFolder($wallpaperDir, 600000)
}
Invoke-SetupStep Personalization 'Lock screen' {
    # Windows PowerShell supplies the WinRT projection.
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ConfigPath\helpers\set-lock-screen.ps1" "$wallpaperDir\lock_screen" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Lock screen helper exited with $LASTEXITCODE" }
}
Invoke-SetupStep Personalization 'Account picture' {
    $picture = & "$ConfigPath\helpers\set-account-picture.ps1" "$wallpaperDir\win7-account-pictures"
    Write-Host "Account picture: $picture" -ForegroundColor Gray
}

# One GitGet invocation shares the manifest's API session.
. "$ConfigPath\helpers\gitget-apps.ps1"
Write-Host "`n> GitGet Tools" -ForegroundColor Blue
$gitgetAppSpecs = @(Get-GitgetApps)
if ($gitgetAppSpecs.Count) {
    try {
        $results = @(& "$ConfigPath\tools\gitget.ps1" add -AppSpecs $gitgetAppSpecs -PassThru)
        if ($results.Count -ne $gitgetAppSpecs.Count) { throw 'Incomplete GitGet results' }
        foreach ($result in $results) { Add-SetupResult GitGet $result.Name $result.Status $result.Detail }
    }
    catch { Add-SetupResult GitGet 'App manifest' Failed $_.Exception.Message }
}

Invoke-SetupStep Terminal 'Windows Terminal settings' {
    Set-TerminalSettings "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
}

Invoke-SetupStep Windows 'WINDOWS_CONFIG_PATH' {
    $env:WINDOWS_CONFIG_PATH = $ConfigPath
    if ([Environment]::GetEnvironmentVariable('WINDOWS_CONFIG_PATH', 'Machine') -eq $ConfigPath) { return 'Current' }
    [Environment]::SetEnvironmentVariable('WINDOWS_CONFIG_PATH', $ConfigPath, 'Machine')
}

Invoke-SetupStep Windows 'CurrentUser execution policy' {
    $allowed = 'Bypass','Unrestricted','RemoteSigned'
    if ((Get-ExecutionPolicy -Scope CurrentUser) -in $allowed) { return 'Current' }
    # A higher-precedence scope can raise an error even when the value was saved.
    try { Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction Stop }
    catch { }
    if ((Get-ExecutionPolicy -Scope CurrentUser) -notin $allowed) { throw 'Could not set RemoteSigned' }
}

# ==============================================================================
# COMPLETION REPORT
# ==============================================================================
$summary = Get-SetupSummary $script:setupResults
Write-Host ''
if ($summary.Failures) { Write-Host "SETUP FINISHED WITH ERRORS ($($summary.Failures) failed)" -ForegroundColor Red }
elseif ($summary.Issues.Count) { Write-Host 'SETUP FINISHED WITH NOTES' -ForegroundColor Yellow }
else { Write-Host 'SETUP COMPLETE' -ForegroundColor Green }

foreach ($line in $summary.Lines) { Write-Host "  $line" }
foreach ($issue in $summary.Issues) {
    Write-Host "  [$($issue.Status)] $($issue.Section) / $($issue.Name) $($issue.Detail)" -ForegroundColor $colors[$issue.Status]
}
Write-Host ''
Write-Host 'Restart your terminal to pick up PATH changes.' -ForegroundColor Gray
Write-Host 'Restart Explorer or sign out and back in to apply some registry tweaks.' -ForegroundColor Gray
Pause
if ($summary.Failures) { exit 1 }
exit 0
