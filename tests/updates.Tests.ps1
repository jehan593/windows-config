# Load profile functions without starting the shell, writing history or running updates.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\helpers\packages.ps1"
$path = Join-Path $PSScriptRoot '..\home\Documents\PowerShell\Microsoft.PowerShell_profile.ps1'
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
if ($errors) { throw ($errors | Out-String) }
foreach ($fn in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    $body = $fn.Extent.Text -replace '(?m)^\s*\[Microsoft.PowerShell.PSConsoleReadLine\]::AddToHistory.*$', ''
    . ([scriptblock]::Create($body))
}
$script:passed = 0
function Assert($condition, $message) {
    if (!$condition) { throw $message }
    $script:passed++
}
function AssertThrows($action, $message) {
    try { & $action *> $null } catch { $script:passed++; return }
    throw $message
}

# Only pull from a temporary local repository. Reapplying local edits can
# leave unmerged files even when git pull itself exits successfully.
& {
    $root = [IO.Directory]::CreateTempSubdirectory('updates-git-').FullName
    $ConfigPath = Join-Path $root 'config'
    $repo = [pscustomobject]@{ Name='example'; Path=(Join-Path $root 'example'); Index=0 }
    function Get-RepoList { $repo }
    try {
        $source = Join-Path $root 'source'
        git init -q $source
        function Commit-Change($text) {
            Set-Content (Join-Path $source 'file') $text
            git -C $source add file
            git -C $source -c user.name=Test -c user.email=test@example.org -c commit.gpgSign=false commit -qm $text
            if ($LASTEXITCODE) { throw 'Failed to create test commit' }
        }
        Commit-Change base
        foreach ($path in $ConfigPath,$repo.Path) {
            git clone -q --no-local $source $path
            if ($LASTEXITCODE) { throw 'Failed to clone test repository' }
            Set-Content (Join-Path $path 'file') local
        }
        Assert ((_UpcCompute).Ok -and (_UrepCompute).Kind -eq 'current') 'Ordinary local edits blocked a clean pull'
        Commit-Change upstream
        AssertThrows { upc } 'Config autostash conflict reported success'
        AssertThrows { uprep } 'Repo autostash conflict reported success'
        $status = _CheckRepoUpdates $repo
        Assert ($status.Color -eq 'Red' -and $status.Message -match 'unresolved conflicts') 'Conflict reported as up to date'
        Assert (git -C $ConfigPath ls-files --unmerged) 'Config conflict was lost'
        function Get-RepoList {}
        Assert (@(_UrepCompute).Count -eq 0) 'Empty repository list produced a pull result'
    } finally { Remove-Item -LiteralPath $root -Recurse -Force }
}

# Load just the functions. Never start the real update orchestrator or UI.
foreach ($file in 'windows-update','nvidia-update','system-updates') {
    $ast = [Management.Automation.Language.Parser]::ParseFile(
        (Resolve-Path "$PSScriptRoot\..\helpers\$file.ps1"), [ref]$null, [ref]$errors)
    if ($errors) { throw ($errors | Out-String) }
    foreach ($fn in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
        . ([scriptblock]::Create($fn.Extent.Text))
    }
}

