param([Parameter(Mandatory)][string]$Ids, [switch]$Reset)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\managed.ps1"
. "$PSScriptRoot\tweaks.ps1"
$items = Get-TwkTweaks | Where-Object { !$_.Apply }
$failed = $false
foreach ($id in $Ids.Split(',')) {
    $item = $items | Where-Object Id -eq $id
    if (!$item) { throw "Unknown tweak $id" }
    Write-Host "[$($item.Number)] $($item.Name)" -ForegroundColor Blue
    try { Invoke-ManagedTweak $item -Reset:$Reset }
    catch {
        Write-Warning "Failed to configure $($item.Name) - $_"
        $failed = $true
    }
}
if ($failed) { exit 1 }
