# Embed the action in Task Scheduler so an elevated task never runs a script
# from a writable checkout. Leave Windows' computed update policy status alone.
function Get-TwkPauseTaskAction {
    $pause = {
        $ErrorActionPreference = 'Stop'
        $root = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate'
        $statusPath = Join-Path $root 'UpdatePolicy\Settings'
        if (Test-Path -LiteralPath $statusPath) {
            $policy = Get-ItemProperty -LiteralPath $statusPath
            if ($policy.PausedFeatureStatus -eq 1 -or $policy.PausedQualityStatus -eq 1) { return }
        }
        $settings = Join-Path $root 'UX\Settings'
        $now = [datetime]::UtcNow
        $ux = Get-ItemProperty -LiteralPath $settings
        foreach ($expiry in $ux.PauseUpdatesExpiryTime,$ux.PauseFeatureUpdatesEndTime,$ux.PauseQualityUpdatesEndTime) {
            if ($expiry -and [datetimeoffset]$expiry -gt $now) { return }
        }

        $start = $now.ToString('u').Replace(' ', 'T')
        $end = $now.AddDays(35).ToString('u').Replace(' ', 'T')
        foreach ($name in 'PauseFeatureUpdatesStartTime','PauseQualityUpdatesStartTime','PauseUpdatesStartTime') {
            Set-ItemProperty -LiteralPath $settings -Name $name -Value $start
        }
        foreach ($name in 'PauseFeatureUpdatesEndTime','PauseQualityUpdatesEndTime','PauseUpdatesExpiryTime') {
            Set-ItemProperty -LiteralPath $settings -Name $name -Value $end
        }
    }
    '-NoProfile -NonInteractive -Command "' + $pause.ToString().Trim() + '"'
}

function Invoke-TwkPauseTask([switch]$Reset, [switch]$Status) {
    $ErrorActionPreference = 'Stop'
    $user = [Security.Principal.WindowsIdentity]::GetCurrent()
    $sid = $user.User.Value
    $name = "windows-config - Pause Windows Update - $sid"
    $source = 'windows-config/twk/PauseUpdatesAtLogon'
    # TASK_LOGON_S4U runs off the interactive desktop without storing a password.
    # Hiding the window from inside PowerShell would still flash a console at sign-in.
    $logonType = 2
    $exe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $arguments = Get-TwkPauseTaskAction
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    $folder = $scheduler.GetFolder('\')
    $task = try { $folder.GetTask($name) } catch {
        if ($_.Exception.GetBaseException().HResult -ne -2147024894) { throw }
    }
    if ($task) {
        $def = $task.Definition
        if ($def.RegistrationInfo.Source -ne $source) {
            if ($Status) { return 'Conflict' }
            throw "Another task already uses the name $name. Left it unchanged."
        }
        if ($Reset) {
            $folder.DeleteTask($name, 0)
            return
        }
        $xml = ([xml]$task.Xml).Task
        $trigger = $xml.Triggers.LogonTrigger
        $action = $xml.Actions.Exec
        $current = $def.Actions.Count -eq 1 -and $def.Triggers.Count -eq 1 -and
            $action.Command -eq $exe -and $action.Arguments -ceq $arguments.Replace("`r",'') -and
            $trigger.UserId -in $sid,$user.Name -and $trigger.Delay -eq 'PT5S' -and $trigger.Enabled -ne 'false' -and
            $xml.Principals.Principal.UserId -eq $sid -and $def.Principal.RunLevel -eq 1 -and $def.Principal.LogonType -eq $logonType -and
            !$def.Settings.DisallowStartIfOnBatteries -and !$def.Settings.StopIfGoingOnBatteries
        if ($Status) {
            if ($current -and $task.Enabled) { return 'Applied' }
            return 'Partial'
        }
        if (!$current) { throw 'Sign-in task has changed. Use twk -r to remove it before applying again.' }
        if (!$task.Enabled) { $task.Enabled = $true }
        return
    }
    if ($Status) { return 'Not applied' }
    if ($Reset) { return }

    $def = $scheduler.NewTask(0)
    $def.RegistrationInfo.Source = $source
    $def.RegistrationInfo.Description = 'Pause Windows Update for 35 days on sign-in unless already paused.'
    $def.Principal.UserId = $sid
    $def.Principal.LogonType = $logonType
    $def.Principal.RunLevel = 1 # Highest available, required for HKLM
    $def.Settings.DisallowStartIfOnBatteries = $false
    $def.Settings.StopIfGoingOnBatteries = $false
    $def.Settings.ExecutionTimeLimit = 'PT1M'
    $trigger = $def.Triggers.Create(9) # TASK_TRIGGER_LOGON
    $trigger.UserId = $sid
    $trigger.Delay = 'PT5S'
    $action = $def.Actions.Create(0) # TASK_ACTION_EXEC
    $action.Path = $exe
    $action.Arguments = $arguments
    # TASK_CREATE rejects a name collision.
    $null = $folder.RegisterTaskDefinition($name, $def, 2, $sid, $null, $logonType)
}
