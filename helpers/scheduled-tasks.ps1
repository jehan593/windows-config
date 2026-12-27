param([switch]$Reset)

$targets = @(
    '\Microsoft\Office\Office Performance Monitor'
    '\Microsoft\Windows\Autochk\Proxy'
    '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator'
    '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip'
    '\Microsoft\Windows\Feedback\Siuf\DmClient'
    '\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload'
    '\Microsoft\Windows\Maps\MapsToastTask'
    '\Microsoft\Windows\PerformanceTrace\ShowFeedbackToast'
    '\Microsoft\Windows\Shell\FamilySafetyMonitor'
    '\Microsoft\Windows\Shell\FamilySafetyRefreshTask'
    '\Microsoft\Windows\Shell\ThemesSyncedImageDownload'
    '\Microsoft\Windows\Sustainability\SustainabilityTelemetry'
    '\Microsoft\Windows\Work Folders\Work Folders Logon Synchronization'
    '\Microsoft\Windows\Work Folders\Work Folders Maintenance Work'
    '\Microsoft\XblGameSave\XblGameSaveTask'
)

Write-Host "`n> Scheduled Tasks" -ForegroundColor Blue
$stateDir = Join-Path $env:ProgramData 'windows-config'
$stateFile = Join-Path $stateDir 'disabled-tasks.txt'
$saved = @(if (Test-Path -LiteralPath $stateFile) { Get-Content -LiteralPath $stateFile -ErrorAction Stop })
if ($Reset -and !$saved.Count) { return }
if (!$Reset) { New-Item -ItemType Directory -Path $stateDir -Force -ErrorAction Stop | Out-Null }

foreach ($task in Get-ScheduledTask) {
    $id = $task.TaskPath + $task.TaskName
    if ($id -notin $targets) { continue }
    try {
        if ($Reset) {
            if ($id -notin $saved) { continue }
            Enable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
            $saved = @($saved | Where-Object { $_ -ne $id })
        } elseif ($task.State -ne 'Disabled') {
            Disable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
            if ($id -notin $saved) {
                try { Add-Content -LiteralPath $stateFile -Value $id -ErrorAction Stop }
                catch {
                    Enable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
                    throw
                }
            }
        }
    } catch {
        Write-Warning "Failed to configure $id - $_"
    }
}

if ($Reset) {
    if ($saved.Count) { Set-Content -LiteralPath $stateFile -Value $saved }
    else { Remove-Item -LiteralPath $stateFile }
}
