. "$PSScriptRoot\..\..\helpers\registry-value.ps1"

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

# The suggestion preferences have unique DWORD names across their keys.
# Keep the first value across reapplications, including an explicit absence.
function Set-TwkPreference($Key, $Entry, $Backup, [switch]$Reset) {
    $name = $Entry.name
    $saved = $Backup.GetValue($name)
    if ($Reset) {
        if ($null -eq $saved) { return }
        if (Test-TwkValue $Key $Entry) {
            if ($saved -is [int]) { $Key.SetValue($name, $saved, 'DWord') }
            elseif ($saved -eq 'absent') { $Key.DeleteValue($name, $false) }
            else { throw "Invalid saved value for $name" }
        }
        $Backup.DeleteValue($name, $false)
        return
    }
    $current = $Key.GetValue($name)
    if ($null -ne $current -and $Key.GetValueKind($name) -ne 'DWord') {
        throw "Expected a DWORD for $name"
    }
    if ($null -eq $saved) { $Backup.SetValue($name, ($current ?? 'absent')) }
    $Key.SetValue($name, [int]$Entry.value, 'DWord')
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

function Set-TwkRegistry($Keys, [switch]$Reset, [string]$BackupKey) {
    foreach ($group in $Keys) {
        # Keep reading the original ConsumerFeatures backup format.
        if ($BackupKey) {
            $hive = [Microsoft.Win32.Registry]::CurrentUser
            $path = $group.path -replace '^HKCU:\\',''
            $key = if ($Reset) { $hive.OpenSubKey($path, $true) } else { $hive.CreateSubKey($path) }
            $backup = $null
            try {
                $backup = if ($Reset) { $hive.OpenSubKey($BackupKey, $true) } else { $hive.CreateSubKey($BackupKey) }
                if (!$backup) { continue }
                foreach ($entry in $group.values) { Set-TwkPreference $key $entry $backup -Reset:$Reset }
                $removeBackup = $Reset -and !$backup.ValueCount -and !$backup.SubKeyCount
            } finally {
                if ($key) { $key.Dispose() }
                if ($backup) { $backup.Dispose() }
            }
            if ($removeBackup) { $hive.DeleteSubKey($BackupKey, $false) }
            continue
        }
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

function Invoke-ManagedTweak($Item, [switch]$Reset) {
    $ErrorActionPreference = 'Stop'
    switch ($Item.Id) {
        'SettingsHome' { Set-SettingsHomeVisibility -Reset:$Reset }
        default {
            if ($Reset -and $Item.Id -eq 'Hibernation') {
                # Older versions recorded a different value, unrelated to powercfg's actual state.
                $null = Set-TrackedRegistryValue 'HKLM:\System\CurrentControlSet\Control\Session Manager\Power' HibernateEnabled -Area Twk -Reset
            }
            foreach ($service in $Item.Services) { Set-TwkService $service -Reset:$Reset }
            Set-TwkRegistry $Item.Keys -Reset:$Reset -BackupKey $Item.backupKey
            if ($Item.Id -eq 'Telemetry') { Invoke-TwkScheduledTasks -Reset:$Reset }
        }
    }
}