& {
    $id = '492350f6-3a01-4f97-b9c0-c7c6ddf67d60'
    $channel = "http://officecdn.microsoft.com/pr/$id"
    $office = @{ VersionToReport='16.0.20000.10000'; UpdateChannel=$channel }
    $staged = @{ UpdatesReadyToApply=0 }
    $release = @{ channelId='Current'; latestVersion=$office.VersionToReport; officeVersions=@(@{ cdnBaseUrl=$channel }) }
    $record = $id
    $build = $office.VersionToReport
    function Test-Path { $true }
    function Get-ItemProperty($path) { if ($path -like '*Configuration') { $office } else { $staged } }
    function Get-Content {
        if ($broken -eq 'locked') { throw 'File in use' }
        if ($broken -eq 'partial') { return '<Version><Available Build="' }
        "<Version><Available Build='$build'/><DeliveryMechanism FFNRoot='$record'/></Version>"
    }
    function Get-OfficeReleaseFeed { $release }
    Assert ((Get-OfficeUpdate).Color -eq 'Green') 'Matching Office version was missed'
    Assert ((Get-OfficeUpdate).Text -match '^Office Click-to-Run') 'Assumed an Office edition without a product ID'
    $release.latestVersion = '16.0.21000.10000'
    Assert ((Get-OfficeUpdate).Text -match 'unconfirmed') 'Published Office version reported as offered'
    foreach ($broken in 'locked','partial') {
        Assert ((Get-OfficeUpdate).Text -match '21000\.10000.*unconfirmed') "Office feed blocked by $broken cache"
    }
    $broken = $null
    $build = 'invalid'
    Assert ((Get-OfficeUpdate).Text -match 'unconfirmed') 'Invalid cached Office version blocked the feed'
    $build = $release.latestVersion
    Assert ((Get-OfficeUpdate).Text -match 'Detected by Office') 'Click-to-Run detection missed'
    $record = 'different-channel'
    Assert ((Get-OfficeUpdate).Text -match 'unconfirmed') 'Wrong channel cache used'
    $release = $null
    $broken = 'partial'
    AssertThrows { Get-OfficeUpdate } 'Broken Office cache and missing feed reported as current'
    $broken = $null
    AssertThrows { Get-OfficeUpdate } 'Missing feed reported as current'
    $record = $id
    Assert ((Get-OfficeUpdate).Text -match 'Detected by Office') 'Offline check hid a locally detected update'
    $staged.UpdatesReadyToApply = 1
    Assert ((Get-OfficeUpdate).Text -match 'Ready to apply') 'Staged Office update required network'
}

& {
    # Exercise the process deadline with a disposable shell, without elevation.
    $shell = "$PSHOME\pwsh.exe"
    $options = @('-NoProfile','-NonInteractive','-Command')
    function Get-Process($Name) { $Name -eq 'NVCleanstall' }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $failure = $null
    try { Invoke-UpdateHelper 'NVCleanstall' $shell ($options + 'Start-Sleep -Seconds 10') 1 }
    catch { $failure = $_.Exception.Message }
    Assert ($failure -like 'NVCleanstall helper timed out*' -and $clock.Elapsed.TotalSeconds -lt 8) 'Unresponsive helper blocked the caller'
    Assert ($failure -match 'Close NVCleanstall manually') 'Timeout hid an open NVCleanstall session'
    $result = Invoke-UpdateHelper 'Test' $shell ($options + '@{Text="finished"} | ConvertTo-Json') 10
    Assert ($result.Text -eq 'finished') 'Later helper could not run after a timeout'
}

