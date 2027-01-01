# Compare live settings with the requested tweaks.
function Get-TwkState([bool[]]$Checks) {
    if (!$Checks.Count) { return 'Unavailable' }
    $matched = @($Checks -eq $true).Count
    if ($matched -eq $Checks.Count) { return 'Applied' }
    if ($matched) { return 'Partial' }
    return 'Not applied'
}

function Test-TwkAction($Item) {
    $Item.Id -in 'CleanupImage','RepairImage','ClearIconCache','RepairCodex'
}

function Test-TwkFirewall($Item) {
    $Item.Id -in 'FDM','OVD','Firefox','MullvadBrowser'
}

function Test-MenuCommands($Verbs) {
    foreach ($verb in $Verbs) {
        Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\$verb\command"
    }
}

function Get-TwkStatus($Item, $FirewallRules, $Details) {
    $ErrorActionPreference = 'Stop'
    try {
        $checks = switch ($Item.Id) {
            'PauseUpdatesAtLogon' { return Invoke-TwkPauseTask -Status }
            'GitMenu' {
                foreach ($parent in 'Directory','Directory\Background') {
                    foreach ($verb in 'git_gui','git_shell') {
                        !(Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\$parent\shell\$verb")
                    }
                }
            }
            'NeovimMenu' { Test-MenuCommands '*\shell\EditWithNeovim' }
            'OpenCodeMenu' { Test-MenuCommands 'Directory\shell\OpenWithOpenCode','Directory\Background\shell\OpenWithOpenCode' }
            'OwnershipMenu' { Test-MenuCommands '*\shell\TakeOwnership','Directory\shell\TakeOwnership','Drive\shell\runas' }
            'FirewallMenu' {
                $menu = 'exefile\shell\RegtwkFirewall\shell'
                Test-MenuCommands "$menu\01Allow","$menu\02Block","$menu\03Remove"
            }
            'SettingsHome' {
                foreach ($hive in 'HKLM','HKCU') {
                    $path = "$($hive):\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer"
                    if (!(Test-Path $path)) { continue }
                    $policy = (Get-Item $path).GetValue('SettingsPageVisibility')
                    if ($policy -like 'hide:*' -and 'home' -in ($policy.Substring(5) -split ';')) { return 'Applied' }
                }
                return 'Not applied'
            }
            default {
                if (Test-TwkAction $Item) { return 'Action' }
                if (Test-TwkFirewall $Item) {
                    if ($null -eq $FirewallRules) { return 'Unknown' }
                    $app = $Item.Id
                    $rules = @($FirewallRules | Where-Object Grouping -eq "twk-$app-Loopback")
                    if (!$rules.Count) { return 'Not applied' }
                    $groups = @($rules | Group-Object ApplicationName)
                    if ($app -eq 'OVD' -and $groups.Count -lt 5) { return 'Partial' }
                    foreach ($group in $groups) {
                        $active = @($group.Group | Where-Object { $_.Enabled -and $_.Action -eq 0 })
                        if (1 -notin $active.Direction -or 2 -notin $active.Direction) { return 'Partial' }
                    }
                    return 'Applied'
                }
                $telemetry = $Item.Id -eq 'Telemetry'
                if ($telemetry) {
                    Get-TwkTextInputStatus $Details
                    foreach ($task in (Invoke-TwkScheduledTasks -Status)) {
                        if (!$task.Disabled -and $null -ne $Details) { $Details.Add("Enabled task: $($task.Name)") }
                        $task.Disabled
                    }
                }
                foreach ($service in $Item.Services) {
                    $live = Get-Service -Name $service.name -ErrorAction SilentlyContinue
                    if (!$live) { continue }
                    if ($telemetry -and $null -ne $Details -and $live.StartType -ne $service.start) {
                        $Details.Add("$($service.name) startup: $($live.StartType)")
                    }
                    $live.StartType -eq $service.start
                    if ($service.name -eq 'DiagTrack' -and $live.StartType -eq 'Disabled') {
                        if ($null -ne $Details -and $live.Status -ne 'Stopped') { $Details.Add("DiagTrack: $($live.Status)") }
                        $live.Status -eq 'Stopped'
                    }
                }
                foreach ($group in $Item.Keys) {
                    $key = if (Test-Path -LiteralPath $group.path) { Get-Item -LiteralPath $group.path }
                    foreach ($entry in $group.values) {
                        $matchesValue = Test-TwkValue $key $entry
                        if ($telemetry -and !$matchesValue -and $null -ne $Details) {
                            $Details.Add("Expected $($group.path)\$($entry.name) = $($entry.value)")
                        }
                        $matchesValue
                    }
                }
            }
        }
        Get-TwkState @($checks)
    } catch {
        Write-Verbose "Unable to check $($Item.Name) - $_"
        'Unknown'
    }
}

function Get-TwkMenuRows($Items) {
    try {
        $rules = @((New-Object -ComObject HNetCfg.FwPolicy2).Rules | Where-Object Grouping -like 'twk-*-Loopback')
    } catch { $rules = $null }
    foreach ($item in $Items) {
        $details = [System.Collections.Generic.List[string]]::new()
        $state = Get-TwkStatus $item $rules $details
        if ($state -ne 'Partial') { $details.Clear() }
        $item | Add-Member -NotePropertyName StatusDetails -NotePropertyValue $details -Force
        $suffix = if ($details.Count) { "  ($($details -join ', '))" }
        '{0}  {1,-13}  {2}{3}' -f $item.Number, "[$state]", $item.Name, $suffix
    }
}
