# Load setup functions only. No elevation, native package operations or machine changes.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
. "$root\helpers\packages.ps1"
. "$root\helpers\setup.ps1"
. "$root\helpers\reset-tools.ps1"
. "$root\helpers\registry-value.ps1"
$ast = [Management.Automation.Language.Parser]::ParseFile("$root\_setup.ps1", [ref]$null, [ref]$null)
$resetAst = [Management.Automation.Language.Parser]::ParseFile("$root\_reset.ps1", [ref]$null, [ref]$null)
$restore = $resetAst.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Restore-RegistryValues'}, $false)
. ([scriptblock]::Create($restore.Extent.Text))
foreach ($fn in $ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst]}, $false)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
$script:passed = 0
function Assert($condition, $message) {
    if (!$condition) { throw $message }
    $script:passed++
}

& {
    function Get-WingetApps { 'Present.App', 'Missing.App' }
    function Start-Sleep {}
    $calls = [Collections.Generic.List[string]]::new()
    function winget {
        $calls.Add("$args")
        $script:LASTEXITCODE = 0
        switch ($args[0]) {
            'export' {
                $script:export = $args[2]
                if ($brokenExport) { $script:LASTEXITCODE = 1; return }
                $ids = if ($complete) { Get-WingetApps } else { 'Present.App' }
                $packages = @($ids | ForEach-Object { @{PackageIdentifier=$_} })
                @{ Sources=@(@{ Packages=$packages }) } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:export
            }
            'list' {
                if ($args[2] -eq 'Missing.App') { $script:LASTEXITCODE = $codes.Dequeue() }
            }
            'install' { $script:LASTEXITCODE = $installCode }
        }
    }
    $complete = $true
    $rows = @(Invoke-SetupWinGet)
    Assert ($calls.Count -eq 1 -and ($rows.Status -join ',') -eq 'Present,Present') 'Full export should skip all other calls'
    Assert (!(Test-Path -LiteralPath $script:export)) 'Export file was left behind'
    $complete = $false
    $calls.Clear()
    $codes = [Collections.Generic.Queue[int]]::new([int[]]@(0))
    $rows = @(Invoke-SetupWinGet)
    Assert ($calls.Count -eq 2 -and $calls[1] -like 'list --id Missing.App --exact --source winget*' -and $rows[1].Status -eq 'Present') 'Export omission caused an install'
    $brokenExport = $true
    $calls.Clear()
    $codes = [Collections.Generic.Queue[int]]::new([int[]]@(42,42))
    $rows = @(Invoke-SetupWinGet)
    Assert ($calls.Count -eq 4 -and $rows[1].Status -eq 'Failed' -and !($calls -like 'install *')) 'Failed lookup caused an install or missed retry'
    $rows[1].Detail = 'Failed with spaces & symbols "ü"'
    $encoded = ConvertTo-WinGetReport $rows
    Assert ($encoded -match '^[A-Za-z0-9+/=]+$') 'Unsafe handoff argument'
    $received = @(ConvertFrom-WinGetReport $encoded)
    Assert ($received[1].Detail -ceq $rows[1].Detail -and $received[1].Status -eq 'Failed') 'Elevation lost the failure'
    $bad = $false
    try { ConvertFrom-WinGetReport (ConvertTo-WinGetReport $rows[0]) } catch { $bad = $true }
    Assert $bad 'Incomplete report accepted'
    $brokenExport = $false
    $calls.Clear()
    $codes = [Collections.Generic.Queue[int]]::new([int[]]@(42,0x8A150014))
    $installCode = 3010
    $rows = @(Invoke-SetupWinGet)
    Assert ($calls.Count -eq 4 -and $calls[-1] -like 'install --id Missing.App --exact --source winget *--no-upgrade*') 'Missing guarded install after retry'
    Assert ($rows[1].Status -eq 'Restart') 'Restart reported as install failure'
    foreach ($installCode in 0,0x8A150061,0x8A15010A,42) {
        $codes = [Collections.Generic.Queue[int]]::new([int[]]@(0x8A150014))
        $calls.Clear()
        $rows = @(Invoke-SetupWinGet)
        Assert ($calls.Count -eq 3 -and $rows[1].Status -eq (Get-WinGetOutcome $installCode install)) "Bad outcome or retry on $installCode"
    }
    Assert ((Get-WinGetOutcome 0x8A15010A install) -eq 'Failed') 'Restart prerequisite treated as installed'
}

