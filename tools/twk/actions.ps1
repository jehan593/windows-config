# ==============================================================================
# TWEAK ACTIONS
# ==============================================================================

function _Invoke-Confirm([string]$Prompt)
{
    $reply = Read-Host $Prompt
    if ([string]::IsNullOrWhiteSpace($reply)) { return $true }
    return $reply -match '^(y|yes)$'
}

function _Show-Preview([object[]]$Items, [switch]$IsReset)
{
    $label = if ($IsReset) { "Reset" } else { "Apply" }
    Write-Host "`n$label preview ($($Items.Count) selected)" -ForegroundColor Cyan
    foreach ($t in $Items)
    {
        $lines = @(if ($IsReset) { $t.ResetPreview } else { $t.Preview })
        Write-Host "  [$($t.Number)] " -ForegroundColor Cyan -NoNewline
        Write-Host $lines[0]
        foreach ($line in $lines | Select-Object -Skip 1) { Write-Host "       $line" }
        foreach ($detail in $t.StatusDetails) { Write-Host "       $detail" -ForegroundColor Yellow }
    }
    if ($IsReset -and ($Items | Where-Object { !$_.Apply })) {
        Write-Host '  Registry and service reset keeps later edits and skips settings without a saved original.' -ForegroundColor Yellow
    }
    if (!$IsReset -and ($Items | Where-Object { Test-TwkFirewall $_ })) {
        Write-Host '  Firewall rules cover inbound and outbound traffic on all profiles. System DNS is unchanged.' -ForegroundColor Yellow
    }
    Write-Host ""
}

