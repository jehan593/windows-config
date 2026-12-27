# ==============================================================================
# WINDOWS TWEAKS
# ==============================================================================
param(
    [switch]$Reset
)

$ConfigPath = $env:WINDOWS_CONFIG_PATH
. "$ConfigPath\helpers\dep-checker.ps1"
. "$PSScriptRoot\twk\actions.ps1"
. "$PSScriptRoot\twk\managed.ps1"
. "$PSScriptRoot\twk\status.ps1"
. "$PSScriptRoot\twk\tweaks.ps1"

$missingDeps = @(_TestDependencies -Commands "gsudo", "fzf")
if ($missingDeps.Count -gt 0)
{
    Write-Host "Missing: $($missingDeps -join ', ')" -ForegroundColor Red
    return
}

$actionLabel = if ($Reset) { 'reset' } else { 'apply' }
$pool = if ($Reset) { @(Get-TwkTweaks | Where-Object { $_.CanReset }) } else { @(Get-TwkTweaks) }

if ($Reset -and $pool.Count -eq 0)
{
    Write-Host "No resettable tweaks defined." -ForegroundColor Yellow
    return
}

$items = Get-TwkMenuRows $pool
$selected = $items | fzf --exact --multi --reverse `
    --header "Windows Tweaks (Tab: multi-select, Enter: $actionLabel)"

if (-not $selected) { return }

$chosen = @()
foreach ($line in @($selected))
{
    $id = ($line -split '\s+', 2)[0]
    $match = $pool | Where-Object { $_.Id -eq $id } | Select-Object -First 1
    if ($match) { $chosen += $match }
}

if ($chosen.Count -eq 0) { return }

_Show-Preview -Items $chosen -IsReset:$Reset

if (-not (_Invoke-Confirm "Proceed with $actionLabel? [Y/n]")) {
    Write-Host "Cancelled." -ForegroundColor Yellow
    return
}

foreach ($t in $chosen | Where-Object { $_.Apply })
{
    Write-Host "`n[$($t.Id)] $($t.Name)" -ForegroundColor Blue
    if ($Reset) { & $t.Reset } else { & $t.Apply }
}

# Run all selected managed tweaks in one elevated PowerShell session.
$managed = @($chosen | Where-Object { !$_.Apply })
if ($managed.Count) {
    $options = @('-NoProfile', '-File', "$PSScriptRoot\twk\run-managed.ps1", '-Ids', ($managed.Id -join ','))
    if ($Reset) { $options += '-Reset' }
    gsudo.exe pwsh.exe @options
    if ($LASTEXITCODE) { Write-Warning 'Some tweaks could not be completed.' }
}
