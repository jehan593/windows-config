# Also loaded by the Windows PowerShell 5.1 bootstrap. Machine state must
# never be restored from a user-writable file or from another user's hive.
function Open-PreferenceStore([string]$Area, [bool]$User, [switch]$Reset) {
    $root = if ($User) { [Microsoft.Win32.Registry]::CurrentUser } else { [Microsoft.Win32.Registry]::LocalMachine }
    $path = "SOFTWARE\windows-config\Restore\$Area"
    if ($Reset) { return $root.OpenSubKey($path, $true) }
    return $root.CreateSubKey($path)
}

function Get-DesktopView {
    # SWC_DESKTOP, SWFO_NEEDDISPATCH. Explorer saves the live view at sign-out.
    $hwnd = 0
    $windows = (New-Object -ComObject Shell.Application).Windows()
    $view = $windows.FindWindowSW(0, $null, 8, [ref]$hwnd, 1).Document
    if ($view.IconSize -le 0) { throw 'Cannot read the signed-in Explorer desktop.' }
    return ,$view
}

function Set-EnvironmentPreference($Name, $Value, [EnvironmentVariableTarget]$Target) {
    # PowerShell converts $null to an empty string for a string parameter.
    # SetEnvironmentVariable needs a real null to delete an absent original.
    if ($null -eq $Value) { $Value = [NullString]::Value }
    [Environment]::SetEnvironmentVariable($Name, $Value, $Target)
}

function Remove-NotificationIconPromotion($Key) {
    $Key.DeleteValue('IsPromoted', $false)
    # Explorer can write DWORD 0 back as it unpins the icon. Only clear that
    # response when restoring an originally absent value.
    for ($i = 0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 25
        $value = $Key.GetValue('IsPromoted')
        if ($null -eq $value) { continue }
        if ([object]::Equals($value, 0)) { $Key.DeleteValue('IsPromoted', $false) }
        break
    }
}

# Save native registry types (including unexpanded strings and byte arrays).
# The prefix distinguishes an absent value from an existing empty string.
function Set-TrackedRegistryValue {
    param(
        [string]$RegPath, [string]$Name, [string]$Type, $Value,
        [ValidateSet('Setup','Twk')][string]$Area = 'Setup',
        [switch]$Reset, [scriptblock]$BeforeWrite
    )
    $ErrorActionPreference = 'Stop'
    $root, $path = $RegPath -split '\\', 2
    $hive = switch ($root) {
        'HKLM:' { [Microsoft.Win32.Registry]::LocalMachine }
        'HKCU:' { [Microsoft.Win32.Registry]::CurrentUser }
        'Registry::HKEY_USERS' { [Microsoft.Win32.Registry]::Users }
        default { throw "Unexpected registry hive $root" }
    }
    if ($Name -eq '(Default)') { $Name = '' }
    $id = "$RegPath|$Name"
    $machinePath = $RegPath -eq 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -and $Name -eq 'WINDOWS_CONFIG_PATH'
    $key = $store = $null
    try {
        # Skip untracked entries (including old paths) before opening the live target.
        if ($Reset) {
            $store = Open-PreferenceStore $Area ($root -eq 'HKCU:') -Reset
            if (!$store -or ($null -eq $store.GetValue("+$id") -and $null -eq $store.GetValue("-$id"))) { return 'Skipped' }
        }
        $key = $hive.OpenSubKey($path, $true)
        $current = $null
        if ($key) { $current = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames') }
        $desktop = $null
        if ($id -eq 'HKCU:\Software\Microsoft\Windows\Shell\Bags\1\Desktop|IconSize') {
            $desktop = Get-DesktopView
            $BeforeWrite = {
                param($size)
                if ($null -eq $size) { return }
                $desktop.IconSize = [int]$size
                if ($desktop.IconSize -ne $size) { throw 'Explorer did not apply the desktop icon size.' }
            }
        }
        $equal = [Collections.StructuralComparisons]::StructuralEqualityComparer
        if (!$Reset -and $null -ne $current -and $key.GetValueKind($Name) -eq $Type -and
            $equal.Equals($current, $Value) -and (!$desktop -or $desktop.IconSize -eq $Value)) { return 'Current' }

        if (!$Reset) { $store = Open-PreferenceStore $Area ($root -eq 'HKCU:') }
        $original = $store.GetValue("+$id", $null, 'DoNotExpandEnvironmentNames')
        $absent = $null -ne $store.GetValue("-$id")
        if ($Reset) {
            $applied = $store.GetValue("=$id", $null, 'DoNotExpandEnvironmentNames')
            if ($null -eq $applied) { throw "Missing applied value for $id" }
            $matchesTarget = $null -ne $current -and $key.GetValueKind($Name) -eq $store.GetValueKind("=$id") -and
                $equal.Equals($current, $applied) -and (!$desktop -or $desktop.IconSize -eq $applied)
            if ($matchesTarget) {
                if ($BeforeWrite) { & $BeforeWrite $original }
                if ($machinePath -and ($absent -or $store.GetValueKind("+$id") -eq 'String')) {
                    Set-EnvironmentPreference $Name $original Machine
                }
                elseif ($absent -and $Name -eq 'IsPromoted' -and $RegPath -like 'HKCU:\Control Panel\NotifyIconSettings\*') {
                    Remove-NotificationIconPromotion $key
                }
                elseif ($absent) { $key.DeleteValue($Name, $false) }
                else { $key.SetValue($Name, $original, $store.GetValueKind("+$id")) }
                if ($store.GetValue("key:$id") -and !$key.ValueCount -and !$key.SubKeyCount) {
                    $key.Dispose()
                    $key = $null
                    $hive.DeleteSubKey($path, $false)
                }
            }
            # A later manual edit supersedes this backup. Keep it on write failure.
            if ($absent) { $store.DeleteValue("-$id") }
            else { $store.DeleteValue("+$id") }
            $store.DeleteValue("=$id")
            $store.DeleteValue("key:$id", $false)
            if ($matchesTarget) { return 'Restored' }
            return 'Edited'
        }

        if (!$absent -and $null -eq $original) {
            if ($desktop) { $store.SetValue("+$id", [int]$desktop.IconSize, 'DWord') }
            elseif ($null -eq $current) { $store.SetValue("-$id", 1, 'DWord') }
            else { $store.SetValue("+$id", $current, $key.GetValueKind($Name)) }
        }
        if (!$key) {
            if ($path -like '*\InprocServer32') { $store.SetValue("key:$id", 1, 'DWord') }
            $key = $hive.CreateSubKey($path)
        }
        $store.SetValue("=$id", $Value, $Type)
        if ($BeforeWrite) { & $BeforeWrite $Value }
        if ($machinePath) { Set-EnvironmentPreference $Name $Value Machine }
        else { $key.SetValue($Name, $Value, $Type) }
        return 'Succeeded'
    } finally {
        if ($key) { $key.Dispose() }
        if ($store) { $store.Dispose() }
    }
}
