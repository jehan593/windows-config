. "$PSScriptRoot\..\..\helpers\registry-value.ps1"

function Get-ManagedTweaks {
    $items = Get-Content "$PSScriptRoot\managed.json" -Raw | ConvertFrom-Json
    foreach ($item in $items) {
        $preview = switch ($item.id) {
            '15' { 'Stop DiagTrack and disable its startup.' }
            '16' { 'Disable nine optional telemetry, feedback, Maps and Office tasks. Track previously enabled tasks for reset.' }
            '26' { 'Hide Home while preserving other hidden Settings pages.' }
            default {
                foreach ($key in $item.keys) {
                    $values = foreach ($v in $key.values) {
                        if ($v.type -eq 'Json') { "$($v.name) (JSON)" } else { "$($v.name)=$($v.value)" }
                    }
                    "$($key.path)  $($values -join ', ')"
                }
            }
        }
        $undo = switch ($item.id) {
            '15' { 'Set DiagTrack startup to Automatic and start the service.' }
            '16' { 'Enable only tasks recorded by windows-config.' }
            '26' { 'Remove Home from the list of hidden Settings pages.' }
            '29' { 'Set Num Lock to off for sign-in and the current user.' }
            '35' { 'Restore the menu and mouse hover delays to 400 ms.' }
            default { 'Remove the registry values listed for this tweak, including manual changes.' }
        }
        [pscustomobject]@{
            Id=$item.id; Name=$item.name; CanReset=$true; Keys=$item.keys
            Preview=@($preview); ResetPreview=@($undo)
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