function Repair-CodexWinGetLink
{
    $root = "$env:LOCALAPPDATA\Microsoft\WinGet"
    $link = "$root\Links\codex.exe"
    if ([System.IO.File]::Exists($link) -or [System.IO.Directory]::Exists($link)) { Write-Host "Keeping existing $link."; return }

    $targets = @(Get-ChildItem "$root\Packages\OpenAI.Codex_*\codex*.exe" -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^codex(?:-(?:x86_64|aarch64)-pc-windows-msvc)?\.exe$' })
    if ($targets.Count -ne 1) { Write-Warning "Expected one WinGet Codex executable, found $($targets.Count)."; return }

    gsudo {
        param($path, $target)
        New-Item -ItemType SymbolicLink -Path $path -Target $target -Force
    } -args $link, $targets[0].FullName
}

function _Apply_RemoveGitContextMenu
{
    $paths = @(
        "HKLM:\SOFTWARE\Classes\Directory\shell\git_gui"
        "HKLM:\SOFTWARE\Classes\Directory\shell\git_shell"
        "HKLM:\SOFTWARE\Classes\Directory\Background\shell\git_gui"
        "HKLM:\SOFTWARE\Classes\Directory\Background\shell\git_shell"
    )
    gsudo {
        param($targetPaths)
        foreach ($path in $targetPaths)
        {
            $lastPart = $path -split '\\' | Select-Object -Last 1
            $cleanName = if ($lastPart -eq "git_gui") { "Git GUI" } else { "Git Bash" }
            $context = if ($path -match "Background") { "background menu" } else { "folder menu" }
            try {
                Remove-Item -Path $path -Recurse -Force -ErrorAction Stop
                Write-Host "Removed $cleanName from $context." -ForegroundColor Green
            } catch {
                Write-Host "Skip $cleanName ($context): $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    } -args (,$paths)
}

function _Apply_EditWithNeovim
{
    $nvimPath = (Get-Command nvim -ErrorAction SilentlyContinue).Source
    if (-not $nvimPath) { Write-Host "Neovim not found on PATH." -ForegroundColor Red; return }
    gsudo {
        param($path)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $shell = $hklm.CreateSubKey("SOFTWARE\Classes\*\shell\EditWithNeovim")
            $shell.SetValue("", "Edit with Neovim")
            $shell.SetValue("Icon", "$path,0")
            $cmd = $shell.CreateSubKey("command")
            $cmd.SetValue("", "wt.exe nvim `"%1`"")
            $cmd.Close(); $shell.Close()
            Write-Host "Added 'Edit with Neovim'." -ForegroundColor Green
        } catch {
            Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    } -args $nvimPath
}

function _Reset_EditWithNeovim
{
    gsudo {
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = "SOFTWARE\Classes\*\shell\EditWithNeovim"
            $existing = $hklm.OpenSubKey($key)
            if ($existing) { $existing.Close(); $hklm.DeleteSubKeyTree($key); Write-Host "Removed 'Edit with Neovim'." -ForegroundColor Green }
            else { Write-Host "Not present: Edit with Neovim." -ForegroundColor Yellow }
        } catch {
            Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function Set-OpenCodeMenu([switch]$Reset)
{
    if (!$Reset) {
        $opencodeExe = (Get-Command opencode -CommandType Application -ErrorAction Ignore).Source
        if (!$opencodeExe) {
            Write-Warning 'OpenCode not found on PATH. Skipping its context menu.'
            return
        }
    }
    $targets = @(
        @{ Parent = "SOFTWARE\Classes\Directory\shell"; Cmd = 'wt.exe -d "%1" opencode'; Label = 'folder menu' }
        @{ Parent = "SOFTWARE\Classes\Directory\Background\shell"; Cmd = 'wt.exe -d "%V" opencode'; Label = 'folder background menu' }
    )
    foreach ($t in $targets) {
        $command = if (!$Reset) { $t.Cmd }
        gsudo {
            param($parent, $cmd, $icon, $label)
            try {
                $hklm = [Microsoft.Win32.Registry]::LocalMachine
                $parentKey = $hklm.OpenSubKey($parent, $true)
                $removed = $false
                if ($parentKey) {
                    foreach ($sub in $parentKey.GetSubKeyNames()) {
                        if ($sub -like 'OpenWithOpenCode*') {
                            $parentKey.DeleteSubKeyTree($sub)
                            $removed = $true
                        }
                    }
                    $parentKey.Close()
                }
                if (!$cmd) {
                    if ($removed) { Write-Host "Removed 'Open with Opencode' from $label." -ForegroundColor Green }
                    else { Write-Host "Not present: Open with Opencode ($label)." -ForegroundColor Yellow }
                    return
                }
                $shell = $hklm.CreateSubKey("$parent\OpenWithOpenCode")
                $shell.SetValue("", "Open with Opencode")
                if ($icon) { $shell.SetValue("Icon", $icon) }
                $cmdKey = $shell.CreateSubKey("command")
                $cmdKey.SetValue("", $cmd)
                $cmdKey.Close(); $shell.Close()
                Write-Host "Added 'Open with Opencode' to $label." -ForegroundColor Green
            } catch {
                Write-Host "Failed ($label): $($_.Exception.Message)" -ForegroundColor Red
            }
        } -args $t.Parent, $command, $opencodeExe, $t.Label
    }
}

# Keep each verb in its own gsudo call. Pass the finished command through -args
# so nested quotes and Explorer placeholders survive elevation.
function New-MenuCommand($Log, $Title, $Command, $Success) {
    $template = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''twk-@LOG@-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); ' +
                'Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c @COMMAND@ & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); ' +
                '$o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; ' +
                'Add-Type -AssemblyName System.Windows.Forms; ' +
                'if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''@SUCCESS@'' + [char]10 + [char]10 + ''%1'', ''@TITLE@'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''@TITLE@'', ''OK'', ''Exclamation'') }"'
    $template.Replace('@LOG@', $Log).Replace('@TITLE@', $Title).Replace('@COMMAND@', $Command).Replace('@SUCCESS@', $Success)
}

function Set-TakeOwnershipMenu([switch]$Reset)
{
    gsudo {
        param($resetMenu)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $removed = $false
            foreach ($stale in @("SOFTWARE\Classes\*\shell\TakeOwnership",
                                "SOFTWARE\Classes\*\shell\runas",
                                "SOFTWARE\Classes\Directory\shell\TakeOwnership",
                                "SOFTWARE\Classes\Drive\shell\runas")) {
                $existing = $hklm.OpenSubKey($stale)
                if ($existing) { $existing.Close(); $hklm.DeleteSubKeyTree($stale); $removed = $true }
            }
            if ($resetMenu) {
                if ($removed) { Write-Host "Removed 'Take Ownership' context menu entries." -ForegroundColor Green }
                else { Write-Host "Not present: Take Ownership." -ForegroundColor Yellow }
            }
        } catch {
            if ($resetMenu) { Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red; return }
            Write-Host "Failed to clear previous verbs: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    } -args $Reset.IsPresent
    if ($Reset) { return }
    $ok = $LASTEXITCODE -eq 0

    $verbs = @(
        @{ Kind='file';   Path='*\shell\TakeOwnership';         Command='takeown /f \"%1\" > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c /l >> \"'' + $r + ''\" 2>&1' }
        @{ Kind='folder'; Path='Directory\shell\TakeOwnership'; Command='takeown /f \"%1\" /r /d y > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c /l /q >> \"'' + $r + ''\" 2>&1' }
        @{ Kind='drive';  Path='Drive\shell\runas';             Command='takeown /f \"%1\" /r /d y > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c >> \"'' + $r + ''\" 2>&1' }
    )
    foreach ($verb in $verbs) {
        $cmd = New-MenuCommand 'to' 'Take Ownership' $verb.Command 'Ownership taken:'
        gsudo {
            param($cmd, $path, $kind)
            try {
                $key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey("SOFTWARE\Classes\$path")
                $key.SetValue("", "Take Ownership")
                $key.SetValue("HasLUAShield", "")
                $key.SetValue("NoWorkingDirectory", "")
                if ($kind -eq 'file') {
                    $key.SetValue("NeverDefault", "")
                } else {
                    $key.SetValue("Position", "middle")
                    if ($kind -eq 'folder') {
                        $key.SetValue("AppliesTo", 'NOT (System.ItemPathDisplay:="C:\Users" OR System.ItemPathDisplay:="C:\ProgramData" OR System.ItemPathDisplay:="C:\Windows" OR System.ItemPathDisplay:="C:\Windows\System32" OR System.ItemPathDisplay:="C:\Program Files" OR System.ItemPathDisplay:="C:\Program Files (x86)")')
                    } else {
                        $key.SetValue("AppliesTo", 'NOT (System.ItemPathDisplay:="C:\")')
                    }
                }
                $cmdKey = $key.CreateSubKey("command")
                $cmdKey.SetValue("", $cmd)
                $cmdKey.SetValue("IsolatedCommand", $cmd)
                $cmdKey.Close(); $key.Close()
            } catch { Write-Host "Failed to add $kind verb: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
        } -args $cmd, $verb.Path, $verb.Kind
        if ($LASTEXITCODE -ne 0) { $ok = $false }
    }
    if ($ok) { Write-Host "Added 'Take Ownership' to file/folder/drive menus." -ForegroundColor Green }
}

function Set-FirewallMenu([switch]$Reset)
{
    gsudo {
        param($resetMenu)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $parentRel = "SOFTWARE\Classes\exefile\shell\RegtwkFirewall"
            $removed = $false
            foreach ($old in @($parentRel, "SOFTWARE\Classes\*\shell\RegtwkFirewall", "SOFTWARE\Classes\exefile\shell\WinhanceFirewall")) {
                $existing = $hklm.OpenSubKey($old)
                if ($existing) { $existing.Close(); $hklm.DeleteSubKeyTree($old); $removed = $true }
            }
            if ($resetMenu) {
                if ($removed) { Write-Host "Removed 'Windows Firewall' context menu." -ForegroundColor Green }
                else { Write-Host "Not present: Windows Firewall menu." -ForegroundColor Yellow }
                return
            }
            $parent = $hklm.CreateSubKey($parentRel)
            $parent.SetValue("MUIVerb", "Windows Firewall")
            $parent.SetValue("Icon", "FirewallControlPanel.dll,0")
            $parent.SetValue("SubCommands", "")
            $parent.Close()
        } catch {
            if ($resetMenu) { Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red; return }
            Write-Host "Failed to add firewall submenu: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    } -args $Reset.IsPresent
    if ($Reset) { return }
    $ok = $LASTEXITCODE -eq 0

    $clear = 'netsh advfirewall firewall delete rule name=\"twk allow: %1\" > \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall delete rule name=\"twk block: %1\" >> \"'' + $r + ''\" 2>&1'
    $verbs = @(
        @{ Key='01Allow';  Label='Allow through Windows Firewall'; Success='Allowed through Windows Firewall:'; Rule='allow' }
        @{ Key='02Block';  Label='Block in Windows Firewall';      Success='Blocked in Windows Firewall:';      Rule='block' }
        @{ Key='03Remove'; Label='Remove twk rules';               Success='Removed twk firewall rules:';       Rule='remove' }
    )
    foreach ($verb in $verbs) {
        $command = $clear
        if ($verb.Rule -ne 'remove') {
            foreach ($direction in 'in','out') {
                $command += ' & netsh advfirewall firewall add rule name=\"twk {0}: %1\" dir={1} action={0} program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1' -f $verb.Rule, $direction
            }
        }
        $cmd = New-MenuCommand 'fw' 'Windows Firewall' $command $verb.Success
        gsudo {
            param($cmd, $name, $label)
            try {
                $key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey("SOFTWARE\Classes\exefile\shell\RegtwkFirewall\shell\$name")
                $key.SetValue("MUIVerb", $label)
                $key.SetValue("HasLUAShield", "")
                $cmdKey = $key.CreateSubKey("command")
                $cmdKey.SetValue("", $cmd)
                $cmdKey.Close(); $key.Close()
            } catch { Write-Host "Failed to add $name verb: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
        } -args $cmd, $verb.Key, $verb.Label
        if ($LASTEXITCODE -ne 0) { $ok = $false }
    }
    if ($ok) { Write-Host "Added 'Windows Firewall' submenu to .exe files." -ForegroundColor Green }
}

function _Apply_CleanupImage
{
    Write-Host "Running DISM /StartComponentCleanup /ResetBase ..." -ForegroundColor DarkGray
    gsudo DISM /Online /Cleanup-Image /StartComponentCleanup /ResetBase
    if ($LASTEXITCODE -eq 0) { Write-Host "Cleanup complete." -ForegroundColor Green }
    else { Write-Host "DISM failed (exit $LASTEXITCODE)." -ForegroundColor Red }
}

function _Apply_RepairImageAndSfc
{
    Write-Host "Running DISM /RestoreHealth ..." -ForegroundColor DarkGray
    gsudo DISM /Online /Cleanup-Image /RestoreHealth
    if ($LASTEXITCODE -ne 0) {
        Write-Host "DISM failed (exit $LASTEXITCODE). Skipping SFC." -ForegroundColor Red
        return
    }
    Write-Host "Image restore complete." -ForegroundColor Green

    Write-Host "Running sfc /scannow ..." -ForegroundColor DarkGray
    gsudo sfc /scannow
    if ($LASTEXITCODE -eq 0) { Write-Host "SFC scan complete." -ForegroundColor Green }
    else { Write-Host "SFC finished (exit $LASTEXITCODE)." -ForegroundColor Yellow }
}

function _Apply_ClearIconCache
{
    try {
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Remove-Item "$env:LOCALAPPDATA\IconCache.db","$env:LOCALAPPDATA\Microsoft\Windows\Explorer\iconcache*" -Force -ErrorAction SilentlyContinue
        Start-Process explorer.exe
        Write-Host "Icon cache cleared and Explorer restarted." -ForegroundColor Green
    } catch {
        Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
    }
}
function Set-FdmFirewall {
    param([switch]$Restore)

    $paths = @(
        "$env:LOCALAPPDATA\Programs\Softdeluxe\Free Download Manager\fdm.exe"
        "$env:ProgramFiles\Free Download Manager\fdm.exe"
        "${env:ProgramFiles(x86)}\Free Download Manager\fdm.exe"
        (Get-Process fdm -ErrorAction SilentlyContinue).Path
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Sort-Object -Unique
    if (!$Restore -and !$paths) { Write-Warning 'FDM not found. Start FDM and retry.'; return }

    Set-LoopbackFirewall -App FDM -Programs $paths -Restore:$Restore
}

function Set-OvdFirewall {
    param([switch]$Restore)

    $paths = @(
        "$env:LOCALAPPDATA\Open Video Downloader\open-video-downloader.exe"
        "$env:ProgramFiles\Open Video Downloader\open-video-downloader.exe"
        (Get-Process open-video-downloader -ErrorAction SilentlyContinue).Path
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Sort-Object -Unique
    if (!$Restore -and !$paths) { Write-Warning 'Open Video Downloader not found. Start it and retry.'; return }

    # Include bundled tools even before the app downloads them on first launch.
    $bin = "$env:APPDATA\com.jelleglebbeek.youtube-dl-gui\bin"
    $helpers = foreach ($file in 'yt-dlp.exe','ffmpeg.exe','ffprobe.exe','deno.exe') {
        Join-Path $bin $file
    }
    Set-LoopbackFirewall -App OVD -Programs (@($paths) + $helpers) -Restore:$Restore
}

function Set-BrowserFirewall {
    param([ValidateSet('Firefox','MullvadBrowser')][string]$App, [switch]$Restore)

    # Tor Browser also uses firefox.exe. Only target known browser install paths.
    $paths = @(
        if ($App -eq 'Firefox') {
            "$env:ProgramFiles\Mozilla Firefox\firefox.exe"
            "${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe"
            "$env:LOCALAPPDATA\Mozilla Firefox\firefox.exe"
        } else {
            "$env:LOCALAPPDATA\Mullvad\MullvadBrowser\Release\mullvadbrowser.exe"
            "$env:ProgramFiles\Mullvad\MullvadBrowser\Release\mullvadbrowser.exe"
        }
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Sort-Object -Unique
    if (!$Restore -and !$paths) { Write-Warning "$App not found in standard install locations."; return }
    Set-LoopbackFirewall -App $App -Programs $paths -Restore:$Restore
}

function Set-LoopbackFirewall {
    param([ValidateSet('FDM','OVD','Firefox','MullvadBrowser')][string]$App, [string[]]$Programs, [switch]$Restore)

    gsudo {
        param($app, $restoreRules, $programs)
        $ErrorActionPreference = 'Stop'
        $group = "twk-$app-Loopback"
        $rules = Get-NetFirewallRule | Where-Object Group -eq $group
        if ($restoreRules) {
            if ($rules) {
                $rules | Remove-NetFirewallRule
                Write-Host "Removed the twk $app firewall rules." -ForegroundColor Green
            } else {
                Write-Host "No twk $app firewall rules to remove." -ForegroundColor Gray
            }
            return
        }
        # Exclude 127.0.0.0/8 and ::1 from the blocks. Explicit blocks override allows.
        $remote = @('0.0.0.0-126.255.255.255','128.0.0.0-255.255.255.255','::2-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff')
        foreach ($exe in $programs) {
            foreach ($direction in 'Inbound','Outbound') {
                $label = "twk $app $direction - $exe"
                $existing = $rules | Where-Object DisplayName -eq $label
                if ($existing) {
                    $existing | Set-NetFirewallRule -Enabled True -Action Block -Profile Any -Direction $direction -Program $exe -RemoteAddress $remote
                } else {
                    New-NetFirewallRule -Group $group -DisplayName $label -Direction $direction -Action Block -Profile Any -Program $exe -RemoteAddress $remote | Out-Null
                }
            }
        }
        Write-Host "Applied $app firewall rules. Direct inbound and outbound connections are blocked outside loopback." -ForegroundColor Green
    } -args $App, $Restore.IsPresent, @($Programs)
}
