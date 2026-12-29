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

function Set-TwkRegistry($Keys, [switch]$Reset, [string]$BackupKey) {
    foreach ($group in $Keys) {
        $root, $path = $group.path -split '\\', 2
        $hive = switch ($root) {
            'HKLM:' { [Microsoft.Win32.Registry]::LocalMachine }
            'HKCU:' { [Microsoft.Win32.Registry]::CurrentUser }
            'Registry::HKEY_USERS' { [Microsoft.Win32.Registry]::Users }
            default { throw "Unexpected registry hive $root" }
        }
        $key = if ($Reset) { $hive.OpenSubKey($path, $true) } else { $hive.CreateSubKey($path) }
        $backup = $null
        try {
            if ($BackupKey) {
                $backup = if ($Reset) { $hive.OpenSubKey($BackupKey, $true) } else { $hive.CreateSubKey($BackupKey) }
                if (!$backup) { continue }
            } elseif (!$key) { continue }
            foreach ($entry in $group.values) {
                if ($backup) {
                    Set-TwkPreference $key $entry $backup -Reset:$Reset
                    continue
                }
                $name = if ($entry.name -eq '(Default)') { '' } else { $entry.name }
                $raw = $entry.value
                if ($Reset) {
                    if ($null -eq $entry.default) {
                        $key.DeleteValue($name, $false)
                        continue
                    }
                    $raw = $entry.default
                }
                $type, $value = ConvertTo-RegistryTypedValue $entry.type $raw $entry.name
                $key.SetValue($name, $value, $type)
            }
            $remove = $Reset -and $path -like '*\InprocServer32' -and !$key.ValueCount -and !$key.SubKeyCount
            $removeBackup = $Reset -and $backup -and !$backup.ValueCount -and !$backup.SubKeyCount
        } finally {
            if ($key) { $key.Dispose() }
            if ($backup) { $backup.Dispose() }
        }
        if ($remove) { $hive.DeleteSubKey($path) }
        if ($removeBackup) { $hive.DeleteSubKey($BackupKey, $false) }
    }
}

function Invoke-TwkScheduledTasks([switch]$Reset, [switch]$Status) {
    & "$PSScriptRoot\..\..\helpers\scheduled-tasks.ps1" -Reset:$Reset -Status:$Status
}

function Invoke-ManagedTweak($Item, [switch]$Reset) {
    $ErrorActionPreference = 'Stop'
    switch ($Item.Id) {
        'SettingsHome' { Set-SettingsHomeVisibility -Reset:$Reset }
        default {
            if ($Item.Id -eq 'Hibernation') {
                $mode = if ($Reset) { 'on' } else { 'off' }
                powercfg.exe /hibernate $mode
                if ($LASTEXITCODE) { throw "powercfg failed with exit code $LASTEXITCODE" }
            }
            foreach ($service in $Item.Services) {
                if (!(Get-Service -Name $service.name -ErrorAction SilentlyContinue)) { continue }
                $start = if ($Reset) { $service.default } else { $service.start }
                Set-Service -Name $service.name -StartupType $start
                if ($service.name -eq 'DiagTrack') {
                    if ($Reset) { Start-Service -Name DiagTrack }
                    else { Stop-Service -Name DiagTrack }
                }
            }
            Set-TwkRegistry $Item.Keys -Reset:$Reset -BackupKey $Item.backupKey
            if ($Item.Id -eq 'Telemetry') { Invoke-TwkScheduledTasks -Reset:$Reset }
        }
    }
}
