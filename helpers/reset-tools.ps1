# Keep independent cleanup steps running. The elevated entry point prints
# all failures together and returns a nonzero exit code if any step failed.
function Invoke-ResetStep([string]$Label, [scriptblock]$Action) {
    $ErrorActionPreference = 'Stop'
    try { & $Action }
    catch {
        $script:resetFailures.Add("$Label - $($_.Exception.Message)")
        Write-Warning $script:resetFailures[-1]
    }
}

function Remove-ResetFile([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -ErrorAction Stop)) { return }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a regular file at $Path"
    }
    Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
}

function Remove-ManagedFonts([string]$Directory, [string]$RegistryPath, [string]$Marker) {
    $before = $script:resetFailures.Count
    $registrations = Get-ItemProperty -LiteralPath $RegistryPath -ErrorAction Stop
    foreach ($name in Get-MartianMonoFiles) {
        Invoke-ResetStep "Font $name" {
            $value = Get-FontRegistryName $name
            $file = Join-Path $Directory $name
            if ($registrations.$value -ne $name) {
                if (Test-Path -LiteralPath $file) { Write-Host "Keeping font without matching registration: $name" }
                return
            }
            # A locked font must retain its registration for a later retry.
            Remove-ResetFile $file
            Remove-ItemProperty -LiteralPath $RegistryPath -Name $value -ErrorAction Stop
        }
    }
    if ($script:resetFailures.Count -eq $before) { Remove-ResetFile $Marker }
}

function Invoke-RepoCheck([string]$Path, [string[]]$Arguments) {
    $output = @(& git --no-optional-locks -C $Path @Arguments 2>&1)
    if ($LASTEXITCODE) { throw "Git $($Arguments[0]) failed (exit $LASTEXITCODE). Kept $Path." }
    $output
}

# Check local refs only. Never fetch, update or clean a repository during reset.
function Get-RepoRemovalBlocker($Repo) {
    $path = [IO.Path]::GetFullPath($Repo.Path)
    if (!$Repo.Name -or [IO.Path]::GetFileName($path) -ne $Repo.Name -or
        [IO.Path]::GetDirectoryName($path) -ne [IO.Path]::GetFullPath($Repo.Dest)) {
        throw "Unexpected repository path: $path"
    }
    foreach ($candidate in $Repo.Dest, $path, (Join-Path $path '.git')) {
        $item = Get-Item -LiteralPath $candidate -Force -ErrorAction Stop
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            return "unexpected link or non-directory at $candidate"
        }
    }
    $top = Invoke-RepoCheck $path @('rev-parse','--show-toplevel')
    if ([IO.Path]::GetFullPath($top) -ne $path) { return 'not the expected repository root' }
    $origin = Invoke-RepoCheck $path @('remote','get-url','origin')
    if ($origin -ne $Repo.Url) { return 'origin does not match the setup repository' }
    $trees = @(Invoke-RepoCheck $path @('worktree','list','--porcelain') | Where-Object { $_ -like 'worktree *' })
    if ($trees.Count -ne 1) { return 'linked worktrees' }
    if (Test-Path -LiteralPath "$path\.git\modules") { return 'local submodule data' }
    if (Invoke-RepoCheck $path @('status','--porcelain=v1','--untracked-files=normal','--ignored=matching','--ignore-submodules=none')) {
        return 'modified, untracked or ignored files'
    }
    if (Invoke-RepoCheck $path @('stash','list','-1','--format=%H')) { return 'saved stashes' }
    if (Invoke-RepoCheck $path @('rev-list','--max-count=1','HEAD','--branches','--tags','--not','--remotes=origin')) {
        return 'commits missing from local origin tracking refs'
    }
}

function Remove-SetupRepo($Repo) {
    $ErrorActionPreference = 'Stop'
    if (!(Test-Path -LiteralPath $Repo.Path)) { return }
    $reason = Get-RepoRemovalBlocker $Repo
    if ($reason) { Write-Warning "Keeping $($Repo.Name) - $reason"; return }
    $answer = Read-Host "Remove $($Repo.Name) ($($Repo.DisplayPath))? (y/N)"
    if ($answer.Trim() -notin 'y','yes') { return }
    # The working tree may have changed while the confirmation was open.
    $reason = Get-RepoRemovalBlocker $Repo
    if ($reason) { Write-Warning "Keeping $($Repo.Name) - $reason"; return }
    Remove-Item -LiteralPath $Repo.Path -Recurse -Force -ErrorAction Stop
    Write-Host "Removed $($Repo.Name)." -ForegroundColor Green
}

