# Exercise reset helpers with disposable data and simulated services only.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\helpers\backup-wg-configs.ps1"
. "$PSScriptRoot\..\helpers\reset-tools.ps1"
. "$PSScriptRoot\..\helpers\wgm-helper.ps1"
. "$PSScriptRoot\..\helpers\wpm-helper.ps1"
. "$PSScriptRoot\..\helpers\dotfiles.ps1"

$script:passed = 0
function Assert($condition, $message) {
    if (-not $condition) { throw $message }
    $script:passed++
}
function Read-Host { $answer }
function Get-CimInstance { $service }
function Disconnect-WgmTunnel { $script:attempts++; return $true }
function servy-cli {
    $script:attempts++
    'Simulated command output'
    $global:LASTEXITCODE = $exitCode
}

$oldLocal = $env:LOCALAPPDATA
$root = [IO.Directory]::CreateTempSubdirectory('cleanup-tests-').FullName
try {
    $env:LOCALAPPDATA = $root
    & {
        # Load the CLI functions without dispatching commands or touching services.
        foreach ($tool in 'wgm','wpm') {
            $ast = [Management.Automation.Language.Parser]::ParseFile(
                (Resolve-Path "$PSScriptRoot\..\tools\$tool.ps1"), [ref]$null, [ref]$null)
            foreach ($fn in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
                . ([scriptblock]::Create($fn.Extent.Text))
            }
        }
        $configsDir = $confDir = [IO.Directory]::CreateDirectory("$root\profiles").FullName
        $source = "$root\sample.conf"
        Set-Content -LiteralPath $source -Value 'original'
        _WgAdd test $source 6>$null
        Set-Content -LiteralPath $source -Value 'replacement'
        _WgAdd test $source 6>$null
        Assert ((Get-Content "$configsDir\test.conf") -eq 'original') 'WGM replaced an existing profile'
        $folder = [IO.Directory]::CreateDirectory("$configsDir\busy.conf").FullName
        Set-Content -LiteralPath "$folder\keep" -Value 'keep'
        _WgAdd busy $source 6>$null
        Assert ((Test-Path "$folder\keep") -and !(Test-Path "$folder\sample.conf")) 'WGM modified a conflicting folder'
        function fzf { $input | Select-Object -First 1 }
        Assert ((_PickConfig 'Remove' -ExcludeBuiltin).Name -eq 'test') 'WGM offered a built-in profile or folder for removal'

        function Get-Service($Name) { if (!$Name) { foreach ($n in 'first-wpm','other','last-wpm') { @{ Name=$n } } } }
        function gsudo { $script:LASTEXITCODE = 1; 'Simulated failure' }
        Set-Content -LiteralPath $source -Value "[Socks5]`r`nBindAddress = 0.0.0.0:1234`r`n" -NoNewline
        $message = _AddSocks first $source 1080 6>&1 | Out-String
        $saved = Get-Content "$confDir\first.conf" -Raw
        Assert ($saved -match 'BindAddress = 127\.0\.0\.1:1080\s+TunnelDomains = \.\*') 'WPM lost loopback or domain settings on Windows line endings'
        Assert ($message -match 'Failed to start' -and (Get-Content $source -Raw).Contains('0.0.0.0:1234')) 'WPM reported success or changed the source'
        Assert (!(_ServyBatchAction stop 'first-wpm')) 'Command output masked a failed WPM control action'
        function _ServyBatchAction($Verb, $ServiceNames) { $calls.Add("$Verb $ServiceNames"); $true }
        $calls = [Collections.Generic.List[string]]::new()
        _ControlTunnels start 6>$null
        _ControlTunnels restart -All 6>$null
        Assert (($calls -join ',') -eq 'start first-wpm,restart first-wpm last-wpm') 'WPM selected the wrong services'
    }
    $data = Join-Path $root 'windows-config-files'
    $backups = Join-Path $root 'backups'
    $blocked = Join-Path $root 'not-a-directory'
    Set-Content -LiteralPath $blocked -Value 'x'
    $answer = 'yes'
    $exitCode = 0
    $script:attempts = 0
    $service = $null

    foreach ($manager in 'wgm','wpm') {
        $dir = Join-Path $data $manager
        $relative = if ($manager -eq 'wgm') { 'configs\warp\wgcf-account.toml' } else { 'configs\inactive.conf' }
        $file = Join-Path $dir $relative
        [IO.Directory]::CreateDirectory((Split-Path -Parent $file)) | Out-Null
        Set-Content -LiteralPath $file -Value 'first'
        if ($manager -eq 'wgm') {
            Set-Content -LiteralPath "$dir\configs\warp\warp.conf" -Value 'warp'
            $service = [pscustomobject]@{Name='WireGuardTunnel$warp'; PathName="wg /tunnelservice $dir\configs\warp\warp.conf"}
        } else {
            $service = [pscustomobject]@{Name='inactive-wpm'}
        }
        $script:attempts = 0
        Assert (!(Remove-TunnelManager $manager $data $blocked)) "Ignored failed $manager backup"
        Assert ($script:attempts -eq 0 -and (Test-Path -LiteralPath $file)) "$manager removed before backup"
        Assert (!(Remove-TunnelManager $manager $data $backups)) "Ignored remaining $manager service"
        Assert ($script:attempts -gt 0 -and (Test-Path -LiteralPath $file)) "Lost $manager data after cleanup failure"
        $first = Get-ChildItem -LiteralPath "$backups\$manager" -Directory
        $service = $null
        Set-Content -LiteralPath $file -Value 'second'
        Assert (Remove-TunnelManager $manager $data $backups) "Failed to remove inactive $manager"
        Assert (!(Test-Path -LiteralPath $dir)) "Left $manager data behind"
        Assert ((Get-Content -LiteralPath (Join-Path $first.FullName $relative)) -eq 'first') "Overwrote first $manager backup"
        $last = Get-ChildItem -LiteralPath "$backups\$manager" -Directory | Where-Object Name -ne $first.Name
        Assert ((Get-Content -LiteralPath (Join-Path $last.FullName $relative)) -eq 'second') "Missing inactive $manager backup"
    }
    $exitCode = 1
    Assert (!(Remove-WpmService -ServiceName 'failed-wpm')) 'Native output masked failed uninstall'

    # A stub keeps this test independent of the installed apps and user PATH.
    $tool = Join-Path $root 'tool.ps1'
    $gitget = Join-Path $data 'gitget'
    $configPath = Join-Path $gitget 'config.json'
    [IO.Directory]::CreateDirectory("$gitget\bin") | Out-Null
    Set-Content -LiteralPath "$gitget\bin\app.exe", "$configPath.bak" -Value 'keep'
    Set-Content -LiteralPath $configPath -Value '{"apps":{"app":{}}}'
    Set-Content -LiteralPath $tool -Value 'Set-Content -LiteralPath $configPath -Value ''{"apps":{}}'''
    Assert ($false -eq (Remove-GitGetData $tool $blocked)) 'GitGet backup failure not reported'
    Remove-GitGetData $tool $backups -KeepWireproxy
    Assert ($false -eq (Remove-GitGetData "$root\missing.ps1" $backups)) 'Missing GitGet tool not reported'
    Assert ((Get-Content -LiteralPath $configPath) -match '"app"') 'Ran GitGet despite a blocked prerequisite'
    Set-Content -LiteralPath $tool -Value 'throw "locked"'
    Assert ($false -eq (Remove-GitGetData $tool $backups)) 'Failed GitGet removal not reported'
    Set-Content -LiteralPath $tool -Value 'return'
    Assert ($false -eq (Remove-GitGetData $tool $backups)) 'Partial GitGet removal not reported'
    Assert ((Test-Path -LiteralPath "$gitget\bin\app.exe") -and (Test-Path -LiteralPath $configPath)) 'Purged a failed removal'
    Set-Content -LiteralPath $tool -Value 'Set-Content -LiteralPath $configPath -Value ''{"apps":{}}'''
    Remove-GitGetData $tool $backups
    Assert (!(Test-Path -LiteralPath $configPath) -and !(Test-Path -LiteralPath "$gitget\bin")) 'Successful reset left GitGet data'
    Assert ((Get-Content -LiteralPath "$configPath.bak") -eq 'keep') 'Deleted an unrelated backup'
    Assert ($null -eq (Remove-GitGetData $tool $backups)) 'Backup-only GitGet directory caused a reset failure'

    # Exercise real GitGet dispatch and config replacement with only temporary paths.
    $tool = Join-Path $PSScriptRoot '..\tools\gitget.ps1'
    $exe = Join-Path $gitget 'bin\locked.exe'
    [IO.Directory]::CreateDirectory("$gitget\bin") | Out-Null
    Set-Content -LiteralPath $exe -Value 'locked'
    @{ apps = @{
        locked = @{ install_type='portable'; tag_family='v'; pattern_explicit=$false; bin_dir="$gitget\bin"; installed=@{path=$exe} }
        other = @{ install_type='installer'; tag_family='v'; pattern_explicit=$false }
    } } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $configPath
    $lock = [IO.File]::Open($exe, 'Open', 'Read', 'None')
    try {
        Assert ($false -eq (Remove-GitGetData $tool $backups)) 'Real locked app was reported as removed'
        $remaining = (Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json).apps
        Assert ($remaining.locked -and !$remaining.other) 'Failed to persist partial removal'
    } finally { $lock.Dispose() }
    Remove-GitGetData $tool $backups
    Assert (!(Test-Path -LiteralPath $exe) -and !(Test-Path -LiteralPath $configPath)) 'Failed to retry GitGet reset'

    $path = Join-Path $root 'profile'
    $target = Join-Path $root 'source'
    Set-Content -LiteralPath $target -Value 'source'
    Set-Content -LiteralPath $path -Value 'original'
    Set-Content -LiteralPath "$path.bak" -Value 'older'
    Assert ((Set-Symlink $path $target) -eq 'Skipped') 'Existing backup not reported as a skip'
    Remove-Symlink $path $target
    Assert ((Get-Content -LiteralPath $path) -eq 'original' -and (Get-Content -LiteralPath "$path.bak") -eq 'older') 'Overwrote a backup'
    [IO.File]::Delete("$path.bak")
    & {
        function New-Item { throw 'Simulated link creation failure' }
        Assert ((Set-Symlink $path $target) -eq 'Failed') 'Link creation failure missing from setup results'
    }
    Assert ((Get-Content -LiteralPath $path) -eq 'original' -and !(Test-Path -LiteralPath "$path.bak")) 'Link failure lost the original'

    $linkStatus = Set-Symlink $path $target
    if ((Get-Item -LiteralPath $path).LinkType -eq 'SymbolicLink') {
        Assert ($linkStatus -eq 'Succeeded') 'New link not reported as successful'
        Assert ((Set-Symlink $path $target) -eq 'Current') 'Existing link not detected'
        Assert ((Set-Symlink $path "$target-other") -eq 'Skipped') 'Conflicting link not reported as skipped'
        Remove-Symlink $path "$target-other"
        Assert (Test-DotfileLink (Get-Item -LiteralPath $path) $target) 'Changed a link belonging to another target'
        Assert ((Get-Content -LiteralPath "$path.bak") -eq 'original') 'Repeat setup replaced the original'
        Remove-Symlink $path $target
        Assert ((Get-Content -LiteralPath $path) -eq 'original') 'Reset did not restore the original'
    } else {
        Assert ($linkStatus -eq 'Failed') 'Unavailable link creation not reported'
        Assert ((Get-Content -LiteralPath $path) -eq 'original') 'Failed symlink creation lost the original'
        Write-Warning 'Real link creation unavailable. Skipped successful link and unlink tests.'
    }
    Write-Host "Passed $script:passed cleanup assertions."
} finally {
    $env:LOCALAPPDATA = $oldLocal
    if ((Split-Path -Parent $root) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        (Split-Path -Leaf $root) -like 'cleanup-tests-*') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