& {
    # Check the real NVIDIA dispatch without starting an elevated process.
    function Get-TestTarget { @{ Exe='C:\Test\NVCleanstall.exe' } }
    function Get-Command { @{ Source='test-gsudo.exe' } }
    function Invoke-TestHelper($Name, $Command, $Options, $TimeoutSeconds) {
        $deadlines.Add($Options[$Options.IndexOf('-DeadlineTicks') + 1])
        $events.Add("$Name $TimeoutSeconds")
        if ($Options -contains '-Apply') { throw 'Simulated driver failure' }
        @{ Text='Recommendation received' }
    }
    Set-Alias Get-NvidiaTarget Get-TestTarget -Scope Local
    Set-Alias Invoke-UpdateHelper Invoke-TestHelper -Scope Local
    function Write-Progress($Activity, [switch]$Completed) {
        $events.Add("$Activity $Completed")
    }
    function Write-Host($Object, $ForegroundColor) { $events.Add($Object.Trim()) }
    $events = [Collections.Generic.List[string]]::new()
    $deadlines = [Collections.Generic.List[long]]::new()
    $ConfigPath = (Resolve-Path "$PSScriptRoot\..").Path
    $earliest = [datetime]::UtcNow.AddSeconds(180).Ticks
    $sequence = '>NVIDIA Driver,Waiting for NVCleanstall... False,NVCleanstall 180,Waiting for NVCleanstall... True'
    _ShowSystemUpdate Nvidia
    Assert (($events -join ',') -eq "$sequence,Recommendation received") 'cup printed NVIDIA progress before its title or lost the result'
    $events.Clear()
    AssertThrows { _ShowSystemUpdate Nvidia -Apply } 'NVIDIA failure lost'
    Assert (($events -join ',') -eq $sequence) 'upall misplaced or repeated the NVIDIA title on failure'
    $events.Clear()
    AssertThrows { upnv } 'Standalone driver failure lost'
    Assert (($events -join ',') -eq $sequence) 'upnv misplaced or repeated the NVIDIA title'
    $latest = [datetime]::UtcNow.AddSeconds(180).Ticks
    foreach ($deadline in $deadlines) {
        Assert ($deadline -ge $earliest -and $deadline -le $latest) 'Elevated helper received a different deadline'
        Assert-NvidiaHelperActive $deadline
    }
    AssertThrows { Assert-NvidiaHelperActive ([datetime]::UtcNow.AddSeconds(-1).Ticks) } 'Expired NVIDIA helper kept polling'
}

& {
    $office = @{ ProductReleaseIds='ProPlus2024Volume, VisioPro2024Volume'; ClientCulture='en-us'; Platform='x86' }
    function Test-Path($path) { $path -like '*WOW6432Node*Configuration' }
    function Get-ItemProperty($path) {
        if ($path -notlike '*Configuration') { throw 'Read missing Office key' }
        $office
    }
    function Get-ItemPropertyValue($LiteralPath) {
        if ($LiteralPath -like '*\ProPlus2024Volume - en-us') { 'Office LTSC Professional Plus 2024 - en-us' }
    }
    function Get-OfficeReleaseFeed { throw 'Unexpected network request' }
    $result = Get-OfficeUpdate
    Assert ($result.Text -match '^Office LTSC Professional Plus 2024, VisioPro2024Volume  Installed version unknown') 'Office product discovery failed'
    $office.VersionToReport = '16.0.20000.10000'
    Assert ((Get-OfficeUpdate).Text -match 'configured Office update source') 'Missing Office channel or Updates key mishandled'
    $x86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if (!$x86) { $x86 = $env:ProgramFiles }
    Assert ((Get-OfficeDescriptorPath $office) -eq "$x86\Microsoft Office\Updates\Detection\Version\VersionDescriptor.xml") 'Wrong x86 Office path'
    $office.InstallationPath = 'D:\Custom Office'
    Assert ((Get-OfficeDescriptorPath $office) -eq 'D:\Custom Office\Updates\Detection\Version\VersionDescriptor.xml') 'Custom Office path ignored'
    $office = @{}
    Assert (Get-OfficeUpdate).Unavailable 'Empty Office configuration reported an installation'
}

