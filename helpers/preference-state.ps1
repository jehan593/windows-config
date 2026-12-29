# Also loaded by the Windows PowerShell 5.1 bootstrap. Machine state must
# never be restored from a user-writable file or from another user's hive.
function Open-PreferenceStore([string]$Area, [bool]$User, [switch]$Reset) {
    $root = if ($User) { [Microsoft.Win32.Registry]::CurrentUser } else { [Microsoft.Win32.Registry]::LocalMachine }
    $path = "SOFTWARE\windows-config\Restore\$Area"
    if ($Reset) { return $root.OpenSubKey($path, $true) }
    return $root.CreateSubKey($path)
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
        $key = $hive.OpenSubKey($path, $true)
        $current = $null
        if ($key) { $current = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames') }
        $equal = [Collections.StructuralComparisons]::StructuralEqualityComparer
        if (!$Reset -and $null -ne $current -and $key.GetValueKind($Name) -eq $Type -and
            $equal.Equals($current, $Value)) { return 'Current' }

        $store = Open-PreferenceStore $Area ($root -eq 'HKCU:') -Reset:$Reset
        if (!$store) { return 'Skipped' }
        $original = $store.GetValue("+$id", $null, 'DoNotExpandEnvironmentNames')
        $absent = $null -ne $store.GetValue("-$id")
        if ($Reset) {
            if (!$absent -and $null -eq $original) { return 'Skipped' }
            $applied = $store.GetValue("=$id", $null, 'DoNotExpandEnvironmentNames')
            if ($null -eq $applied) { throw "Missing applied value for $id" }
            $matchesTarget = $null -ne $current -and $key.GetValueKind($Name) -eq $store.GetValueKind("=$id") -and
                $equal.Equals($current, $applied)
            if ($matchesTarget) {
                if ($BeforeWrite) { & $BeforeWrite $original }
                if ($machinePath -and ($absent -or $store.GetValueKind("+$id") -eq 'String')) {
                    [Environment]::SetEnvironmentVariable($Name, $original, 'Machine')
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
            if ($null -eq $current) { $store.SetValue("-$id", 1, 'DWord') }
            else { $store.SetValue("+$id", $current, $key.GetValueKind($Name)) }
        }
        if (!$key) {
            if ($path -like '*\InprocServer32') { $store.SetValue("key:$id", 1, 'DWord') }
            $key = $hive.CreateSubKey($path)
        }
        $store.SetValue("=$id", $Value, $Type)
        if ($BeforeWrite) { & $BeforeWrite $Value }
        if ($machinePath) { [Environment]::SetEnvironmentVariable($Name, $Value, 'Machine') }
        else { $key.SetValue($Name, $Value, $Type) }
        return 'Succeeded'
    } finally {
        if ($key) { $key.Dispose() }
        if ($store) { $store.Dispose() }
    }
}
