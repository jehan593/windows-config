# Run in PowerShell 7 on Windows. Only write to a unique test subtree under HKCU.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\tools\twk\managed.ps1"
. "$PSScriptRoot\..\tools\twk\status.ps1"
. "$PSScriptRoot\..\tools\twk\tweaks.ps1"

$items = Get-TwkTweaks
if (($items.Id -join ',') -ne ((1..48 | ForEach-Object { '{0:00}' -f $_ }) -join ',')) {
    throw 'Unexpected or duplicate menu IDs'
}
$auto = Get-Content "$PSScriptRoot\..\registry\registry.json" -Raw | ConvertFrom-Json
$seen = @{}
foreach ($hive in 'HKLM','HKCU') {
    foreach ($key in $auto.$hive) {
        foreach ($v in $key.values) { $seen["$($hive):\$($key.path)|$($v.name)"] = 'setup' }
    }
}
$services = @{}
function Get-Service($Name) { $services[$Name] }
function Set-Service($Name, $StartupType) { $services[$Name].StartType = $StartupType }
function powercfg.exe($option, $mode) {
    if ($option -ne '/hibernate') { throw 'Unexpected power option' }
    $script:hibernate = $mode
    $script:LASTEXITCODE = 0
}
$base = "Software\windows-config-twk-test-$([guid]::NewGuid())"
try {
    foreach ($item in $items | Select-Object -Skip 13) {
        if (!$item.CanReset -or !$item.Preview -or !$item.ResetPreview) { throw "Incomplete $($item.Id)" }
        if ($item.Id -in '15','16','24') { continue }
        if (!$item.Keys.Count -and !$item.Services.Count) { throw "Missing values for $($item.Id)" }
        foreach ($svc in $item.Services) {
            $services[$svc.name] = [pscustomobject]@{ StartType = $svc.default }
        }
        $i = 0
        foreach ($key in $item.Keys) {
            foreach ($v in $key.values) {
                $id = "$($key.path)|$($v.name)"
                if ($seen.ContainsKey($id)) { throw "Duplicate owner for $id" }
                $seen[$id] = $item.Id
            }
            $key.path = "HKCU:\$base\$($item.Id)\$i"
            if ($item.Id -eq '23') { $key.path += '\InprocServer32' }
            $i++
        }
        if ((Get-TwkStatus $item) -ne 'Not applied') { throw "Initial state $($item.Id)" }
        Invoke-ManagedTweak $item
        Invoke-ManagedTweak $item
        if ($item.Id -eq '37' -and $hibernate -ne 'off') { throw 'Hibernation still enabled' }
        if ((Get-TwkStatus $item) -ne 'Applied') { throw "Apply failed $($item.Id)" }
        if ($item.Id -eq '28') {
            $path = $item.Keys[0].path
            Set-ItemProperty $path AIModeSettings 42
            New-ItemProperty $path OtherPolicy -Value 1 -PropertyType DWord | Out-Null
            if ((Get-TwkStatus $item) -ne 'Partial') { throw 'Partial state missing' }
        }
        Invoke-ManagedTweak $item -Reset
        if ($item.Id -eq '37' -and $hibernate -ne 'on') { throw 'Hibernation not restored' }
        foreach ($svc in $item.Services) {
            if ($services[$svc.name].StartType -ne $svc.default) { throw "Reset failed for $($svc.name)" }
        }
        if ((Get-TwkStatus $item) -ne 'Not applied') { throw "Reset failed $($item.Id)" }
        if ($item.Id -eq '28') {
            $remaining = Get-ItemProperty $path
            if ($remaining.OtherPolicy -ne 1 -or $null -ne $remaining.AIModeSettings) { throw 'Incorrect reset scope' }
        }
    }
} finally {
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($base, $false)
}
Write-Host 'Menu IDs, ownership, registry apply, rerun, live status and reset passed.'