& {
    $adapters = @([pscustomobject]@{Name='Intel Graphics'}, [pscustomobject]@{Name='AMD Radeon'})
    function Get-CimInstance { $adapters }
    function Get-ItemProperty { throw 'Unexpected NVCleanstall lookup' }
    Assert ((Get-NvidiaTarget).Text -match 'No NVIDIA GPU') 'Checked for NVCleanstall without NVIDIA hardware'
    $adapters += [pscustomobject]@{Name='Basic Display Adapter'; PNPDeviceID='PCI\VEN_10DE&DEV_1234'}
    function Get-ItemProperty { [pscustomobject]@{DisplayName='NVCleanstall'; InstallLocation='D:\Custom Tools'} }
    function Get-ItemPropertyValue { 'C:\User Tools' }
    function Test-Path($LiteralPath, $PathType) { $LiteralPath -eq $expected -and $PathType -eq 'Leaf' }
    $expected = 'D:\Custom Tools\NVCleanstall.exe'
    Assert ((Get-NvidiaTarget).Exe -eq $expected) 'Missed hybrid GPU or custom installation'
    $expected = 'C:\User Tools\NVCleanstall.exe'
    Assert ((Get-NvidiaTarget).Exe -eq $expected) 'Stale uninstall entry blocked user install location'
    $expected = "$env:ProgramFiles\NVCleanstall\NVCleanstall.exe"
    Assert ((Get-NvidiaTarget).Exe -eq $expected) 'Default installation path ignored'
    $expected = $null
    Assert ((Get-NvidiaTarget).Text -match 'not installed') 'Missing NVCleanstall misreported'
    function Get-AuthenticodeSignature { @{ Status='Valid'; SignerCertificate=@{Subject='CN=Other'} } }
    function Get-Item { @{ VersionInfo=@{OriginalFilename='NVCleanstall.exe'} } }
    function Get-Process { $true }
    AssertThrows { Invoke-NvidiaUpdate -Exe 'C:\Custom\NVCleanstall.exe' -DeadlineTicks ([datetime]::UtcNow.AddMinutes(3).Ticks) } 'Accepted a different publisher'
}

& {
    $fields = @{ DeviceName='NVIDIA GeForce RTX 2050 (25ED)'; CurrentDriverVersion='621.47'; BestDriver='Loading...' }
    Assert ($null -eq (Get-DriverRecommendation $fields)) 'Unfinished recommendation accepted'
    $fields.BestDriver = '621.47-notebook-win10-win11-64bit-international-dch-whql'
    Assert ((Get-DriverRecommendation $fields).Color -eq 'Green') 'Matching NVIDIA driver missed'
    $fields.BestDriver = '622.01-notebook-win11-64bit-international-dch-whql'
    Assert (Get-DriverRecommendation $fields).Newer 'New driver not recognized'
    $fields.BestDriver = '620.99-notebook'
    Assert (!(Get-DriverRecommendation $fields).Newer) 'Driver downgrade offered'
    $fields.CurrentDriverVersion = ''
    Assert ($null -eq (Get-DriverRecommendation $fields)) 'Missing installed driver reported as current'
}

& {
    $process = [pscustomobject]@{ HasExited=$false; CloseCalls=0; ExitsOnClose=$true }
    $process | Add-Member ScriptMethod CloseMainWindow { $this.CloseCalls++; return $true }
    $process | Add-Member ScriptMethod WaitForExit { param($ms) $this.ExitsOnClose -and $ms -eq 5000 }
    Close-NVCleanstall $process $null $null
    Assert ($process.CloseCalls -eq 1) 'Did not request a normal close'
    $process.ExitsOnClose = $false
    $message = $null
    try { Close-NVCleanstall $process $null 'Detection timed out.' } catch { $message = $_.Exception.Message }
    Assert ($message -like 'Detection timed out. Close NVCleanstall manually*') 'Cleanup hid the detection failure'
    AssertThrows { Close-NVCleanstall $process $null $null } 'Silent close failure after successful detection'
    $process.HasExited = $true
    Close-NVCleanstall $process $null $null
    Assert ($process.CloseCalls -eq 3) 'Attempted to close an exited process'
}

