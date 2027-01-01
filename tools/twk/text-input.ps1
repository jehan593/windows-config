param([switch]$RestoreTextInput)

# The policy result is readable without elevating the twk menu. Only write
# through the device policy provider, never to PolicyManager's registry cache.
function Get-TwkTextInputPolicies {
    $edition = Get-ItemPropertyValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' EditionID
    if ($edition -notmatch '^(Professional|Enterprise|Education|IoTEnterprise)') { return }
    foreach ($name in 'AllowLinguisticDataCollection','AllowTextInputSuggestionUpdate') {
        if (Test-Path -LiteralPath "HKLM:\SOFTWARE\Microsoft\PolicyManager\default\TextInput\$name") { $name }
    }
}

function Get-TwkTextInputStatus($Details) {
    $current = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\TextInput' -ErrorAction Ignore
    foreach ($name in Get-TwkTextInputPolicies) {
        $disabled = $current.$name -eq 0
        if (!$disabled -and $null -ne $Details) { $Details.Add("Expected TextInput/$name = 0") }
        $disabled
    }
}

function Set-TwkTextInputPolicies([switch]$Reset) {
    $ErrorActionPreference = 'Stop'
    $names = @(Get-TwkTextInputPolicies)
    if (!$names.Count) { return }
    $ns = 'root\cimv2\mdm\dmmap'
    $class = 'MDM_Policy_Config01_TextInput02'
    $config = Get-CimInstance -Namespace $ns -ClassName $class
    $store = Open-PreferenceStore TextInput $false -Reset:$Reset
    if (!$store) { return }
    try {
        $changes = @{}
        foreach ($name in $names) {
            $saved = $store.GetValue($name)
            $value = $config.$name
            if (!$Reset -and $value -ne 0) {
                $original = if ($null -eq $value) { 'Absent' } else { [string]$value }
                if ($null -eq $saved) { $store.SetValue($name, $original) }
                $changes[$name] = 0
            } elseif ($Reset -and $null -ne $saved) {
                if ($value -ne 0) { $store.DeleteValue($name); continue } # Keep later edits.
                if ($saved -notin 'Absent','1') { throw "Invalid saved TextInput/$name" }
                # Null clears just this override, leaving sibling policies intact.
                $changes[$name] = if ($saved -eq 'Absent') { $null } else { 1 }
            }
        }
        if ($changes.Count -and !$config) {
            $keys = @{ ParentID='./Vendor/MSFT/Policy/Config'; InstanceID='TextInput' }
            $null = New-CimInstance -Namespace $ns -ClassName $class -Property ($keys + $changes)
        } elseif ($changes.Count) {
            try { Set-CimInstance -InputObject $config -Property $changes }
            catch {
                # Removing the last override can return NotFound. Verify below.
                if (!$Reset -or $_.Exception.NativeErrorCode -ne 'NotFound') { throw }
            }
        }

        if ($changes.Count) { $config = Get-CimInstance -Namespace $ns -ClassName $class }
        if (!$Reset) { $result = Get-CimInstance -Namespace $ns -ClassName MDM_Policy_Result01_TextInput02 }
        foreach ($name in $names) {
            if ($changes.ContainsKey($name)) {
                if ($config.$name -ne $changes[$name]) { throw "Windows did not save TextInput/$name" }
                if ($Reset) { $store.DeleteValue($name) }
            }
            if (!$Reset -and $result.$name -ne 0) { throw "TextInput/$name is still allowed" }
        }
    } finally { $store.Dispose() }
}

# Device-scoped WMI Bridge operations require LocalSystem.
if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $env:PSModulePath = "$PSHOME\Modules"
    . "$PSScriptRoot\..\..\helpers\preference-state.ps1"
    Set-TwkTextInputPolicies -Reset:$RestoreTextInput
}
