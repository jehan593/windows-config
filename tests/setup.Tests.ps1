# Load setup functions only. No elevation, native package operations or machine changes.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
. "$root\helpers\packages.ps1"
. "$root\helpers\setup.ps1"
. "$root\helpers\registry-value.ps1"
$ast = [Management.Automation.Language.Parser]::ParseFile("$root\_setup.ps1", [ref]$null, [ref]$null)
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
    # A memory-backed key verifies both the new preferences and unchanged reruns.
    $data = @{ NearShareChannelUserAuthzPolicy = 2; RomeSdkChannelUserAuthzPolicy = 1 }
    $fakeKey = [pscustomobject]@{Values=$data}
    $fakeKey | Add-Member ScriptMethod GetValueNames { @($this.Values.Keys) }
    $fakeKey | Add-Member ScriptMethod GetValueKind { 'DWord' }
    $fakeKey | Add-Member ScriptMethod GetValue { $this.Values[$args[0]] }
    function Test-Path { $true }
    function Get-Item { $fakeKey }
    function New-ItemProperty($Name,$Value) { $data[$Name] = $Value; $script:writes++ }
    $script:writes = 0
    Set-RegistryValues 'Fake:\CDP' $cdp 6>$null
    Set-RegistryValues 'Fake:\CDP' $cdp 6>$null
    Assert ($script:writes -eq 2 -and $data.NearShareChannelUserAuthzPolicy -eq 2) 'Redundant writes or modified Nearby sharing'
    Assert ($data.RomeSdkChannelUserAuthzPolicy -eq 0 -and $data.CdpSessionUserAuthzPolicy -eq 0) 'Share across devices was not disabled'
}
Write-Host "Passed $script:passed offline setup assertions."