& {
    $manager = [pscustomobject]@{ IsScanning=$false; Started=$false; LastSuccessfulScanTimestamp=1 }
    $manager | Add-Member ScriptMethod StartScan { param($user) $this.Started=$user; $this.LastSuccessfulScanTimestamp++ }
    $policy = @{ PausedQualityStatus=1 }
    $scan = @{ Succeeded=$true; Updates=@(@{ Title='KB123'; UpdateCategory='Definition' }) }
    function Get-WindowsUpdateScan { $scan }
    function Get-ItemProperty { $policy }
    function Test-Path($path) { if ($path -like '*RebootRequired') { return $reboot }; return $true }
    function Get-Process { $nvOpen }
    function Start-Sleep {}
    $control = [pscustomobject]@{
        Current=@{Name='Resume updates'; IsEnabled=$true; IsOffscreen=$false}
        Opens=0; Clicks=0; ClearPause=$true; FinishScan=$true; ChangeLabel=$false
    }
    $control | Add-Member ScriptMethod GetCurrentPattern {
        if ($this.ChangeLabel) { $this.Current.Name = 'Restart now' }
        return $this
    }
    $control | Add-Member ScriptMethod Invoke {
        $this.Clicks++
        if ($this.ClearPause) { $policy.Clear() }
        if ($this.FinishScan) { $manager.LastSuccessfulScanTimestamp++ }
    }
    function Get-WindowsUpdateActionButton { $control }
    function Start-Process($FilePath) {
        if ($FilePath -ne 'ms-settings:windowsupdate') { throw 'Unexpected Settings page' }
        $control.Opens++
    }
    $check = Invoke-WindowsUpdate $manager
    Assert ($check.Text -match 'paused' -and $check.Text -match 'KB123' -and !$manager.Started -and !$control.Opens) 'Check changed the pause or triggered installation'
    $nvOpen = $true
    Assert ((Invoke-WindowsUpdate $manager -Apply).Text -match 'NVCleanstall' -and !$manager.Started) 'Scan ran during NVIDIA handoff'
    $nvOpen = $false
    $reboot = $true
    Assert ((Invoke-WindowsUpdate $manager -Apply).Text -match 'Restart' -and !$manager.Started) 'Restart pending ignored'
    $reboot = $false
    $manager.IsScanning = $true
    Assert ((Invoke-WindowsUpdate $manager -Apply).Text -match 'already' -and !$manager.Started) 'Started a second scan'
    $manager.IsScanning = $false
    Assert (!$control.Opens) 'Opened Settings despite a scan, reboot or NVCleanstall block'
    $resumed = Invoke-WindowsUpdate $manager -Apply
    Assert ($resumed.Text -match 'Updates resumed. Scan completed' -and !(Test-WindowsUpdatePaused)) 'Did not resume and leave updates enabled'
    Assert ($control.Opens -eq 1 -and $control.Clicks -eq 1 -and !$manager.Started) 'Resume triggered a duplicate scan'
    $policy = @{ PauseUpdatesExpiryTime=[datetimeoffset]::Now.AddDays(1) }
    $control.ChangeLabel = $true
    AssertThrows { Invoke-WindowsUpdate $manager -Apply } 'Accepted a control that changed to Restart now'
    $control.ChangeLabel = $false
    $control.Current.Name = 'Check for updates'
    AssertThrows { Invoke-WindowsUpdate $manager -Apply } 'Accepted Check for updates as Resume updates'
    $control.Current.Name = 'Resume updates'
    $control.Current.IsEnabled = $false
    AssertThrows { Invoke-WindowsUpdate $manager -Apply } 'Invoked a disabled Resume button'
    Assert ($control.Clicks -eq 1 -and !$manager.Started) 'Wrong Settings action was invoked'
    $control.Current.IsEnabled = $true
    $control.ClearPause = $false
    AssertThrows { Invoke-WindowsUpdate $manager -Apply } 'Successful scan hid a persistent pause'
    $control.ClearPause = $true
    $control.FinishScan = $false
    AssertThrows { Invoke-WindowsUpdate $manager -Apply } 'Cleared pause reported as a successful scan'
    Assert ($control.Clicks -eq 3 -and !$manager.Started -and !(Test-WindowsUpdatePaused)) 'Missing scan caused a retry or restored pause'
    $opens = $control.Opens
    $scan.Succeeded = $false
    AssertThrows { Invoke-WindowsUpdate $manager } 'Failed Windows scan reported as current'
    $scan = @{ Succeeded=$true }
    AssertThrows { Invoke-WindowsUpdate $manager } 'Incomplete Windows scan reported as current'
    $scan.Updates = @()
    Assert ((Invoke-WindowsUpdate $manager).Color -eq 'Green') 'Successful empty Windows scan misread'
    Assert ((Invoke-WindowsUpdate $manager -Apply).Text -match 'Scan completed' -and $manager.Started) 'Missing user-initiated Windows scan'
    Assert ($control.Opens -eq $opens) 'Unpaused scan opened Settings'
    $manager | Add-Member ScriptMethod StartScan {} -Force
    AssertThrows { Invoke-WindowsUpdate $manager -Apply } 'Unconfirmed Windows scan reported success'
}

