# Disposable repositories, files and fake font registrations only.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\helpers\reset-tools.ps1"
. "$PSScriptRoot\..\helpers\font-install.ps1"
$script:passed = 0
function Assert($Condition, $Message) {
    if (!$Condition) { throw $Message }
    $script:passed++
}
$script:resetFailures = [Collections.Generic.List[string]]::new()
$root = [IO.Directory]::CreateTempSubdirectory('reset-tests-').FullName
try {
    & {
        $fonts = [IO.Directory]::CreateDirectory("$root\fonts").FullName
        $marker = "$root\marker"
        $names = @(Get-MartianMonoFiles)
        Assert ($names.Count -eq 18) 'Unexpected managed font count'
        $registrations = @{}
        function Get-ItemProperty { $registrations }
        function Remove-ItemProperty($Name) { $registrations.Remove($Name) }
        foreach ($name in $names + 'MartianMonoCustom.ttf') {
            $registrations[(Get-FontRegistryName $name)] = $name
            [IO.File]::WriteAllText("$fonts\$name", 'font')
        }
        [IO.File]::WriteAllText($marker, 'version')
        $registrations[(Get-FontRegistryName $names[1])] = 'foreign.ttf'
        $lock = [IO.File]::Open("$fonts\$($names[0])",'Open','Read','None')
        try { Remove-ManagedFonts $fonts 'fake' $marker 3>$null 6>$null }
        finally { $lock.Dispose() }
        Assert ($script:resetFailures.Count -eq 1 -and $script:resetFailures[0].Contains($names[0])) 'Locked font omitted from report'
        Assert ($registrations.Count -eq 3 -and [IO.File]::Exists($marker)) 'Lost registration or marker after failure'
        Assert ((Get-ChildItem -LiteralPath $fonts -File).Count -eq 3) 'Failed font stopped other removals'
        $script:resetFailures.Clear()
        Remove-ManagedFonts $fonts 'fake' $marker 6>$null
        Assert (![IO.File]::Exists($marker) -and !$script:resetFailures.Count) 'Font retry failed'
        Assert ([IO.File]::Exists("$fonts\MartianMonoCustom.ttf") -and [IO.File]::Exists("$fonts\$($names[1])") -and $registrations.Count -eq 2) 'Unmanaged font removed'
    }

    & {
        $path = [IO.Directory]::CreateDirectory("$root\clone").FullName
        $repo = @{Name='clone'; Dest=$root; Path=$path; DisplayPath=$path; Url="$root\origin"}
        function Invoke-TestGit {
            & git -C $path -c user.name=ResetTests -c user.email=tests@example.invalid -c commit.gpgSign=false -c "core.hooksPath=$root\no-hooks" @args | Out-Null
            if ($LASTEXITCODE) { throw "Git fixture failed: $args" }
        }
        function Read-Host {
            $script:prompts++
            if ($changeDuringPrompt) { [IO.File]::WriteAllText("$path\late.txt", 'new') }
            'yes'
        }
        $script:prompts = 0
        Invoke-TestGit init -b main
        Invoke-TestGit remote add origin $repo.Url
        [IO.File]::WriteAllText("$path\tracked.txt", 'saved')
        [IO.File]::WriteAllText("$path\.gitignore", 'ignored.txt')
        Invoke-TestGit add .
        Invoke-TestGit commit -m 'initial'
        Invoke-TestGit update-ref refs/remotes/origin/main HEAD
        Assert (!(Get-RepoRemovalBlocker $repo)) 'Clean checkout blocked'
        foreach ($file in 'untracked.txt','ignored.txt') {
            [IO.File]::WriteAllText("$path\$file", 'local')
            Remove-SetupRepo $repo 3>$null
            Assert ([IO.File]::Exists("$path\$file") -and !$script:prompts) "Lost $file"
            [IO.File]::Delete("$path\$file")
        }
        [IO.File]::WriteAllText("$path\tracked.txt", 'edited')
        Remove-SetupRepo $repo 3>$null
        Assert (!$script:prompts -and [IO.File]::Exists("$path\tracked.txt")) 'Offered dirty repo for deletion'
        Invoke-TestGit add tracked.txt
        Assert ((Get-RepoRemovalBlocker $repo) -like '*modified*') 'Staged changes missed'
        Invoke-TestGit switch -c local
        Invoke-TestGit commit -m 'local only'
        Invoke-TestGit switch main
        Remove-SetupRepo $repo 3>$null
        Assert (!$script:prompts -and [IO.Directory]::Exists($path)) 'Offered unpushed branch for deletion'
        Invoke-TestGit update-ref refs/remotes/origin/local local
        Invoke-TestGit switch --detach main
        Invoke-TestGit commit --allow-empty -m 'detached'
        Assert ((Get-RepoRemovalBlocker $repo) -like '*commits*') 'Detached commit missed'
        Invoke-TestGit update-ref refs/remotes/origin/detached HEAD
        Invoke-TestGit switch main
        Invoke-TestGit remote set-url origin "$root\other"
        Assert ((Get-RepoRemovalBlocker $repo) -like '*origin*') 'Foreign checkout considered safe'
        Invoke-TestGit remote set-url origin $repo.Url
        $changeDuringPrompt = $true
        Remove-SetupRepo $repo 3>$null
        Assert ($script:prompts -eq 1 -and [IO.File]::Exists("$path\late.txt")) 'Change during prompt lost'
        [IO.File]::Delete("$path\late.txt")
        $changeDuringPrompt = $false
        Remove-SetupRepo $repo 6>$null
        Assert ($script:prompts -eq 2 -and ![IO.Directory]::Exists($path)) 'Confirmed clean checkout not removed'
    }

    Invoke-ResetStep 'first' { Write-Error 'failed first' } 3>$null
    Invoke-ResetStep 'second' { throw 'failed second' } 3>$null
    Invoke-ResetStep 'third' { $script:continued = $true }
    Assert ($script:continued -and $script:resetFailures.Count -eq 2 -and $script:resetFailures[1] -like 'second -*') 'Cleanup did not continue or report failures'
    # Run the reset entry point against stubs in a disposable checkout.
    # The real elevation helper, service controls and installers are never loaded.
    $sandbox = [IO.Directory]::CreateDirectory("$root\mock").FullName
    foreach ($dir in 'helpers','registry','home') { $null = [IO.Directory]::CreateDirectory("$sandbox\$dir") }
    Copy-Item -LiteralPath "$PSScriptRoot\..\_reset.ps1" -Destination $sandbox
    Copy-Item -LiteralPath "$PSScriptRoot\..\helpers\reset-tools.ps1" -Destination "$sandbox\helpers"
    [IO.File]::WriteAllText("$sandbox\home\dotfile", 'test')
    [IO.File]::WriteAllText("$sandbox\registry\registry.json", '{"HKLM":[{"path":"mock","values":[{"name":"fail"}]}],"HKCU":[{"path":"mock","values":[{"name":"later"}]}]}')
    foreach ($helper in 'backup-wg-configs','packages','font-install','wgm-helper','wpm-helper','registry-value','config-merge','repo-list') {
        [IO.File]::WriteAllText("$sandbox\helpers\$helper.ps1",'')
    }
    [IO.File]::WriteAllText("$sandbox\helpers\elevate.ps1", @'
$env:LOCALAPPDATA = $ConfigPath
$fail = Test-Path -LiteralPath "$ConfigPath\inject"
function Assert-Elevated {}
function Clear-Host {}
function Read-Host { 'yes' }
function Pause {}
'@)
    [IO.File]::WriteAllText("$sandbox\helpers\dotfiles.ps1", @'
function Remove-Symlink { if ($fail) { throw 'link failure' } }
function Restore-Settings { if ($fail) { @{Name='Mock app'; Error='settings failure'} } }
function Restore-T3Theme { @{Status='Skipped'} }
function Set-TrackedRegistryValue($Path,$Name) {
    if ($fail -and $Name -eq 'fail') { throw 'registry failure' }
    if ($Name -eq 'WINDOWS_CONFIG_PATH') { Write-Host 'Reached final step' }
    'Skipped'
}
function Set-StartSettingsShortcut {}
function Set-NotificationIconPreferences {}
function powershell.exe { $script:LASTEXITCODE = if ($fail) { 1 } else { 3 } }
function Remove-ManagedFonts { if ($fail) { throw 'font failure' } }
function Restore-TerminalFile($Path,[switch]$Settings) {
    if ($fail -and $Settings) { throw 'terminal failure' }
    'Skipped'
}
function Get-RepoList { 'sample' }
function Get-RepoEntry { @{} }
function Remove-SetupRepo { if ($fail) { throw 'repo failure' } }
function Remove-TunnelManager($Manager) {
    if ($fail) { return $false }
    if ($Manager -eq 'wpm') { return $null }
    return $true
}
function Remove-GitGetData([switch]$KeepWireproxy) {
    if (!$KeepWireproxy) { throw 'lost Wireproxy' }
    if ($fail) { return $false }
}
function Remove-ResetFile($Path) { if ($fail -and $Path -like '*betterfox_etag.txt') { throw 'cache failure' } }
function Get-WingetApps {}
function Get-PsModules {}
'@)
    $report = pwsh -NoProfile -NonInteractive -File "$sandbox\_reset.ps1" 2>&1 | Out-String
    Assert ($LASTEXITCODE -eq 0 -and $report -match 'RESET FINISHED' -and $report -match 'Reached final step') "Unexpected failure on skipped cleanup: $report"
    [IO.File]::WriteAllText("$sandbox\inject", 'simulate failures')
    $report = pwsh -NoProfile -NonInteractive -File "$sandbox\_reset.ps1" 2>&1 | Out-String
    Assert ($LASTEXITCODE -eq 1 -and $report -match 'RESET INCOMPLETE' -and $report -match 'Reached final step') "Missing final failure status: $report"
    $summary = ($report -split 'RESET INCOMPLETE')[-1]
    foreach ($detail in 'link failure','settings failure','registry failure','Store helper','font failure','terminal failure',
        'repo failure','WGM','WPM','GitGet','cache failure') {
        Assert ($summary.Contains($detail)) "Missing $detail in $summary"
    }
    Write-Host "Passed $script:passed offline reset assertions."
} finally {
    if ((Split-Path -Parent $root) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        (Split-Path -Leaf $root) -like 'reset-tests-*') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