function Remove-TunnelManager {
    param(
        [Parameter(Mandatory)][ValidateSet('wgm','wpm')][string]$Manager,
        [Parameter(Mandatory)][string]$DataRoot,
        [Parameter(Mandatory)][string]$BackupRoot
    )

    try {
        $dir = Join-Path $DataRoot $Manager
        if ($Manager -eq 'wpm') {
            $services = Get-CimInstance Win32_Service -Filter "Name LIKE '%-wpm'" -ErrorAction Stop
            if ($services) {
                $answer = Read-Host "Existing WPM tunnels found. Back up configs and remove tunnels? (y/N)"
                if ($answer.Trim() -notin @("y", "yes")) { return $null }
            }
        }

        # Back up the whole tree, including WARP account files and inactive profiles.
        $hasData = Test-Path -LiteralPath $dir -ErrorAction Stop
        if ($hasData -and -not (Backup-Configs -SourcePath $dir -BackupDir (Join-Path $BackupRoot $Manager))) {
            return $false
        }
        if ($Manager -eq 'wgm') {
            if (-not (Remove-WgmTunnelServices -ConfigsDir (Join-Path $dir 'configs'))) { return $false }
        } else {
            foreach ($service in $services) {
                if (-not (Remove-WpmService -ServiceName $service.Name)) { return $false }
            }
        }
        if ($hasData) {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
            Write-Host "Removed local $Manager data" -ForegroundColor Green
        }
        return $true
    } catch {
        Write-Warning "Could not finish $Manager cleanup: $_"
        return $false
    }
}

function Remove-GitGetData {
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$BackupRoot,
        [switch]$KeepWireproxy
    )

    $dir = Join-Path $env:LOCALAPPDATA 'windows-config-files\gitget'
    $config = Join-Path $dir 'config.json'
    try {
        if (-not (Test-Path -LiteralPath $dir -ErrorAction Stop)) { return }
        if (!(Test-Path -LiteralPath $config -ErrorAction Stop)) {
            foreach ($name in 'apps', 'bin', 'cache', 'downloads') {
                if (Test-Path -LiteralPath (Join-Path $dir $name) -ErrorAction Stop) {
                    throw 'GitGet files remain but config.json is missing. Kept the directory.'
                }
            }
            # A prior successful reset may have left only user backups.
            return
        }
        if (-not (Backup-Configs -SourcePath $config -BackupDir (Join-Path $BackupRoot 'gitget'))) { return $false }
        if ($KeepWireproxy) {
            Write-Warning "Skipping GitGet removal to keep Wireproxy available for WPM."
            return
        }
        $answer = Read-Host "Remove gitget-managed apps and their config? (y/N)"
        if ($answer.Trim() -notin @("y", "yes")) { return }

        $before = Get-Content -LiteralPath $config -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        if ($before.apps -isnot [Collections.IDictionary]) { throw "Invalid GitGet config." }
        if (-not (Test-Path -LiteralPath $Tool -PathType Leaf -ErrorAction Stop)) { throw "GitGet tool missing." }
        $LASTEXITCODE = 0
        $output = & $Tool rm -All
        $ok = $?
        $output | Out-Host
        if (!$ok -or $LASTEXITCODE -ne 0) { throw "GitGet removal failed." }
        $after = Get-Content -LiteralPath $config -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        if ($after.apps -isnot [Collections.IDictionary] -or $after.apps.psbase.Count) {
            throw "GitGet did not finish removing tracked apps."
        }

        # Keep tracking until the last cleanup step. Leave user backups alone.
        foreach ($name in 'apps', 'bin', 'cache', 'downloads') {
            $path = Join-Path $dir $name
            if (Test-Path -LiteralPath $path -ErrorAction Stop) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
            }
        }
        Remove-Item -LiteralPath $config -Force -ErrorAction Stop
        if (-not (Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)) {
            Remove-Item -LiteralPath $dir -ErrorAction Stop
        }
    } catch {
        Write-Warning "GitGet cleanup incomplete: $_"
        return $false
    }
}