& {
    function Test-Path($path) { $path -like $existing }
    function Get-ItemProperty($path) {
        if ($path -notlike '*\UX\Settings') { throw 'Read missing pause key' }
        @{ PauseFeatureUpdatesEndTime=[datetimeoffset]::Now.AddHours(1) }
    }
    $existing = ''
    Assert (!(Test-WindowsUpdatePaused)) 'Missing pause keys treated as paused'
    $existing = '*\UX\Settings'
    Assert (Test-WindowsUpdatePaused) 'Missing policy key hid UX pause'
    Assert (Invoke-WindowsUpdate $null).Unavailable 'Missing scan API reported as current'
    Assert (Invoke-WindowsUpdate $null -Apply).Unavailable 'Missing update API treated as an install'
}

& {
    $ConfigPath = (Resolve-Path "$PSScriptRoot\..").Path
    function Get-CimInstance { [pscustomobject]@{ Name='Intel Graphics' } }
    function gsudo.exe { throw 'Unexpected elevation' }
    function Test-Path($LiteralPath) { $shellPresent -and $LiteralPath -like '*\powershell.exe' }
    $shellPresent = $true
    Assert (!(_ShowSystemUpdate Office 6>&1)) 'Missing Office section visible'
    Assert (!(_ShowSystemUpdate Nvidia -Apply 6>&1)) 'Absent GPU section visible'
    Assert ((upnv 6>&1 | Out-String) -match 'No NVIDIA GPU') 'Standalone driver check hid absent GPU'
    $shellPresent = $false
    Assert (!(_ShowSystemUpdate Windows -Apply 6>&1)) 'Unavailable Windows section visible'
    Assert ((upw 6>&1 | Out-String) -match 'PowerShell 5.1 is unavailable') 'Standalone Windows check hid unavailable shell'
    function Receive-Job { $response }
    function Remove-Job {}
    $job = @{ State='Completed' }
    $response = Invoke-WindowsUpdate $null
    Assert (!(_ShowSystemUpdate Windows $job 6>&1)) 'Unavailable API section visible'
    $response = @{ Text='Scan result'; Color='Green' }
    Assert ((_ShowSystemUpdate Windows $job 6>&1 | Out-String) -match 'Windows Update\s+Scan result') 'Available check hidden'
    $job.State = 'Failed'
    AssertThrows { _ShowSystemUpdate Office $job } 'Failed check treated as absent'
    Assert ($null -eq (_ReceiveSection $job -All)) 'Failed job returned a usable list'
    $job.State = 'Completed'
    $response = @()
    $emptyList = _ReceiveSection $job -All
    Assert ($emptyList -is [array] -and !$emptyList.Count) 'Empty job would trigger another scan'
    $response = @(@{ Kind='current' }, @{ Kind='updated'; Name='second' })
    function _UrepCompute { throw 'Repeated a completed pull' }
    uprep -Precomputed $emptyList 6>$null
    $report = uprep -Precomputed (_ReceiveSection $job -All) 6>&1 | Out-String
    Assert ($report -match 'second' -and $report -notmatch 'Up to date') 'Background pull lost results after the first repo'

    # Exercise cup's job and inline error paths without checking real updates.
    $shellPresent = $true
    function Get-Command($Name) { $Name -eq 'Start-ThreadJob' }
    function Start-ThreadJob($Work) { @{ State='Completed'; Work=$Work.ToString() } }
    function Receive-Job($Job) {
        if ($Job.Work -match 'Office') { throw 'Office request timed out' }
        if ($Job.Work -match 'Windows') { return @{ Text='Scan result'; Color='Green' } }
        [pscustomobject]@{ Success=$true; UpToDate=$true }
    }
    function gitget {}
    function _ShowWinGetUpdates {}
    function _ShowStoreUpdates {}
    function _GetBetterfoxProfiles {}
    function Get-CimInstance { throw 'Close NVCleanstall manually' }
    $report = cup 6>&1 | Out-String
    Assert ($report -match '>Microsoft Office\s+Check failed: Office request timed out\s+>Windows Update\s+Scan result') 'Office failure missing its heading or blocked Windows'
    Assert ($report -match '>NVIDIA Driver\s+Check failed: Close NVCleanstall manually\s+>Cloned Repos') 'Driver failure missing its heading or blocked repositories'
}