& {
    function Get-PsModules { 'One','Two' }
    $seen = [Collections.Generic.List[string]]::new()
    function Get-Module($Name, [switch]$ListAvailable) {
        if ($local[$Name]) { [pscustomobject]@{Version=[version]$local[$Name]} }
    }
    function Find-Module($Name, $Repository) {
        $seen.Add("find $Repository $Name")
        if ($offline) { throw 'offline' }
        foreach ($n in $Name) {
            if ($remote[$n]) { [pscustomobject]@{ Name=$n; Version=$remote[$n] } }
        }
    }
    function Install-Module($Name, $Repository, $RequiredVersion, $Scope, [switch]$SkipPublisherCheck) {
        $seen.Add("install $Name $Repository $RequiredVersion $Scope $SkipPublisherCheck")
        if ($Name -eq $fail) { throw 'write denied' }
    }
    $local = @{One='1.9.0';Two='1.10.0'}
    $remote = @{One='1.10.0';Two='1.9.0'}
    $rows = @(Invoke-SetupModules)
    Assert (($rows.Status -join ',') -eq 'Succeeded,Current') 'Wrong numeric version order'
    Assert ($seen.Count -eq 2 -and $seen[0] -eq 'find PSGallery One Two') 'Gallery lookup was not batched'
    Assert ($seen[1] -eq 'install One PSGallery 1.10.0 CurrentUser False') 'Install lost version, repository or publisher check'
    $fail = 'One'
    $local.Remove('Two')
    $rows = @(Invoke-SetupModules)
    Assert ($rows[0].Status -eq 'Failed' -and $rows[0].Detail -like 'Update*write denied') 'Update failure labeled as check failure'
    Assert ($rows[1].Status -eq 'Succeeded') 'Failed update blocked new module'
    $remote.Remove('One')
    Assert ((Invoke-SetupModules)[0].Status -eq 'Warning') 'Missing result reported current'
    $offline = $true
    Assert (((Invoke-SetupModules).Status -join ',') -eq 'Warning,Failed') 'Offline results lost installed versus missing distinction'
}

$script:setupResults = [Collections.Generic.List[object]]::new()
$colors = @{Failed='Red';Succeeded='Green';Warning='Yellow';Current='Gray';Skipped='Yellow';Restart='Yellow'}
& {
    $calls = [Collections.Generic.List[string]]::new()
    function TestDism {
        $calls.Add("$args")
        $script:LASTEXITCODE = 0
    }
    $inventory = @(
        'Capability Identity : Hello.Face.20134~~~~0.0.1.0', 'State : Uninstall Pending'
        'Capability Identity : MathRecognizer~~~~0.0.1.0', 'State : Install Pending'
        'Capability Identity : OpenSSH.Server~~~~0.0.1.0', 'State : Installed'
        'Capability Identity : App.StepsRecorder~~~~0.0.1.0', 'State : Not Present'
    )
    Invoke-CapabilityRemoval $inventory TestDism 6>$null
    Assert (!$calls.Count -and ($script:setupResults.Status -join ',') -eq 'Restart,Restart') 'Pending changes must report a restart without another removal'
    Assert ($script:setupResults[0].Name -eq 'Hello.Face' -and $script:setupResults[0].Detail -eq 'Uninstall Pending') 'Lost pending removal details'
    $script:setupResults.Clear()
    Invoke-CapabilityRemoval ($inventory -replace '(Uninstall|Install) Pending','Not Present') TestDism 6>$null
    Assert (!$calls.Count -and ($script:setupResults.Status -join ',') -eq 'Current') 'Absent features should be current'
    $script:setupResults.Clear()
    Invoke-CapabilityRemoval ($inventory -replace 'Uninstall Pending','Installed') TestDism 6>$null
    Assert ($calls.Count -eq 1 -and $calls[0] -like '*/Remove-Capability /CapabilityName:Hello.Face.20134~~~~0.0.1.0 /NoRestart' -and
        ($script:setupResults.Status -join ',') -eq 'Succeeded,Restart') 'Mixed inventory should remove only installed targets'
    $script:setupResults.Clear()
}
Invoke-SetupStep Mock 'Failed operation' { Write-Error 'simulated error' } 6>$null
Invoke-SetupStep Mock 'Continued' { } 6>$null
foreach ($status in 'Skipped','Warning','Restart','Current') { Add-SetupResult Mock Test $status 6>$null }
$summary = Get-SetupSummary $script:setupResults
Assert ($summary.Failures -eq 1 -and $summary.Issues.Count -eq 4) 'Summary mixed failures, restarts and skips'
Assert ($summary.Lines[0] -like '*1 Succeeded*' -and $summary.Issues[0].Detail -match 'simulated') 'Continuation or details missing'

