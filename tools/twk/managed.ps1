. "$PSScriptRoot\..\..\helpers\registry-value.ps1"
. "$PSScriptRoot\pause-updates.ps1"
. "$PSScriptRoot\text-input.ps1"

function Get-ManagedTweaks {
    Get-Content "$PSScriptRoot\managed.json" -Raw | ConvertFrom-Json |
        Add-Member -NotePropertyName CanReset -NotePropertyValue $true -PassThru
}

function Test-TwkValue($Key, $Entry) {
    $name = if ($Entry.name -eq '(Default)') { '' } else { $Entry.name }
    $current = if ($Key) { $Key.GetValue($name) }
    if ($null -eq $current) { return $false }
    $type, $value = ConvertTo-RegistryTypedValue $Entry.type $Entry.value $Entry.name
    return ($Key.GetValueKind($name) -eq $type -and $current -ceq $value)
}

function Set-SessionNumLock($Indicators) {
    # Windows writes the live keyboard state back to HKCU at sign-out.
    if ($null -eq $Indicators -or [Diagnostics.Process]::GetCurrentProcess().SessionId -eq 0) { return }
    $wanted = [bool]([uint32]$Indicators -band 2)
    Add-Type -AssemblyName System.Windows.Forms
    if ([Windows.Forms.Control]::IsKeyLocked('NumLock') -eq $wanted) { return }
    if (!('Twk.Keyboard' -as [type])) {
        Add-Type -Namespace Twk -Name Keyboard -MemberDefinition '
            [DllImport("user32.dll")]
            public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr info);'
    }
    # VK_NUMLOCK, scan code 0x45, extended key down then up.
    [Twk.Keyboard]::keybd_event(0x90, 0x45, 1, 0)
    [Twk.Keyboard]::keybd_event(0x90, 0x45, 3, 0)
    for ($i=0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 50
        [Windows.Forms.Application]::DoEvents()
        if ([Windows.Forms.Control]::IsKeyLocked('NumLock') -eq $wanted) { return }
    }
    throw 'Windows did not confirm the Num Lock change.'
}

function Set-TwkRegistry($Keys, [switch]$Reset) {
    foreach ($group in $Keys) {
        foreach ($entry in $group.values) {
            $type, $value = ConvertTo-RegistryTypedValue $entry.type $entry.value $entry.name
            $before = $null
            if ($entry.name -eq 'HibernateEnabled') {
                # powercfg changes the value itself. Save it before calling powercfg.
                $before = {
                    param($setting)
                    if ($null -eq $setting) { return }
                    $mode = if ($setting -eq 0) { 'off' } else { 'on' }
                    powercfg.exe /hibernate $mode
                    if ($LASTEXITCODE) { throw "powercfg failed with exit code $LASTEXITCODE" }
                }
            }
            if ($entry.name -eq 'InitialKeyboardIndicators' -and $group.path -eq 'HKCU:\Control Panel\Keyboard') {
                $before = { param($setting) Set-SessionNumLock $setting }
            }
            $result = Set-TrackedRegistryValue $group.path $entry.name $type $value -Area Twk -Reset:$Reset -BeforeWrite $before
            if ($Reset -and $result -eq 'Edited') { Write-Host "Kept later change to $($entry.name)" }
        }
    }
}

function Set-TwkService($Service, [switch]$Reset) {
    $ErrorActionPreference = 'Stop'
    $name = $Service.name
    $live = Get-Service -Name $name -ErrorAction SilentlyContinue
    if (!$live) { return }
    $current = if ($live.StartType -eq 'Automatic' -and $live.DelayedAutoStart) { 'AutomaticDelayedStart' } else { [string]$live.StartType }
    $stop = $name -eq 'DiagTrack' -and $live.Status -eq 'Running'
    if (!$Reset -and $current -eq $Service.start -and !$stop) { return }

    $store = Open-PreferenceStore Services $false -Reset:$Reset
    if (!$store) { return }
    try {
        $saved = $store.GetValue($name)
        if ($Reset) {
            if ($null -eq $saved) { return }
            if ($saved -notmatch '^(AutomaticDelayedStart|Automatic|Manual|Disabled):(True|False|Pending)$') {
                throw "Invalid saved service state for $name"
            }
            $original, $restart = $saved.Split(':')
            if ($current -eq $Service.start) {
                if ($restart -eq 'True') {
                    $store.SetValue($name, "$($original):Pending")
                    $restart = 'Pending'
                }
                Set-Service -Name $name -StartupType $original
            }
            # If starting fails after restoring the mode, a retry can still start it.
            if ($name -eq 'DiagTrack' -and $restart -eq 'Pending' -and $live.Status -eq 'Stopped' -and
                $original -ne 'Disabled' -and $current -in $Service.start, $original) {
                Start-Service -Name $name
            }
            $store.DeleteValue($name)
        } else {
            if ($null -eq $saved) { $store.SetValue($name, "$($current):$stop") }
            if ($current -ne $Service.start) { Set-Service -Name $name -StartupType $Service.start }
            if ($stop) { Stop-Service -Name $name }
        }
    } finally { $store.Dispose() }
}

function Invoke-TwkScheduledTasks([switch]$Reset, [switch]$Status) {
    & "$PSScriptRoot\..\..\helpers\scheduled-tasks.ps1" -Reset:$Reset -Status:$Status
}

function Invoke-TwkTextInput([switch]$Reset) {
    if (!(Get-TwkTextInputPolicies)) { return }
    $shell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $options = @('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File',"$PSScriptRoot\text-input.ps1")
    if ($Reset) { $options += '-RestoreTextInput' }
    gsudo.exe --loglevel Error --direct --system $shell @options
    if ($LASTEXITCODE) { throw "Failed to configure text input policies (exit $LASTEXITCODE)" }
}

function Invoke-ManagedTweak($Item, [switch]$Reset) {
    $ErrorActionPreference = 'Stop'
    switch ($Item.Id) {
        'SettingsHome' { Set-SettingsHomeVisibility -Reset:$Reset }
        'PauseUpdatesAtLogon' { Invoke-TwkPauseTask -Reset:$Reset }
        default {
            foreach ($service in $Item.Services) { Set-TwkService $service -Reset:$Reset }
            Set-TwkRegistry $Item.Keys -Reset:$Reset
            if ($Item.Id -eq 'Telemetry') {
                Invoke-TwkScheduledTasks -Reset:$Reset
                Invoke-TwkTextInput -Reset:$Reset
            }
        }
    }
}