& {
    . "$PSScriptRoot\..\helpers\font-install.ps1"
    function Invoke-WebRequest($Method) {
        if ($Method -ne 'Head') { throw 'Check attempted to download' }
        @{BaseResponse=@{RequestMessage=@{RequestUri=[uri]"https://github.com/ryanoasis/nerd-fonts/releases/tag/$tag"}}}
    }
    function Test-Path { $true }
    function Get-Content { 'v3.5.1' }
    function Test-MartianMonoInstallation { $true }
    $tag = 'v3.5.2'
    $result = Install-MartianMonoFont -CheckOnly
    Assert ($result.Success -and !$result.UpToDate) 'Font check attempted installation'
    $tag = 'v3.5.1'
    Assert (Install-MartianMonoFont -CheckOnly).UpToDate 'Current font not recognized'
    $tag = $null
    Assert (!(Install-MartianMonoFont -CheckOnly).Success) 'Failed font check was reported as current'
}

$script:commands = [Collections.Generic.List[string]]::new()
function _RequireApplication {}
function winget {
    $script:commands.Add("winget $args")
    $script:LASTEXITCODE = $wingetCode
}
function store {
    $script:commands.Add("store $args")
    $script:LASTEXITCODE = $storeCode
    $storeLines
}
function Get-WinGetPackage {
    [CmdletBinding()] param($Source)
    if ($Source -ne 'winget') { throw 'Unexpected catalog' }
    if ($queryFailed) { Write-Error 'Catalog offline'; return }
    if ($includeNv) { [pscustomobject]@{ Id='TechPowerUp.NVCleanstall'; IsUpdateAvailable=$true } }
    [pscustomobject]@{ Id='Demo.App'; InstalledVersion='1'; AvailableVersions=@('2'); IsUpdateAvailable=$true }
}
function _FzfWingetPicker { 'Demo.App' }
$wingetCode = $storeCode = 0
upp -all 6>$null
upp 6>$null
Assert ($commands[0] -like 'winget upgrade --all --source winget --include-unknown *') 'Wrong bulk upgrade flags'
Assert ($commands[1] -eq 'winget upgrade --id Demo.App --exact --interactive --source winget') 'Selected upgrade lost source or ID'
& {
    $includeNv = $true
    Assert ((@(_WingetUpgradePackages).Id -join ',') -eq 'Demo.App') 'NVCleanstall app appeared in upgrade list'
    upp -all 6>$null
    Assert ($commands[-2] -like 'winget pin add *--id TechPowerUp.NVCleanstall --exact --blocking *' -and $commands[-1] -like 'winget upgrade --all *') 'Unsafe bulk upgrade'
    $wingetCode = 1
    AssertThrows { upp -all } 'Pin failure allowed bulk upgrade'
    Assert ($commands[-1] -like 'winget pin add *') 'Bulk upgrade ran after failed pin'
}
Assert (_WinGetSucceeded 0x8A15002B upgrade) 'No applicable upgrade was treated as failure'
Assert (_WinGetSucceeded 3010 upgrade) 'Successful upgrade needing restart treated as failure'
Assert (_WinGetSucceeded 0x8A150061 install) 'Already installed treated as failure'
Assert (!(_WinGetSucceeded 0x8A150061 uninstall)) 'Already installed treated as successful removal'
$wingetCode = 1
AssertThrows { upp -all } 'Failed bulk upgrade went unreported'
AssertThrows { upp } 'Failed selected upgrade went unreported'
foreach ($verb in 'install','uninstall') {
    AssertThrows { _WingetAction $verb @('A','B') -Batch } "Ignored $verb batch failure"
    AssertThrows { _WingetAction $verb @('A') } "Ignored single $verb failure"
    $wingetCode = 3010
    _WingetAction $verb @('A','B') -Batch 6>$null
    $wingetCode = 1
}
$queryFailed = $true
& {
    $ErrorActionPreference = 'Continue'
    AssertThrows { upp -all } 'Catalog error was reported as up to date'
    AssertThrows { _ShowWinGetUpdates } 'Check ignored a catalog error'
}

