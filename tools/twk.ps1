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
$pool = if ($Reset) {
    Get-TwkTweaks | Where-Object { $_.CanReset }
} else {
    Get-TwkTweaks
}

if ($Reset -and $pool.Count -eq 0)
{
    Write-Host "No resettable tweaks defined." -ForegroundColor Yellow
    return
}

$items = Get-TwkMenuRows $pool
$selected = $items | fzf --exact --multi --reverse `
    --header "Windows Tweaks (Tab: multi-select, Enter: $actionLabel)"

if (-not $selected) { return }

$selectedNumbers = foreach ($line in $selected) { ($line -split '\s+', 2)[0] }
$chosen = @($pool | Where-Object { $_.Number -in $selectedNumbers })

if ($chosen.Count -eq 0) { return }

if (!$Reset -and 'UtcClock' -in $chosen.Id) {
    $reply = Read-Host 'Windows time can shift after reboot. Is the hardware clock set to UTC? [y/N]'
    if ($reply -notmatch '^(y|yes)$') {
        Write-Host 'Skipping UTC hardware clock.' -ForegroundColor Yellow
        $chosen = @($chosen | Where-Object Id -ne UtcClock)
        if (!$chosen.Count) { return }
    }
}

_Show-Preview -Items $chosen -IsReset:$Reset

if (-not (_Invoke-Confirm "Proceed with ${actionLabel}? [Y/n]")) {
    Write-Host "Cancelled." -ForegroundColor Yellow
    return
}

foreach ($t in $chosen | Where-Object { $_.Apply })
{
    Write-Host "`n[$($t.Number)] $($t.Name)" -ForegroundColor Blue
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
