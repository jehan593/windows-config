. "$PSScriptRoot\..\..\helpers\registry-value.ps1"

function Get-ManagedTweaks {
    $items = Get-Content "$PSScriptRoot\managed.json" -Raw | ConvertFrom-Json
    foreach ($item in $items) {
        [pscustomobject]@{
            Id=$item.id; Name=$item.name; CanReset=$true; Keys=$item.keys
            Preview=$item.preview; ResetPreview=@($item.resetPreview)
        }
    }
}

function Test-TwkValue($Key, $Entry) {
    $name = if ($Entry.name -eq '(Default)') { '' } else { $Entry.name }
    if (!$Key -or $name -notin $Key.GetValueNames()) { return $false }
    $type, $value = ConvertTo-RegistryTypedValue $Entry.type $Entry.value $Entry.name
    return ($Key.GetValueKind($name) -eq $type -and $Key.GetValue($name) -ceq $value)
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

function Invoke-ManagedTweak($Item, [switch]$Reset) {
    $ErrorActionPreference = 'Stop'
    switch ($Item.Id) {
        '15' {
            if ($Reset) {
                Set-Service -Name DiagTrack -StartupType Automatic
                Start-Service -Name DiagTrack
            } else {
                Set-Service -Name DiagTrack -StartupType Disabled
                Stop-Service -Name DiagTrack
            }
        }
        '16' { & "$PSScriptRoot\..\..\helpers\scheduled-tasks.ps1" -Reset:$Reset }
        '26' { Set-SettingsHomeVisibility -Reset:$Reset }
        default { Set-TwkRegistry $Item.Keys -Reset:$Reset }
    }
}