$empty = '{"type":"completed","data":{"status":"succeeded","count":0,"partial":false}}'
$item = '{"type":"item","data":{"status":"StoreUpdateAvailable","displayName":"Example"}}'
$done = '{"type":"completed","data":{"status":"succeeded","count":1,"partial":false}}'
$storeLines = $empty
Assert ((_ShowStoreUpdates 6>&1 | Out-String) -match 'Up to date') 'Empty Store check was misread'
Assert ($commands[-1] -eq 'store updates --format jsonl') 'Store check used interactive mode'
$storeLines = @($item,$done)
Assert ((_ShowStoreUpdates 6>&1 | Out-String) -match 'Example') 'Store update missing from output'
foreach ($storeLines in @('invalid', $item, $done, ($empty -replace 'false','true'), ($empty -replace 'succeeded','failed'))) {
    AssertThrows { _ShowStoreUpdates } 'Incomplete or failed Store check was accepted'
}
$storeLines = $empty
$storeCode = 1
AssertThrows { _ShowStoreUpdates } 'Store failure exit code ignored'

# Never run real background jobs, installers, git pulls or Store actions.
function Start-ThreadJob { throw 'Simulate unavailable thread jobs' }
function _ShowSystemUpdate($Name, $Job, [switch]$Apply) {
    $script:commands.Add("$Name $Apply")
    if ($Name -eq 'Nvidia') { throw 'Simulated driver failure' }
}
function gitget { $script:LASTEXITCODE = 1 }
function gsudo { $script:LASTEXITCODE = 0 }
function _UpfCompute { @{ Status='ok'; Current=1; Results=@(@{Name='test'; Outcome='failed'}) } }
function _UrepCompute { [pscustomobject]@{Kind='failed'; Name='example'} }
function _UpcCompute { $script:ranLast = $true; @{Ok=$true;Output=@()} }
$report = upall 6>&1 | Out-String
Assert ($commands -contains 'winget source update --name winget') 'Source refresh was not scoped'
Assert ($commands -contains 'store updates --apply') 'Store update changed or was skipped'
Assert $script:ranLast 'An earlier failure stopped independent updates'
Assert ($commands[-2] -eq 'Nvidia True' -and $commands[-1] -eq 'Windows True') 'Driver failure stopped Windows Update'
Assert ($commands -notcontains 'Office True') 'upall tried to install Office'
Assert ($report -match 'Failed sections: GitGet, WinGet source, WinGet, Betterfox, Microsoft Store, Cloned repos, NVIDIA driver\s*$') 'Wrong failure summary'
Write-Host "Passed $script:passed offline update assertions." -ForegroundColor Green
