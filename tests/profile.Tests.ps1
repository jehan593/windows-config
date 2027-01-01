# Profile helpers only. No actual installers, system maintenance or history edits.
$ErrorActionPreference = 'Stop'
$ConfigPath = (Resolve-Path "$PSScriptRoot\..").Path
$profilePath = "$ConfigPath\home\Documents\PowerShell\Microsoft.PowerShell_profile.ps1"
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($profilePath, [ref]$null, [ref]$errors)
if ($errors) { throw ($errors | Out-String) }
foreach ($fn in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
. "$ConfigPath\helpers\betterfox.ps1"

$script:passed = 0
function Assert($condition, $message) {
    if (!$condition) { throw $message }
    $script:passed++
}

$originalLocal = $env:LOCALAPPDATA
$originalRoaming = $env:APPDATA
$root = [IO.Directory]::CreateTempSubdirectory('profile-tests-').FullName
try {
    $env:LOCALAPPDATA = $env:APPDATA = $root
    # A missing executable should only affect its own command. Reloading
    # without Starship must never capture the fallback prompt as its parent.
    & {
        $originalPath = $env:PATH
        $config = $env:WINDOWS_CONFIG_PATH
        try {
            $env:PATH = $root
            $env:WINDOWS_CONFIG_PATH = $ConfigPath
            . $profilePath
            . $profilePath
            Assert (!$script:_origPromptDef -and !$_origPromptDef) 'Fallback prompt wrapped itself'
            $loaded = @(Get-Command cup,gitget,twk,wgm,bpm | Where-Object { $_.ScriptBlock.File -eq $profilePath })
            Assert ($loaded.Count -eq 5) 'Missing utilities stopped profile loading'
            Assert (!('Win32.Power' -as [type])) 'Power helper loaded at startup'
            $failure = $null
            try { cleanimg 'missing.png' } catch { $failure = $_.Exception.Message }
            Assert ($failure -like 'exiftool is required*') 'Missing dependency was not checked on demand'
        }
        finally {
            $env:PATH = $originalPath
            $env:WINDOWS_CONFIG_PATH = $config
        }
    }
    & {
        # Run only a local stub in the child shell, including on download failure.
        $downloads = [Collections.Generic.List[string]]::new()
        function _DownloadBraveProfileManager($Path) {
            $downloads.Add($Path)
            Set-Content -LiteralPath $Path -Value '$args -join "|"; exit 0'
            if ($mode -eq 'download') { throw 'Incomplete download' }
            if ($mode -eq 'script') { Set-Content -LiteralPath $Path -Value 'exit 7' }
        }
        $mode = 'success'
        Assert ((bpm 'two words' '--test') -eq 'two words|--test') 'bpm lost argument boundaries'
        Assert (!(Test-Path -LiteralPath $downloads[-1])) 'bpm left its script after success'
        foreach ($mode in 'download','script') {
            $failure = $null
            try { bpm } catch { $failure = $_.Exception.Message }
            $expected = if ($mode -eq 'download') { 'Incomplete download' } else { '*exited with code 7*' }
            Assert ($failure -like $expected) "bpm hid the $mode failure"
            Assert (!(Test-Path -LiteralPath $downloads[-1])) "bpm left a file after $mode failure"
        }
        Assert (($downloads | Sort-Object -Unique).Count -eq 3) 'bpm reused a download path'
    }
    $first = Join-Path $root 'first.txt'
    $second = Join-Path $root 'second.txt'
    Set-Content $first 'test'
    Set-Content $second 'example'
    $sizes = $first,$second | sz 6>&1 | Out-String
    Assert ($sizes -match 'first.txt' -and $sizes -match 'second.txt') 'sz skipped pipeline input'

    # Read the same file format as PSReadLine, preserve newlines and deduplicate whole commands.
    $part = 'Get-ChildItem | ' + [char]96
    [IO.File]::WriteAllLines($first, @('older', $part, '  Sort-Object', 'older', $part, '  Sort-Object'))
    $items = @(_GetHistoryCommands $first)
    Assert ($items.Count -eq 2 -and $items[1] -eq 'older') 'History order or deduplication changed'
    function fzf { $input | Select-Object -First 1 }
    Assert ((_SelectHistoryCommand $first) -ceq ("Get-ChildItem | " + [char]10 + '  Sort-Object')) 'History picker lost multiline text'
    & {
        function fzf {}
        Assert ($null -eq (_SelectHistoryCommand $first)) 'Cancelling history search returned text'
    }

    function _RequireApplication {}
    function _FzfWingetPicker { param($Ids) $script:picked = $Ids }
    function _WingetAction { throw 'Unexpected install' }
    function Find-WinGetPackage {
        [CmdletBinding()] param($Source)
        if ($responseMode -eq 'empty') { return }
        [pscustomobject]@{Id='New.App'}
        if ($responseMode -eq 'invalid') { [pscustomobject]@{Id=''} }
        if ($responseMode -eq 'failed') { Write-Error 'Offline' }
    }
    $cache = "$root\windows-config-files\winget_search_cache.txt"
    _WriteProfileCache $cache @('Old.App')
    foreach ($responseMode in 'failed','empty','invalid') {
        inst -Refresh 6>$null 3>$null
        Assert ((Get-Content $cache) -eq 'Old.App' -and $script:picked -eq 'Old.App') "Cache lost on $responseMode refresh"
    }
    $responseMode = 'ok'
    inst -Refresh 6>$null
    Assert ((Get-Content $cache) -eq 'New.App' -and $script:picked -eq 'New.App') 'Successful refresh did not replace cache'

    # Keep downloads, caches and all Firefox profiles inside this test.
    $prefs = (1..65 | ForEach-Object { 'user_pref("test.' + $_ + '", true);' }) -join [Environment]::NewLine
    $valid = @"
/*************
 * Betterfox *
 * version: 154 *
 *************/
$prefs
user_pref("browser.search.suggest.enabled", false);
user_pref("test.string", "with \"quotes\""); // inline comment
/*************
 * END: BETTERFOX *
 *************/
"@
    $body = $valid
    $cacheDir = "$root\windows-config-files\ps-cache"
    $bodyPath = "$cacheDir\betterfox_user.js"
    $tagPath = "$cacheDir\betterfox_etag.txt"
    function Invoke-WebRequest {
        param($Uri, $Headers, [switch]$UseBasicParsing)
        $script:requestTag = $Headers['If-None-Match']
        if ($status -eq 200) { return @{Content=$body; Headers=@{ETag=@('e1')}} }
        $response = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$status)
        throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Test response', $response)
    }
    $status = 200
    $fresh = _GetBetterfoxUserJs
    Assert (!$script:requestTag -and [IO.File]::ReadAllText($bodyPath) -ceq $valid) 'Unexpected first request or cached body'
    Assert (!$fresh.Content.Contains('browser.search.suggest.enabled')) 'Removed preference was deployed'
    $overrides = [IO.File]::ReadAllText("$ConfigPath\data\firefox\overrides.txt").Trim().ReplaceLineEndings("`n")
    Assert ($fresh.Content.EndsWith($overrides)) 'Local overrides absent or applied before upstream settings'
    $status = 304
    $same = _GetBetterfoxUserJs
    Assert ($script:requestTag -ceq 'e1') 'Valid cache did not send its ETag'
    Assert (!$fresh.Offline -and !$same.Offline -and $fresh.Hash -eq $same.Hash) 'HTTP 304 did not validate the cache'
    $status = 503
    $stale = _GetBetterfoxUserJs
    Assert ($stale.Offline -and $stale.Hash -eq $fresh.Hash) 'HTTP failure lost the offline marker or content'
    & {
        function Invoke-WebRequest { throw 'Network unavailable' }
        Assert (_GetBetterfoxUserJs).Offline 'Network failure was treated as a validated cache'
    }
    $firefox = "$root\Mozilla\Firefox"
    $js = "$firefox\Profiles\test\user.js"
    $backup = "$js.windows-config.bak"
    $external = "$root\other profile"
    $ignored = "$firefox\Profiles\ignored"
    $null = New-Item -ItemType Directory -Path "$firefox\Profiles\test",$external,$ignored -Force
    Assert ((_UpfCompute).Status -eq 'none') 'Unregistered profile selected without profiles.ini'
    [IO.File]::WriteAllText("$firefox\profiles.ini", @"
[Install1234]
Path=Profiles/ignored
IsRelative=1
[Profile0]
IsRelative=1
Path=Profiles/test
[Profile1]
Path=$external
IsRelative=0
[Profile2]
IsRelative=1
Path=Profiles/test/
[Profile3]
IsRelative=1
Path=Profiles/missing
[Profile4]
IsRelative=1
Path=../Firefox/Profiles/ignored
"@)
    Assert (@(_GetBetterfoxProfiles).Count -eq 2) 'Profiles missing, duplicated or selected incorrectly'
    $update = _UpfCompute
    Assert ($update.Offline -and $update.Results[0].Outcome -eq 'updated') 'Offline update lost cache fallback'
    Assert ((_TestBetterfoxCurrent $js $fresh.Hash) -and (_TestBetterfoxCurrent "$external\user.js" $fresh.Hash)) 'Registered profiles were skipped'
    Assert (![IO.File]::Exists("$ignored\user.js") -and ![IO.File]::Exists($backup)) 'Unexpected profile write or first-run backup'
    $message = upf -Precomputed (_UpfCompute) 6>&1 | Out-String
    Assert ($message -match 'cached settings' -and $message -notmatch 'up to date') 'Offline update claimed freshness'

    $status = 200
    [IO.File]::WriteAllText($js, 'original')
    foreach ($body in '', '<html>error</html>', 'user_pref("test", true);', $valid.Substring(0,$valid.Length - 25),
        $valid.Replace($prefs, 'user_pref("only", true);'), $valid.Replace('true);', 'invalid);')) {
        $failure = $null
        try { $null = _UpfCompute } catch { $failure = $_.Exception.Message }
        Assert ($failure -like 'Invalid or incomplete Betterfox*') 'Bad download accepted'
        Assert ([IO.File]::ReadAllText($bodyPath) -ceq $valid -and [IO.File]::ReadAllText($tagPath) -ceq 'e1') 'Bad download changed cache'
        Assert ([IO.File]::ReadAllText($js) -ceq 'original' -and ![IO.File]::Exists($backup)) 'Bad download changed profile'
    }
    [IO.File]::WriteAllText($bodyPath, '<html>broken cache</html>')
    $status = 503
    $failed = $false
    try { $null = _UpfCompute } catch { $failed = $true }
    Assert ($failed -and !$script:requestTag) 'Invalid cache used offline or sent an ETag'
    $status = 200
    $body = $valid
    $update = _UpfCompute
    Assert (!$script:requestTag -and $update.Current -eq 1 -and $update.Results[0].Outcome -eq 'updated') 'Could not recover from corrupt cache'
    Assert ([IO.File]::ReadAllText($backup) -ceq 'original') 'Original user.js was not preserved'
    [IO.File]::WriteAllText($js, $fresh.Content.ReplaceLineEndings("`r`n") + "`r`n")
    Assert ((_UpfCompute).Current -eq 2 -and [IO.File]::ReadAllText($backup) -ceq 'original') 'Rerun replaced files or lost backup'

    # Allow reads but block replacement, including on the second update with an existing backup.
    $body = $valid.Replace('test.1"', 'test.changed"')
    $lock = [IO.File]::Open($js, 'Open', 'Read', 'Read')
    try { $update = _UpfCompute } finally { $lock.Dispose() }
    Assert ($update.Results[0].Outcome -eq 'failed' -and $update.Results[0].Error) 'Locked destination reported success'
    Assert ($update.Results[1].Outcome -eq 'updated') 'One locked file prevented the other profile updating'
    Assert ((_TestBetterfoxCurrent $js $fresh.Hash) -and [IO.File]::ReadAllText($backup) -ceq 'original') 'Locked replacement lost the file or backup'
    Assert (!(Get-ChildItem "$firefox\Profiles\test" -Filter '*.tmp')) 'Temporary file left after failed update'
    $retry = _UpfCompute
    Assert ($retry.Current -eq 1 -and $retry.Results[0].Outcome -eq 'updated' -and (_TestBetterfoxCurrent $backup $fresh.Hash)) 'Retry did not keep the previous version'

    function Get-CimInstance {
        [CmdletBinding()] param($ClassName,$Filter)
        switch ($ClassName) {
            Win32_OperatingSystem { @{LastBootUpTime=Get-Date; TotalVisibleMemorySize=8192; FreePhysicalMemory=4096} }
            Win32_Service { if ($failQuery) { Write-Error 'Service lookup failed' } }
            Win32_LogicalDisk { [pscustomobject]@{Size=10GB;FreeSpace=5GB;DeviceID='Example'} }
        }
    }
    function Get-PhysicalDisk { [pscustomobject]@{HealthStatus='Healthy';FriendlyName='Example'} }
    $timeService = [pscustomobject]@{ Status='Running'; StartType='Manual' }
    function Get-Service { [CmdletBinding()] param($Name) if ($Name -eq 'W32Time') { $timeService } }
    function Get-WinEvent {
        [CmdletBinding()] param($FilterHashtable, $MaxEvents)
        if ($FilterHashtable.LogName -eq 'Microsoft-Windows-Time-Service/Operational') {
            if ($FilterHashtable.Id -ne 261 -or $MaxEvents -ne 1) { throw 'Expected latest time adjustment' }
            if ($syncTime) { return [pscustomobject]@{ TimeCreated=$syncTime } }
            Write-Error 'No matches' -ErrorId NoMatchingEventsFound
        }
        if ($failQuery) { Write-Error 'Access denied' }
        if ($eventRows) { return $eventRows }
        Write-Error 'No matches' -ErrorId NoMatchingEventsFound
    }
    function Test-Path { $false }
    $liveStatus = 'synced'
    function w32tm { $script:LASTEXITCODE=0; $liveStatus }
    $failQuery = $true
    $message = syscheck 6>&1 | Out-String
    Assert ($message -match 'Failed services\s+could not' -and $message -match 'Events\s+could not') 'Query failure treated as an empty result'
    Assert ($message -notmatch 'All checks passed') 'Failed queries gave a clean bill of health'
    $failQuery = $false
    Assert ((syscheck 6>&1 | Out-String) -match 'All checks passed') 'Empty event query treated as a failure'
    $eventRows = @(
        [pscustomobject]@{ TimeCreated=[datetime]'2026-12-30 13:15:17'; LogName='System'; ProviderName='Microsoft-Windows-Test'; Id=2042; Level=2; Message="Config read failed`r`nError:`tAccess denied" }
        [pscustomobject]@{ TimeCreated=[datetime]'2026-12-30 13:15:01'; LogName='Application'; ProviderName='Example'; Id=17; Level=1; Message=$null }
    )
    $message = syscheck 6>&1 | Out-String
    Assert ($message.Contains('13:15:17  System · Test [2042]') -and $message.Contains('Config read failed Error: Access denied')) 'Event details missing or split across lines'
    Assert ($message.Contains('13:15:01  Application · Example [17]') -and $message.Contains('No message available')) 'Missing description hid a critical event'
    Assert ($message.Contains('2 error(s) this boot') -and $message.Contains('1 warning(s)')) 'Event details changed the summary count'

    $liveStatus = 'not synchronized'
    $syncTime = (Get-Date).AddMinutes(-87)
    Assert ((syscheck 6>&1 | Out-String) -match '!\s+Clock\s+not synced') 'Old sync hid a live clock warning'
    $timeService.Status = 'Stopped'
    $message = syscheck 6>&1 | Out-String
    Assert ($message -match '✓\s+Clock\s+last synced 1h 27m ago' -and $message.Contains('1 warning(s)')) 'Idle time service produced a false warning'
    $timeService.StartType = 'Disabled'
    Assert ((syscheck 6>&1 | Out-String) -match '!\s+Clock\s+Windows Time is disabled') 'Disabled time service reported healthy'
    $timeService.StartType = 'Manual'
    $syncTime = (Get-Date).AddDays(-8)
    Assert ((syscheck 6>&1 | Out-String) -match '!\s+Clock\s+last synced 8d') 'Stale sync reported healthy'
    $syncTime = (Get-Date).AddHours(1)
    Assert ((syscheck 6>&1 | Out-String) -match '!\s+Clock\s+could not verify') 'Future sync reported healthy'
    $syncTime = $null
    Assert ((syscheck 6>&1 | Out-String) -match '!\s+Clock\s+could not be checked') 'Absent clock history reported healthy'

    # Only run the native-command checks, never the deletion or elevation code.
    function gsudo($block) {
        $checks = $block.ToString().Split('>Temp Folder Cleanup')[0]
        if ($checks -match 'Remove-Item|Clear-RecycleBin') { throw 'Unexpected cleanup commands' }
        & ([scriptblock]::Create($checks.Substring(0, $checks.LastIndexOf('Write-Host'))))
    }
    function dism.exe { $script:LASTEXITCODE = 5 }
    function cleanmgr.exe { $script:LASTEXITCODE = 6 }
    $message = cleanup 6>&1 | Out-String
    Assert ($message -match 'DISM Failed: Exit code 5' -and $message -match 'Disk Cleanup Failed: Exit code 6') 'Maintenance failures were hidden'
    Assert ($message -notmatch 'Disk Cleanup completed') 'Failed cleanup reported success'
}
finally {
    $env:LOCALAPPDATA = $originalLocal
    $env:APPDATA = $originalRoaming
    if ((Split-Path -Parent $root) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        (Split-Path -Leaf $root) -like 'profile-tests-*') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
Write-Host "Passed $script:passed offline profile assertions."
