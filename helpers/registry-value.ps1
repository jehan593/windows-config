. "$PSScriptRoot\preference-state.ps1"

function Set-SettingsHomeVisibility([switch]$Reset) {
    $path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'
    if ($Reset) {
        $null = Set-TrackedRegistryValue $path SettingsPageVisibility -Area Twk -Reset
        return
    }
    $policy = (Get-ItemProperty -LiteralPath $path -ErrorAction SilentlyContinue).SettingsPageVisibility
    if ($policy -and $policy -notlike 'hide:*') {
        throw 'An existing Settings allowlist controls this page.'
    }
    $pages = @(($policy -replace '^hide:', '') -split ';' | Where-Object { $_ })
    if ('home' -in $pages) { return }
    $pages += 'home'
    $target = 'hide:' + ($pages -join ';')
    $null = Set-TrackedRegistryValue $path SettingsPageVisibility String $target -Area Twk
}

function Set-StartSettingsShortcut([switch]$Reset) {
    $path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Start'
    if ($Reset) { return Set-TrackedRegistryValue $path VisiblePlaces -Reset }
    $places = [byte[]](Get-ItemProperty -LiteralPath $path -ErrorAction Stop).VisiblePlaces
    $settingsId = ([guid]'52730886-51AA-4243-9F7B-2776584659D4').ToByteArray()
    if ($places -and [Convert]::ToHexString($places).Contains([Convert]::ToHexString($settingsId))) { return 'Current' }
    Set-TrackedRegistryValue $path VisiblePlaces Binary ([byte[]]($places + $settingsId))
}

function Set-NotificationIconPreferences([switch]$Reset) {
    $path = 'HKCU:\Control Panel\NotifyIconSettings'
    if (!(Test-Path -LiteralPath $path)) { return }
    foreach ($icon in Get-ChildItem -LiteralPath $path -ErrorAction Stop) {
        $exe = $icon.GetValue('ExecutablePath')
        if ($exe -like '*\SecurityHealthSystray.exe' -or
            ($exe -like '*\explorer.exe' -and ($icon.GetValue('IconGuid') -eq '{7820AE78-23E3-4229-82C1-E41CB67D5B9C}' -or $icon.GetValue('UID') -eq 1124))) {
            $null = Set-TrackedRegistryValue "$path\$($icon.PSChildName)" IsPromoted DWord 1 -Reset:$Reset
        }
    }
}

# ==============================================================================
# REGISTRY VALUE TYPE CONVERSION
# ==============================================================================
function ConvertTo-RegistryTypedValue
{
    param(
        [Parameter(Mandatory)][string]$Type,
        [Parameter(Mandatory)][AllowEmptyString()]$RawValue,
        [Parameter(Mandatory)][string]$EntryName
    )

    switch ($Type)
    {
        'DWord'  { return 'DWord', ([int]$RawValue) }
        'QWord'  { return 'QWord', ([long]$RawValue) }
        'Binary' { return 'Binary', ([Convert]::FromHexString($RawValue)) }
        'String' { return 'String', ([string]$RawValue) }
        'Json'   { return 'String', ($RawValue | ConvertTo-Json -Compress -Depth 10) }
        Default  { throw "Unknown registry value type '$Type' for entry '$EntryName'" }
    }
}
