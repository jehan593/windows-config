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
    [pscustomobject]@{ Id='Demo.App'; InstalledVersion='1'; AvailableVersions=@('2'); IsUpdateAvailable=$true }
}
function _FzfWingetPicker { 'Demo.App' }
$wingetCode = $storeCode = 0
upp -all 6>$null
upp 6>$null
Assert ($commands[0] -like 'winget upgrade --all --source winget --include-unknown *') 'Wrong bulk upgrade flags'
Assert ($commands[1] -eq 'winget upgrade --id Demo.App --exact --interactive --source winget') 'Selected upgrade lost source or ID'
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
function gitget { $script:LASTEXITCODE = 1 }
function gsudo { $script:LASTEXITCODE = 0 }
function _UpfCompute { @{ Status='ok'; Current=1; Results=@(@{Name='test'; Outcome='failed'}) } }
function _UrepCompute { [pscustomobject]@{Kind='failed'; Name='example'} }
function _UpcCompute { $script:ranLast = $true; @{Ok=$true;Output=@()} }
$report = upall 6>&1 | Out-String
Assert ($commands -contains 'winget source update --name winget') 'Source refresh was not scoped'
Assert ($commands -contains 'store updates --apply') 'Store update changed or was skipped'
Assert $script:ranLast 'An earlier failure stopped independent updates'
Assert ($report -match 'Failed sections: GitGet, WinGet source, WinGet, Betterfox, Microsoft Store, Cloned repos\s*$') 'Wrong failure summary'
Write-Host "Passed $script:passed offline update assertions." -ForegroundColor Green
