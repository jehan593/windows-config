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
        foreach ($ids in 'UtcClock','LongPaths,UtcClock','PauseUpdatesAtLogon') {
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
$readTextInputStatus = (Get-Command Get-TwkTextInputStatus).ScriptBlock
# Keep device policies in memory and use the isolated backup store above.
$textInput = @{ AllowLinguisticDataCollection = 1; Other = 7 }
function Invoke-TwkTextInput([switch]$Reset) { Set-TwkTextInputPolicies -Reset:$Reset }
function Get-TwkTextInputPolicies { 'AllowLinguisticDataCollection','AllowTextInputSuggestionUpdate' }
function Get-CimInstance { $textInput }
function New-CimInstance { throw 'Unexpected policy creation' }
function Set-CimInstance($InputObject, $Property) {
    foreach ($name in $Property.Keys) { $InputObject[$name] = $Property[$name] }
}
function Get-TwkTextInputStatus($Details) {
    function Get-ItemProperty { $textInput }
    & $readTextInputStatus $Details
}
function powercfg.exe($option, $mode) {
    if ($option -ne '/hibernate') { throw 'Unexpected power option' }
    $script:hibernate = $mode
    $script:LASTEXITCODE = 0
}
$base = "Software\windows-config-twk-test-$([guid]::NewGuid())"
try {
    & {
        $item = $items | Where-Object Id -eq 'PauseUpdatesAtLogon'
        if (!$item -or !$item.CanReset) { throw 'Missing resettable update pause task' }
        # Build a real task definition in memory. Never register it with Windows.
        $service = New-Object -ComObject Schedule.Service
        $service.Connect()
        $fake = [pscustomobject]@{ Task=$null }
        $fake | Add-Member ScriptMethod Connect {}
        $fake | Add-Member ScriptMethod GetFolder { $this }
        $fake | Add-Member ScriptMethod GetTask { $this.Task }
        $fake | Add-Member ScriptMethod NewTask { $service.NewTask(0) }
        $fake | Add-Member ScriptMethod RegisterTaskDefinition {
            param($name, $definition, $mode, $sid, $password, $logon)
            if ($this.Task -or $mode -ne 2 -or $password -or $logon -ne 2) { throw 'Unexpected task registration' }
            $this.Task = [pscustomobject]@{ Definition=$definition; Xml=$definition.XmlText; Enabled=$true }
        }
        $fake | Add-Member ScriptMethod DeleteTask { $this.Task = $null }
        function New-Object($ComObject) {
            if ($ComObject -ne 'Schedule.Service') { throw "Unexpected COM object $ComObject" }
            $fake
        }
        if ((Get-TwkStatus $item) -ne 'Not applied') { throw 'Missing task reported as applied' }
        Invoke-ManagedTweak $item
        Invoke-ManagedTweak $item
        if ((Get-TwkStatus $item) -ne 'Applied') { throw 'Sign-in task not recognized' }
        if (([xml]$fake.Task.Xml).Task.Principals.Principal.LogonType -ne 'S4U') { throw 'Expected a non-interactive desktop' }
        $fake.Task.Definition.Principal.LogonType = 3
        if ((Get-TwkStatus $item) -ne 'Partial') { throw 'Interactive task reported as applied' }
        $fake.Task.Definition.Principal.LogonType = 2
        $fake.Task.Enabled = $false
        if ((Get-TwkStatus $item) -ne 'Partial') { throw 'Disabled task reported as applied' }
        Invoke-ManagedTweak $item
        if (!$fake.Task.Enabled) { throw 'Disabled task not re-enabled' }

        # Exercise the actual command with all writes confined to the test key.
        $testRoot = "HKCU:\$base\pause"
        $path = "$testRoot\UX\Settings"
        $statusPath = "$testRoot\UpdatePolicy\Settings"
        New-Item $path -Force | Out-Null
        $command = ([xml]$fake.Task.Xml).Task.Actions.Exec.Arguments
        $command = $command.Replace('HKLM:\SOFTWARE\Microsoft\WindowsUpdate', $testRoot)
        if ($command -match 'HKLM' -or !$command.Contains($testRoot) -or $command -notmatch '(?s)-Command "([^"]*)"$') {
            throw 'Cannot isolate the pause command'
        }
        $pause = [scriptblock]::Create($Matches[1])
        & $pause
        $values = Get-ItemProperty $path
        $start = [datetimeoffset]$values.PauseUpdatesStartTime
        $end = [datetimeoffset]$values.PauseUpdatesExpiryTime
        if (($end - $start).TotalDays -ne 35 -or $end -le [datetimeoffset]::Now) { throw 'Invalid pause dates' }
        foreach ($kind in 'Feature','Quality') {
            if ($values."Pause$($kind)UpdatesStartTime" -ne $values.PauseUpdatesStartTime -or
                $values."Pause$($kind)UpdatesEndTime" -ne $values.PauseUpdatesExpiryTime) { throw "Invalid $kind pause" }
        }
        $dates = 'PauseFeatureUpdatesEndTime','PauseQualityUpdatesEndTime','PauseUpdatesExpiryTime'
        Remove-ItemProperty $path -Name $dates
        $manual = [datetime]::UtcNow.AddDays(2).ToString('o')
        foreach ($name in $dates) {
            Set-ItemProperty $path $name $manual
            & $pause
            if ((Get-ItemProperty $path).$name -ne $manual) { throw "Existing $name was extended" }
            Remove-ItemProperty $path $name
        }
        New-Item $statusPath -Force | Out-Null
        foreach ($flag in 'PausedFeatureStatus','PausedQualityStatus') {
            Set-ItemProperty $statusPath $flag 1
            & $pause
            if ((Get-ItemProperty $path).PauseUpdatesExpiryTime) { throw "Ignored active $flag" }
            Set-ItemProperty $statusPath $flag 2 # Windows has automatically resumed updates.
        }
        foreach ($name in $dates) {
            Set-ItemProperty $path $name '2000-01-01T00:00:00Z'
        }
        & $pause
        if ([datetimeoffset](Get-ItemProperty $path).PauseUpdatesExpiryTime -le [datetimeoffset]::Now) { throw 'Expired pause ignored' }

        $source = $fake.Task.Definition.RegistrationInfo.Source
        $fake.Task.Definition.RegistrationInfo.Source = 'unrelated'
        if ((Get-TwkStatus $item) -ne 'Conflict') { throw 'Foreign task missed' }
        foreach ($reset in $true,$false) {
            $failed = $false
            try { Invoke-ManagedTweak $item -Reset:$reset } catch { $failed = $true }
            if (!$failed -or !$fake.Task) { throw 'Foreign task modified' }
        }
        $fake.Task.Definition.RegistrationInfo.Source = $source
        Invoke-ManagedTweak $item -Reset
        Invoke-ManagedTweak $item -Reset
        if ($fake.Task) { throw 'Sign-in task still present after reset' }
    }
    foreach ($item in $items | Where-Object { !$_.Apply }) {
        if (!$item.CanReset -or !$item.Preview -or !$item.ResetPreview) { throw "Incomplete $($item.Id)" }
        if ($item.Id -in 'SettingsHome','PauseUpdatesAtLogon') { continue }
        if (!$item.Keys.Count -and !$item.Services.Count) { throw "Missing values for $($item.Id)" }
        if ($item.Id -eq 'ConsumerFeatures') {
            if ($item.Keys.path -notlike 'HKCU:\*' -or $item.Keys.values.Count -ne 8) { throw 'Expected eight per-user preferences' }
        }
        if ($item.Id -eq 'FirefoxPolicies') {
            $names = $item.Keys.values.name
            if ('Stories' -notin $names -or 'SponsoredStories' -notin $names) {
                throw 'Unexpected Firefox Home policies'
            }
        }
        $originalModes = @{}
        foreach ($svc in $item.Services) {
            $originalModes[$svc.name] = if ($svc.start -eq 'Manual') { 'Automatic' } else { 'Manual' }
            $services[$svc.name] = [pscustomobject]@{ StartType = $originalModes[$svc.name]; Status = 'Running' }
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
            $textInput.AllowTextInputSuggestionUpdate = 1
            if ((Get-TwkMenuRows @($item)) -notmatch 'Partial.*AllowTextInputSuggestionUpdate') { throw 'Missing text input mismatch' }
            $textInput.AllowTextInputSuggestionUpdate = 0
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
        if ($item.Id -eq 'Telemetry') {
            if ($textInput.AllowLinguisticDataCollection -ne 1 -or $null -ne $textInput.AllowTextInputSuggestionUpdate -or
                $textInput.Other -ne 7) { throw 'Text input policies not restored' }
            Invoke-TwkTextInput
            $textInput.AllowTextInputSuggestionUpdate = 1
            Invoke-TwkTextInput -Reset
            if ($textInput.AllowTextInputSuggestionUpdate -ne 1) { throw 'Later text input edit lost' }
        }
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
            if ($services[$svc.name].StartType -ne $originalModes[$svc.name]) { throw "Reset failed for $($svc.name)" }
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
                (Get-Item -LiteralPath "HKCU:\$base\backup\Twk").ValueCount -ne 0) { throw 'Preference restoration failed' }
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
Write-Host 'Menu IDs, ownership, registry apply, sign-in task, rerun, live status and reset passed.'
