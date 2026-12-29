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
            $loaded = @(Get-Command cup,gitget,twk,wgm | Where-Object { $_.ScriptBlock.File -eq $profilePath })
            Assert ($loaded.Count -eq 4) 'Missing utilities stopped profile loading'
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

    function Invoke-WebRequest {
        if ($status -eq 200) { return @{Content='// sample'; Headers=@{ETag='e1'}} }
        $response = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$status)
        throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Test response', $response)
    }
    $status = 200
    $fresh = _GetBetterfoxUserJs
    $status = 304
    $same = _GetBetterfoxUserJs
    Assert (!$fresh.Offline -and !$same.Offline -and $fresh.Hash -eq $same.Hash) 'HTTP 304 did not validate the cache'
    $status = 503
    $stale = _GetBetterfoxUserJs
    Assert ($stale.Offline -and $stale.Hash -eq $fresh.Hash) 'HTTP failure lost the offline marker or content'
    & {
        function Invoke-WebRequest { throw 'Network unavailable' }
        Assert (_GetBetterfoxUserJs).Offline 'Network failure was treated as a validated cache'
    }
    $null = New-Item -ItemType Directory -Path "$root\Mozilla\Firefox\Profiles\test" -Force
    $update = _UpfCompute
    Assert ($update.Offline -and $update.Results[0].Outcome -eq 'updated') 'Offline update lost cache fallback'
    $message = upf -Precomputed (_UpfCompute) 6>&1 | Out-String
    Assert ($message -match 'cached settings' -and $message -notmatch 'up to date') 'Offline update claimed freshness'

    function Get-CimInstance {
        [CmdletBinding()] param($ClassName,$Filter)
        switch ($ClassName) {
            Win32_OperatingSystem { @{LastBootUpTime=Get-Date; TotalVisibleMemorySize=8192; FreePhysicalMemory=4096} }
            Win32_Service { if ($failQuery) { Write-Error 'Service lookup failed' } }
            Win32_LogicalDisk { [pscustomobject]@{Size=10GB;FreeSpace=5GB;DeviceID='Example'} }
        }
    }
    function Get-PhysicalDisk { [pscustomobject]@{HealthStatus='Healthy';FriendlyName='Example'} }
    function Get-WinEvent {
        [CmdletBinding()] param($FilterHashtable)
        if ($failQuery) { Write-Error 'Access denied' }
        Write-Error 'No matches' -ErrorId NoMatchingEventsFound
    }
    function Test-Path { $false }
    function w32tm { $script:LASTEXITCODE=0; 'synced' }
    $failQuery = $true
    $message = syscheck 6>&1 | Out-String
    Assert ($message -match 'Failed services\s+could not' -and $message -match 'Events\s+could not') 'Query failure treated as an empty result'
    Assert ($message -notmatch 'All checks passed') 'Failed queries gave a clean bill of health'
    $failQuery = $false
    Assert ((syscheck 6>&1 | Out-String) -match 'All checks passed') 'Empty event query treated as a failure'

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