$registry = Get-Content -LiteralPath "$root\registry\registry.json" -Raw | ConvertFrom-Json
$environment = ($registry.HKCU | Where-Object path -eq 'Environment').values
$cliPreferences = @{ AGY_CLI_DISABLE_AUTO_UPDATE='true'; GH_TELEMETRY='false'; GH_NO_UPDATE_NOTIFIER='1' }
foreach ($name in $cliPreferences.Keys) {
    $entry = @($environment | Where-Object name -eq $name)
    Assert ($entry.Count -eq 1 -and $entry[0].type -eq 'String' -and [object]::Equals($entry[0].value, $cliPreferences[$name])) "Incorrect user preference for $name"
    Assert ('default' -notin $entry[0].PSObject.Properties.Name) "Reset should remove $name"
}
$cdp = ($registry.HKCU | Where-Object path -eq 'Software\Microsoft\Windows\CurrentVersion\CDP').values
Assert ($cdp.Count -eq 2 -and 'RomeSdkChannelUserAuthzPolicy' -in $cdp.name -and 'CdpSessionUserAuthzPolicy' -in $cdp.name) 'Incorrect cross-device sharing settings'
Assert (!($cdp | Where-Object { $_.type -ne 'DWord' -or $_.value -ne 0 })) 'App experiences sharing must be off'
& {
    $name = "WINDOWS_CONFIG_TEST_$([guid]::NewGuid().ToString('N'))"
    try {
        Set-EnvironmentPreference $name 'setup' Process
        Set-EnvironmentPreference $name '' Process
        Assert ([object]::Equals([Environment]::GetEnvironmentVariable($name), '')) 'Empty environment value lost'
        Set-EnvironmentPreference $name $null Process
        Assert ($null -eq [Environment]::GetEnvironmentVariable($name)) 'Absent environment value became empty'
    } finally {
        [Environment]::SetEnvironmentVariable($name, [NullString]::Value, 'Process')
    }
}
& {
    function Open-PreferenceStore([string]$Area, [bool]$User, [switch]$Reset) {
        $path = "$base\backup\$Area"
        if ($Reset) { return [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($path, $true) }
        return [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($path)
    }
    $base = "Software\windows-config-setup-test-$([guid]::NewGuid())"
    $path = "HKCU:\$base\CDP"
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$base\CDP")
    try {
        $script:resetFailures = [Collections.Generic.List[string]]::new()
        $script:setupResults.Clear()
        foreach ($hive in 'HKCU','HKLM') {
            foreach ($group in $registry.$hive) {
                $testPath = "HKCU:\$base\manifest\$hive\$($group.path)"
                Set-RegistryValues $testPath $group.values 6>$null
                Set-RegistryValues $testPath $group.values 6>$null
                Restore-RegistryValues $testPath $group.values 6>$null
                Assert ((Get-Item -LiteralPath $testPath).ValueCount -eq 0) "Setup values left at $testPath"
            }
        }
        $count = $registry.HKCU.values.Count + $registry.HKLM.values.Count
        Assert (!$script:resetFailures.Count -and @($script:setupResults | Where-Object Status -eq Succeeded).Count -eq $count -and
            @($script:setupResults | Where-Object Status -eq Current).Count -eq $count) 'A registry entry failed to apply, rerun or restore'
        $key.SetValue('NearShareChannelUserAuthzPolicy', 2)
        $key.SetValue('RomeSdkChannelUserAuthzPolicy', 1)
        $script:setupResults.Clear()
        Set-RegistryValues $path $cdp 6>$null
        Set-RegistryValues $path $cdp 6>$null
        Assert (($script:setupResults.Status -join ',') -eq 'Succeeded,Succeeded,Current,Current') 'Setup did not skip unchanged settings'
        Assert ($key.GetValue('NearShareChannelUserAuthzPolicy') -eq 2) 'Nearby sharing changed'
        foreach ($entry in $cdp) {
            Assert ($key.GetValue($entry.name) -eq 0) 'Share across devices was not disabled'
            Assert ((Set-TrackedRegistryValue $path $entry.name DWord 0 -Reset) -eq 'Restored') 'Failed to restore sharing'
        }
        Assert ($key.GetValue('RomeSdkChannelUserAuthzPolicy') -eq 1 -and $null -eq $key.GetValue('CdpSessionUserAuthzPolicy')) 'Lost original or absence'
        foreach ($test in @(
            @{name='(Default)'; kind='String'; value=''}
            @{name='Paths'; kind='MultiString'; value=[string[]]@('a','b')}
            @{name='Raw'; kind='ExpandString'; value='%USERPROFILE%\etc'}
            @{name='Bytes'; kind='Binary'; value=[byte[]]@(0,1,254)}
            @{name='Large'; kind='QWord'; value=12345678901234L}
        )) {
            $name = if ($test.name -eq '(Default)') { '' } else { $test.name }
            $key.SetValue($name, $test.value, $test.kind)
            $null = Set-TrackedRegistryValue $path $test.name DWord 1
            $null = Set-TrackedRegistryValue $path $test.name DWord 1
            $null = Set-TrackedRegistryValue $path $test.name DWord 1 -Reset
            $raw = $key.GetValue($name, $null, 'DoNotExpandEnvironmentNames')
            Assert ($key.GetValueKind($name) -eq $test.kind -and [Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($raw, $test.value)) "Lost original $($test.kind)"
        }
        $null = Set-TrackedRegistryValue $path Manual String setup
        $key.SetValue('Manual','changed')
        Assert ((Set-TrackedRegistryValue $path Manual String setup -Reset) -eq 'Edited' -and $key.GetValue('Manual') -eq 'changed') 'Later edit lost'
        Assert ((Set-TrackedRegistryValue $path Manual String setup -Reset) -eq 'Skipped') 'Reset replayed stale backup'
        $key.SetValue('Existing', 1)
        $null = Set-TrackedRegistryValue $path Existing DWord 1
        $null = Set-TrackedRegistryValue $path Existing DWord 1 -Reset
        Assert ($key.GetValue('Existing') -eq 1) 'Reset claimed an existing matching value'
        & {
            # Simulate a delayed Explorer write in our disposable key.
            function Start-Sleep {
                if ($writes.Count -and $null -eq $key.GetValue('IsPromoted')) {
                    $next = $writes.Dequeue()
                    if ($null -ne $next) { $key.SetValue('IsPromoted', $next) }
                }
            }
            foreach ($response in 0, 1, '0', $null) {
                $key.SetValue('IsPromoted', 1)
                $writes = [Collections.Queue]::new()
                $writes.Enqueue($null)
                $writes.Enqueue($response)
                Remove-NotificationIconPromotion $key
                $expected = if (![object]::Equals($response, 0)) { $response }
                Assert ([object]::Equals($key.GetValue('IsPromoted'), $expected)) "Incorrect tray icon cleanup for '$response'"
            }
        }
        & {
            function Open-PreferenceStore { throw 'backup unavailable' }
            $failed = $false
            try { Set-TrackedRegistryValue $path Existing DWord 0 } catch { $failed = $true }
            Assert ($failed -and $key.GetValue('Existing') -eq 1) 'Original changed after backup failure'
        }
    } finally {
        $key.Dispose()
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($base, $false)
    }
}
Write-Host "Passed $script:passed offline setup assertions."
