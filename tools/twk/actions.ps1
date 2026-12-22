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
    Write-Host "`n$label preview:" -ForegroundColor Blue
    foreach ($t in $Items)
    {
        Write-Host "`n  [$($t.Id)] $($t.Name)" -ForegroundColor Cyan
        $lines = if ($IsReset) { $t.ResetPreview } else { $t.Preview }
        foreach ($line in @($lines)) { Write-Host "    - $line" -ForegroundColor DarkGray }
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

function _Apply_WindowsUpdateReboots
{
    gsudo {
        try {
            if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU")) {
                New-Item -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -Force | Out-Null
            }
            Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -Name "NoAutoRebootWithLoggedOnUsers" -Value 1 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -Name "AUPowerManagement" -Value 0 -Type DWord -Force -ErrorAction Stop
            Write-Host "Disabled Windows Update auto reboots." -ForegroundColor Green
        } catch {
            Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function _Reset_WindowsUpdateReboots
{
    gsudo {
        try {
            $path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
            if (Test-Path $path) {
                Remove-ItemProperty -Path $path -Name "NoAutoRebootWithLoggedOnUsers" -ErrorAction SilentlyContinue
                Remove-ItemProperty -Path $path -Name "AUPowerManagement" -ErrorAction SilentlyContinue
            }
            Write-Host "Restored Windows Update auto reboot defaults." -ForegroundColor Green
        } catch {
            Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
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

function _Apply_OpenWithOpenCode
{
    $opencodeExe = (Get-Command opencode -ErrorAction SilentlyContinue).Source
    $targets = @(
        @{ Parent = "SOFTWARE\Classes\Directory\shell"; Cmd = 'wt.exe -d "%1" opencode'; Label = "folder menu" }
        @{ Parent = "SOFTWARE\Classes\Directory\Background\shell"; Cmd = 'wt.exe -d "%V" opencode'; Label = "folder background menu" }
    )
    foreach ($t in $targets)
    {
        gsudo {
            param($parent, $cmd, $icon, $label)
            try {
                $hklm = [Microsoft.Win32.Registry]::LocalMachine
                $parentKey = $hklm.OpenSubKey($parent, $true)
                if ($parentKey) {
                    foreach ($sub in @($parentKey.GetSubKeyNames())) {
                        if ($sub -like "OpenWithOpenCode*") { $parentKey.DeleteSubKeyTree($sub) }
                    }
                    $parentKey.Close()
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
        } -args $t.Parent, $t.Cmd, $opencodeExe, $t.Label
    }
}

function _Reset_OpenWithOpenCode
{
    $parents = @("SOFTWARE\Classes\Directory\shell", "SOFTWARE\Classes\Directory\Background\shell")
    foreach ($parent in $parents)
    {
        gsudo {
            param($parent)
            try {
                $hklm = [Microsoft.Win32.Registry]::LocalMachine
                $parentKey = $hklm.OpenSubKey($parent, $true)
                $removed = $false
                if ($parentKey) {
                    foreach ($sub in @($parentKey.GetSubKeyNames())) {
                        if ($sub -like "OpenWithOpenCode*") { $parentKey.DeleteSubKeyTree($sub); $removed = $true }
                    }
                    $parentKey.Close()
                }
                $where = if ($parent -match "Background") { "folder background menu" } else { "folder menu" }
                if ($removed) { Write-Host "Removed 'Open with Opencode' from $where." -ForegroundColor Green }
                else { Write-Host "Not present: Open with Opencode ($where)." -ForegroundColor Yellow }
            } catch {
                Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
            }
        } -args $parent
    }
}
function _Apply_TakeOwnership
{
    $ok = $true
    gsudo {
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            foreach ($stale in @("SOFTWARE\Classes\*\shell\TakeOwnership",
                                "SOFTWARE\Classes\*\shell\runas",
                                "SOFTWARE\Classes\Directory\shell\TakeOwnership",
                                "SOFTWARE\Classes\Drive\shell\runas")) {
                $existing = $hklm.OpenSubKey($stale)
                if ($existing) { $existing.Close(); $hklm.DeleteSubKeyTree($stale) }
            }
        } catch {
            Write-Host "Failed to clear previous verbs: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''twk-to-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c takeown /f \"%1\" > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c /l >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Ownership taken:'' + [char]10 + [char]10 + ''%1'', ''Take Ownership'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Take Ownership'', ''OK'', ''Exclamation'') }"'
    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\*\shell\TakeOwnership")
            $key.SetValue("", "Take Ownership")
            $key.SetValue("HasLUAShield", "")
            $key.SetValue("NoWorkingDirectory", "")
            $key.SetValue("NeverDefault", "")
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd); $cmdKey.SetValue("IsolatedCommand", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch { Write-Host "Failed to add file verb: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''twk-to-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c takeown /f \"%1\" /r /d y > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c /l /q >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Ownership taken:'' + [char]10 + [char]10 + ''%1'', ''Take Ownership'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Take Ownership'', ''OK'', ''Exclamation'') }"'
    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\Directory\shell\TakeOwnership")
            $key.SetValue("", "Take Ownership")
            $key.SetValue("AppliesTo", 'NOT (System.ItemPathDisplay:="C:\Users" OR System.ItemPathDisplay:="C:\ProgramData" OR System.ItemPathDisplay:="C:\Windows" OR System.ItemPathDisplay:="C:\Windows\System32" OR System.ItemPathDisplay:="C:\Program Files" OR System.ItemPathDisplay:="C:\Program Files (x86)")')
            $key.SetValue("HasLUAShield", ""); $key.SetValue("NoWorkingDirectory", ""); $key.SetValue("Position", "middle")
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd); $cmdKey.SetValue("IsolatedCommand", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch { Write-Host "Failed to add folder verb: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''twk-to-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c takeown /f \"%1\" /r /d y > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Ownership taken:'' + [char]10 + [char]10 + ''%1'', ''Take Ownership'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Take Ownership'', ''OK'', ''Exclamation'') }"'
    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\Drive\shell\runas")
            $key.SetValue("", "Take Ownership"); $key.SetValue("HasLUAShield", ""); $key.SetValue("NoWorkingDirectory", ""); $key.SetValue("Position", "middle")
            $key.SetValue("AppliesTo", 'NOT (System.ItemPathDisplay:="C:\")')
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd); $cmdKey.SetValue("IsolatedCommand", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch { Write-Host "Failed to add drive verb: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    if ($ok) { Write-Host "Added 'Take Ownership' to file/folder/drive menus." -ForegroundColor Green }
}

function _Reset_TakeOwnership
{
    gsudo {
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $removed = $false
            foreach ($stale in @("SOFTWARE\Classes\*\shell\TakeOwnership","SOFTWARE\Classes\*\shell\runas","SOFTWARE\Classes\Directory\shell\TakeOwnership","SOFTWARE\Classes\Drive\shell\runas")) {
                $existing = $hklm.OpenSubKey($stale)
                if ($existing) { $existing.Close(); $hklm.DeleteSubKeyTree($stale); $removed = $true }
            }
            if ($removed) { Write-Host "Removed 'Take Ownership' context menu entries." -ForegroundColor Green }
            else { Write-Host "Not present: Take Ownership." -ForegroundColor Yellow }
        } catch {
            Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function _Apply_WindowsFirewall
{
    $ok = $true
    gsudo {
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $parentRel = "SOFTWARE\Classes\exefile\shell\RegtwkFirewall"
            foreach ($old in @($parentRel, "SOFTWARE\Classes\*\shell\RegtwkFirewall", "SOFTWARE\Classes\exefile\shell\WinhanceFirewall")) {
                $existing = $hklm.OpenSubKey($old)
                if ($existing) { $existing.Close(); $hklm.DeleteSubKeyTree($old) }
            }
            $parent = $hklm.CreateSubKey($parentRel)
            $parent.SetValue("MUIVerb", "Windows Firewall")
            $parent.SetValue("Icon", "FirewallControlPanel.dll,0")
            $parent.SetValue("SubCommands", "")
            $parent.Close()
        } catch { Write-Host "Failed to add firewall submenu: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
    }
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''twk-fw-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c netsh advfirewall firewall delete rule name=\"twk allow: %1\" > \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall delete rule name=\"twk block: %1\" >> \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall add rule name=\"twk allow: %1\" dir=in action=allow program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall add rule name=\"twk allow: %1\" dir=out action=allow program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Allowed through Windows Firewall:'' + [char]10 + [char]10 + ''%1'', ''Windows Firewall'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Windows Firewall'', ''OK'', ''Exclamation'') }"'
    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\exefile\shell\RegtwkFirewall\shell\01Allow")
            $key.SetValue("MUIVerb", "Allow through Windows Firewall"); $key.SetValue("HasLUAShield", "")
            $cmdKey = $key.CreateSubKey("command"); $cmdKey.SetValue("", $cmd); $cmdKey.Close(); $key.Close()
        } catch { Write-Host "Failed to add allow verb: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''twk-fw-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c netsh advfirewall firewall delete rule name=\"twk allow: %1\" > \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall delete rule name=\"twk block: %1\" >> \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall add rule name=\"twk block: %1\" dir=in action=block program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall add rule name=\"twk block: %1\" dir=out action=block program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Blocked in Windows Firewall:'' + [char]10 + [char]10 + ''%1'', ''Windows Firewall'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Windows Firewall'', ''OK'', ''Exclamation'') }"'
    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\exefile\shell\RegtwkFirewall\shell\02Block")
            $key.SetValue("MUIVerb", "Block in Windows Firewall"); $key.SetValue("HasLUAShield", "")
            $cmdKey = $key.CreateSubKey("command"); $cmdKey.SetValue("", $cmd); $cmdKey.Close(); $key.Close()
        } catch { Write-Host "Failed to add block verb: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''twk-fw-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c netsh advfirewall firewall delete rule name=\"twk allow: %1\" > \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall delete rule name=\"twk block: %1\" >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Removed twk firewall rules:'' + [char]10 + [char]10 + ''%1'', ''Windows Firewall'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Windows Firewall'', ''OK'', ''Exclamation'') }"'
    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\exefile\shell\RegtwkFirewall\shell\03Remove")
            $key.SetValue("MUIVerb", "Remove twk rules"); $key.SetValue("HasLUAShield", "")
            $cmdKey = $key.CreateSubKey("command"); $cmdKey.SetValue("", $cmd); $cmdKey.Close(); $key.Close()
        } catch { Write-Host "Failed to add remove verb: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    if ($ok) { Write-Host "Added 'Windows Firewall' submenu to .exe files." -ForegroundColor Green }
}

function _Reset_WindowsFirewall
{
    gsudo {
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $removed = $false
            foreach ($old in @("SOFTWARE\Classes\exefile\shell\RegtwkFirewall", "SOFTWARE\Classes\*\shell\RegtwkFirewall", "SOFTWARE\Classes\exefile\shell\WinhanceFirewall")) {
                $existing = $hklm.OpenSubKey($old)
                if ($existing) { $existing.Close(); $hklm.DeleteSubKeyTree($old); $removed = $true }
            }
            if ($removed) { Write-Host "Removed 'Windows Firewall' context menu." -ForegroundColor Green }
            else { Write-Host "Not present: Windows Firewall menu." -ForegroundColor Yellow }
        } catch {
            Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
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
