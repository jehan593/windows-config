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

function Set-TwkRegistry($Keys, [switch]$Reset) {
    foreach ($group in $Keys) {
        $root, $path = $group.path -split '\\', 2
        $hive = switch ($root) {
            'HKLM:' { [Microsoft.Win32.Registry]::LocalMachine }
            'HKCU:' { [Microsoft.Win32.Registry]::CurrentUser }
            'Registry::HKEY_USERS' { [Microsoft.Win32.Registry]::Users }
            default { throw "Unexpected registry hive $root" }
        }
        $key = if ($Reset) { $hive.OpenSubKey($path, $true) } else { $hive.CreateSubKey($path) }
        if (!$key) { continue }
        try {
            foreach ($entry in $group.values) {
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
        } finally { $key.Dispose() }
        if ($remove) { $hive.DeleteSubKey($path) }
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
            Set-TwkRegistry $Item.Keys -Reset:$Reset
            if ($Item.Id -eq 'Telemetry') { Invoke-TwkScheduledTasks -Reset:$Reset }
        }
    }
}
