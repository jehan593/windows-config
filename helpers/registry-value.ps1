function Set-SettingsHomeVisibility {
    param([switch]$Reset)

    $hives = if ($Reset) { 'HKLM','HKCU' } else { 'HKLM' }
    foreach ($hive in $hives) {
        $key = "$($hive):\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer"
        $policy = (Get-ItemProperty $key -ErrorAction SilentlyContinue).SettingsPageVisibility
        if ($policy -and $policy -notlike 'hide:*') {
            if ($Reset) { continue }
            throw 'An existing Settings allowlist controls this page.'
        }
        $pages = @(($policy -replace '^hide:', '') -split ';' | Where-Object { $_ })
        if ($Reset) {
            if ('home' -notin $pages) { continue }
            $pages = @($pages -ne 'home')
        } else {
            if ('home' -in $pages) { continue }
            $pages += 'home'
        }
        if ($pages.Count) {
            if (!(Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
            Set-ItemProperty $key -Name SettingsPageVisibility -Value ('hide:' + ($pages -join ';')) -Type String
        } else {
            Remove-ItemProperty $key -Name SettingsPageVisibility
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
