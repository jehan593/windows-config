param([switch]$Reset, [switch]$Status)

$targets = @(
    '\Microsoft\Office\Office Performance Monitor'
    '\Microsoft\Windows\Autochk\Proxy'
    '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator'
    '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip'
    '\Microsoft\Windows\Feedback\Siuf\DmClient'
    '\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload'
    '\Microsoft\Windows\Maps\MapsToastTask'
    '\Microsoft\Windows\PerformanceTrace\ShowFeedbackToast'
    '\Microsoft\Windows\Sustainability\SustainabilityTelemetry'
)

if ($Status) {
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    foreach ($id in $targets) {
        try {
            $folder = $scheduler.GetFolder((Split-Path $id))
            $task = $folder.GetTask((Split-Path $id -Leaf))
            [pscustomobject]@{ Name = $id; Disabled = !$task.Enabled }
        } catch {
            # Missing folders and tasks are normal on some Windows editions.
            if ($_.Exception.GetBaseException().HResult -notin -2147024894,-2147024893) { throw }
        }
    }
    return
}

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
            continue
        }
        if ($task.State -eq 'Disabled') { continue }
        Disable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
        if ($id -in $saved) { continue }
        try { Add-Content -LiteralPath $stateFile -Value $id -ErrorAction Stop }
        catch {
            Enable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
            throw
        }
    } catch {
        Write-Warning "Failed to configure $id - $_"
    }
}

if ($Reset) {
    if ($saved.Count) { Set-Content -LiteralPath $stateFile -Value $saved }
    else { Remove-Item -LiteralPath $stateFile }
}
