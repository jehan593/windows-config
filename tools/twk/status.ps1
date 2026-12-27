# Compare live configuration, including tweaks applied by earlier setup versions.
function Get-TwkState([bool[]]$Checks) {
    if (!$Checks.Count) { return 'Unavailable' }
    $matched = @($Checks -eq $true).Count
    if ($matched -eq $Checks.Count) { return 'Applied' }
    if ($matched) { return 'Partial' }
    return 'Not applied'
}

function Test-TwkAction($Item) {
    $Item.Id -in '01','02','03','04'
}

function Test-MenuCommands($Verbs) {
    foreach ($verb in $Verbs) {
        Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\$verb\command"
    }
}

function Get-TwkStatus($Item, $FirewallRules) {
    $ErrorActionPreference = 'Stop'
    try {
        $checks = switch ($Item.Id) {
            '05' {
                foreach ($parent in 'Directory','Directory\Background') {
                    foreach ($verb in 'git_gui','git_shell') {
                        !(Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\$parent\shell\$verb")
                    }
                }
            }
            '06' { Test-MenuCommands '*\shell\EditWithNeovim' }
            '07' { Test-MenuCommands 'Directory\shell\OpenWithOpenCode','Directory\Background\shell\OpenWithOpenCode' }
            '08' { Test-MenuCommands '*\shell\TakeOwnership','Directory\shell\TakeOwnership','Drive\shell\runas' }
            '09' {
                $menu = 'exefile\shell\RegtwkFirewall\shell'
                Test-MenuCommands "$menu\01Allow","$menu\02Block","$menu\03Remove"
            }
            '15' {
                $service = Get-Service -Name DiagTrack
                if ($service.StartType -ne 'Disabled') { return 'Not applied' }
                if ($service.Status -ne 'Stopped') { return 'Partial' }
                return 'Applied'
            }
            '16' { & "$PSScriptRoot\..\..\helpers\scheduled-tasks.ps1" -Status }
            '24' {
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
                if ($Item.Id -in '10','11','12','13') {
                    if ($null -eq $FirewallRules) { return 'Unknown' }
                    $app = @('FDM','OVD','Firefox','MullvadBrowser')[[int]$Item.Id - 10]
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
                foreach ($service in $Item.Services) {
                    $live = Get-Service -Name $service.name -ErrorAction SilentlyContinue
                    if ($live) { $live.StartType -eq $service.start }
                }
                foreach ($group in $Item.Keys) {
                    $key = if (Test-Path -LiteralPath $group.path) { Get-Item -LiteralPath $group.path }
                    foreach ($entry in $group.values) { Test-TwkValue $key $entry }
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
        $state = Get-TwkStatus $item $rules
        '{0}  {1,-13}  {2}' -f $item.Id, "[$state]", $item.Name
    }
}
