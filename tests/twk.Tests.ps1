# Run in PowerShell 7 on Windows. Only write to a unique test subtree under HKCU.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\tools\twk\managed.ps1"
. "$PSScriptRoot\..\tools\twk\status.ps1"
. "$PSScriptRoot\..\tools\twk\tweaks.ps1"

& {
    . "$PSScriptRoot\..\tools\twk\actions.ps1"
    $menus = [Collections.Generic.List[string]]::new()
    function Get-Command { return $null }
    function gsudo { $menus.Add("$args") }
    Set-OpenCodeMenu 3>$null
    if ($menus.Count) { throw 'Missing OpenCode changed the context menu' }
    Set-OpenCodeMenu -Reset
    if ($menus.Count -ne 2) { throw 'OpenCode cleanup blocked after uninstall' }
}

$items = Get-TwkTweaks
& {
    # Exercise the real selection and confirmation flow without elevation or live status checks.
    $previousPath = $env:WINDOWS_CONFIG_PATH
    $env:WINDOWS_CONFIG_PATH = (Resolve-Path "$PSScriptRoot\..").Path
    function Get-TestRows($pool) { $pool.Number }
    Set-Alias -Name Get-TwkMenuRows -Value Get-TestRows -Scope Local
    function fzf { $input | Where-Object { $_ -in $numbers } }
    function gsudo { throw 'Unexpected elevation' }
    function gsudo.exe { $calls.Add($args[$args.IndexOf('-Ids') + 1]); $script:LASTEXITCODE = 0 }
    function Read-Host($Prompt) { $prompts.Add($Prompt); return '' }
    try {
        foreach ($ids in 'UtcClock','LongPaths,UtcClock') {
            $numbers = ($items | Where-Object Id -in ($ids -split ',')).Number
            $prompts = [Collections.Generic.List[string]]::new()
            $calls = [Collections.Generic.List[string]]::new()
            & "$PSScriptRoot\..\tools\twk.ps1" 6>$null
            if (($prompts -join ',') -ne 'Proceed with apply? [Y/n]' -or $calls.Count -ne 1 -or $calls[0] -ne $ids) {
                throw "Expected one confirmation and one batch for $ids"
            }
        }
    } finally { $env:WINDOWS_CONFIG_PATH = $previousPath }
}
if ('HKLM:\SYSTEM\Maps' -in $items.Keys.path) { throw 'Legacy offline Maps registry tweak returned' }
if (($items.Id | Sort-Object -Unique).Count -ne $items.Count) { throw 'Duplicate tweak IDs' }
foreach ($i in 0..($items.Count - 1)) {
    if ($items[$i].Number -ne ('{0:00}' -f ($i + 1))) { throw 'Menu numbering gap' }
}
$auto = Get-Content "$PSScriptRoot\..\registry\registry.json" -Raw | ConvertFrom-Json
$seen = @{}
foreach ($hive in 'HKLM','HKCU') {
    foreach ($key in $auto.$hive) {
        foreach ($v in $key.values) { $seen["$($hive):\$($key.path)|$($v.name)"] = 'setup' }
    }
}
function Open-PreferenceStore([string]$Area, [bool]$User, [switch]$Reset) {
    $path = "$base\backup\$Area"
    if ($Reset) { return [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($path, $true) }
    return [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($path)
}
$services = @{}
function Get-Service($Name) { $services[$Name] }
function Set-Service($Name, $StartupType) { $services[$Name].StartType = $StartupType }
function Start-Service($Name) { $services[$Name].Status = 'Running' }
function Stop-Service($Name) { $services[$Name].Status = 'Stopped' }
$tasksDisabled = $false
function Invoke-TwkScheduledTasks([switch]$Reset, [switch]$Status) {
    if ($Status) { return [pscustomobject]@{ Name = '\Microsoft\Office\Office Performance Monitor'; Disabled = $script:tasksDisabled } }
    $script:tasksDisabled = !$Reset
}
function powercfg.exe($option, $mode) {
    if ($option -ne '/hibernate') { throw 'Unexpected power option' }
    $script:hibernate = $mode
    $script:LASTEXITCODE = 0
}
$base = "Software\windows-config-twk-test-$([guid]::NewGuid())"
try {
    foreach ($item in $items | Where-Object { !$_.Apply }) {
        if (!$item.CanReset -or !$item.Preview -or !$item.ResetPreview) { throw "Incomplete $($item.Id)" }
        if ($item.Id -eq 'SettingsHome') { continue }
        if (!$item.Keys.Count -and !$item.Services.Count) { throw "Missing values for $($item.Id)" }
        if ($item.Id -eq 'ConsumerFeatures') {
            if ($item.Keys.path -notlike 'HKCU:\*' -or $item.Keys.values.Count -ne 8) { throw 'Expected eight per-user preferences' }
            if (($item.Keys.values.name | Sort-Object -Unique).Count -ne 8) { throw 'Duplicate preference backup name' }
        }
        if ($item.Id -eq 'FirefoxPolicies') {
            $names = $item.Keys.values.name
            if ('Stories' -notin $names -or 'SponsoredStories' -notin $names) {
                throw 'Unexpected Firefox Home policies'
            }
        }
        if ($item.backupKey) { $item.backupKey = "$base\$($item.Id)\backup" }
        foreach ($svc in $item.Services) {
            $services[$svc.name] = [pscustomobject]@{ StartType = $svc.default; Status = 'Running' }
        }
        $i = 0
        foreach ($key in $item.Keys) {
            foreach ($v in $key.values) {
                $id = "$($key.path)|$($v.name)"
                if ($seen.ContainsKey($id)) { throw "Duplicate owner for $id" }
                $seen[$id] = $item.Id
            }
            $key.path = "HKCU:\$base\$($item.Id)\$i"
            if ($item.Id -eq 'ClassicMenu') { $key.path += '\InprocServer32' }
            $i++
        }
        if ((Get-TwkStatus $item) -ne 'Not applied') { throw "Initial state $($item.Id)" }
        Invoke-ManagedTweak $item
        Invoke-ManagedTweak $item
        if ($item.Id -eq 'Hibernation' -and $hibernate -ne 'off') { throw 'Hibernation still enabled' }
        if ((Get-TwkStatus $item) -ne 'Applied') { throw "Apply failed $($item.Id)" }
        if ($item.Id -eq 'Telemetry') {
            $tasksDisabled = $false
            $row = Get-TwkMenuRows @($item)
            if ($row -notmatch '\[Partial\].*Office Performance Monitor') { throw 'Missing task status' }
            $tasksDisabled = $true
            $services.WerSvc.StartType = 'Manual'
            $services.DiagTrack.Status = 'Running'
            Set-ItemProperty $item.keys[0].path AllowTelemetry 3
            $row = Get-TwkMenuRows @($item)
            if ($row -notmatch 'WerSvc' -or $row -notmatch 'DiagTrack' -or $row -notmatch 'AllowTelemetry' -or $row -match 'Office Performance Monitor') {
                throw 'Incorrect partial telemetry details'
            }
            Invoke-ManagedTweak $item
            if ((Get-TwkMenuRows @($item)) -notmatch '\[Applied\]' -or $item.StatusDetails.Count) { throw 'Stale telemetry details' }
        }
        if ($item.Id -eq 'WindowsAI') {
            $services.WSAIFabricSvc.StartType = 'Manual'
            if ((Get-TwkStatus $item) -ne 'Partial') { throw 'Missing AI service status' }
            $services.WSAIFabricSvc.StartType = 'Disabled'
        }
        if ($item.Id -eq 'ChromePolicies') {
            $path = $item.Keys[0].path
            Set-ItemProperty $path AIModeSettings 42
            New-ItemProperty $path OtherPolicy -Value 1 -PropertyType DWord | Out-Null
            if ((Get-TwkStatus $item) -ne 'Partial') { throw 'Partial state missing' }
        }
        Invoke-ManagedTweak $item -Reset
        if ($item.Id -eq 'Telemetry' -and $services.DiagTrack.Status -ne 'Running') { throw 'DiagTrack not restarted' }
        if ($item.Id -eq 'Hibernation') {
            if ($hibernate -ne 'off') { throw 'Missing hibernation value enabled hibernation on reset' }
            $power = $item.Keys[0].path
            New-ItemProperty $power HibernateEnabled -PropertyType DWord -Value 1 | Out-Null
            $hibernate = $null
            Invoke-ManagedTweak $item
            if ($hibernate -ne 'off') { throw 'Enabled hibernation was not disabled' }
            Invoke-ManagedTweak $item -Reset
            if ($hibernate -ne 'on' -or (Get-Item $power).GetValue('HibernateEnabled') -ne 1) { throw 'Hibernation not restored' }
            Remove-ItemProperty $power HibernateEnabled
        }
        foreach ($svc in $item.Services) {
            if ($services[$svc.name].StartType -ne $svc.default) { throw "Reset failed for $($svc.name)" }
        }
        if ((Get-TwkStatus $item) -ne 'Not applied') { throw "Reset failed $($item.Id)" }
        if ($item.Id -eq 'ConsumerFeatures') {
            $path = $item.Keys[0].path
            New-ItemProperty $path SilentInstalledAppsEnabled -PropertyType DWord -Value 1 | Out-Null
            New-ItemProperty $path SystemPaneSuggestionsEnabled -PropertyType DWord -Value 0 | Out-Null
            Invoke-ManagedTweak $item -Reset
            if ((Get-Item $path).GetValue('SilentInstalledAppsEnabled') -ne 1) { throw 'Reset without backup' }
            Invoke-ManagedTweak $item
            Invoke-ManagedTweak $item
            Set-ItemProperty $path 'SubscribedContent-310093Enabled' 1
            Invoke-ManagedTweak $item -Reset
            Invoke-ManagedTweak $item -Reset
            $prefs = Get-ItemProperty $path
            if ($prefs.SilentInstalledAppsEnabled -ne 1 -or $prefs.SystemPaneSuggestionsEnabled -ne 0 -or
                $prefs.'SubscribedContent-310093Enabled' -ne 1 -or $null -ne $prefs.'SubscribedContent-338389Enabled' -or
                (Test-Path "HKCU:\$($item.backupKey)")) { throw 'Preference restoration failed' }
        }
        if ($item.Id -eq 'ChromePolicies') {
            $remaining = Get-ItemProperty $path
            if ($remaining.OtherPolicy -ne 1 -or $remaining.AIModeSettings -ne 42) { throw 'Incorrect reset scope' }
        }
    }

    # Automatic (delayed) and a stopped DiagTrack are different from the defaults.
    $services.DiagTrack = [pscustomobject]@{ StartType = 'Automatic'; DelayedAutoStart = $true; Status = 'Stopped' }
    $diag = @{name='DiagTrack'; start='Disabled'}
    Set-TwkService $diag
    Set-TwkService $diag
    Set-TwkService $diag -Reset
    if ($services.DiagTrack.StartType -ne 'AutomaticDelayedStart' -or $services.DiagTrack.Status -ne 'Stopped') {
        throw 'Delayed start or stopped state lost'
    }
    & {
        $services.DiagTrack = [pscustomobject]@{ StartType='Automatic'; Status='Running' }
        Set-TwkService $diag
        function Start-Service { throw 'temporary start failure' }
        $failed = $false
        try { Set-TwkService $diag -Reset } catch { $failed = $true }
        if (!$failed) { throw 'Service start failure suppressed' }
    }
    Set-TwkService $diag -Reset
    if ($services.DiagTrack.Status -ne 'Running') { throw 'Failed service reset was not retried' }
    $services.WerSvc.StartType = 'Automatic'
    $wer = @{name='WerSvc'; start='Disabled'}
    Set-TwkService $wer
    $services.WerSvc.StartType = 'Manual'
    Set-TwkService $wer -Reset
    Set-TwkService $wer -Reset
    if ($services.WerSvc.StartType -ne 'Manual') { throw 'Changed service startup preference overwritten' }
} finally {
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($base, $false)
}
Write-Host 'Menu IDs, ownership, registry apply, rerun, live status and reset passed.'
