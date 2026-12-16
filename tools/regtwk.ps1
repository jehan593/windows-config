# ==============================================================================
# REGISTRY TWEAKS
# ==============================================================================
$ConfigPath = $env:WINDOWS_CONFIG_PATH
. "$ConfigPath\helpers\dep-checker.ps1"

$missingDeps = @(_TestDependencies -Commands "gsudo", "fzf")
if ($missingDeps.Count -gt 0)
{
    Write-Host "Missing: $($missingDeps -join ', ')" -ForegroundColor Red
    Write-Host "Stopped." -ForegroundColor Red
    return
}

# ==============================================================================
# TWEAKS
# ==============================================================================
function _Tweak_RemoveGitContextMenu
{
    Write-Host "`n01. Remove Git GUI & Bash Here from Context Menu" -ForegroundColor Blue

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
            try {
                $lastPart = $path -split '\\' | Select-Object -Last 1
                $cleanName = if ($lastPart -eq "git_gui") { "Git GUI" } else { "Git Bash" }
                $context = if ($path -match "Background") { "background menu" } else { "folder menu" }
                Remove-Item -Path $path -Recurse -Force -ErrorAction Stop
                Write-Host "Removed $cleanName from the $context." -ForegroundColor Green
            } catch {
                Write-Host "Failed to remove $cleanName from the ${context}: $_" -ForegroundColor Red
            }
        }
    } -args (,$paths)
}

function _Tweak_WindowsUpdateReboots
{
    Write-Host "`n02. Disable Windows Update Auto Reboots" -ForegroundColor Blue

    gsudo {
        try{
        if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU")) {
            New-Item -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -Force | Out-Null
        }
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -Name "NoAutoRebootWithLoggedOnUsers" -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -Name "AUPowerManagement"              -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Host "Automatic reboots while users are logged in have been disabled." -ForegroundColor Green
        } catch {
            Write-Host "Failed to apply registry tweaks: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function _Tweak_EditWithNeovim
{
    Write-Host "`n03. Add 'Edit with Neovim' to File Context Menu" -ForegroundColor Blue

    # Neovim is found on the PATH, wherever it was installed.
    $nvimPath = (Get-Command nvim -ErrorAction SilentlyContinue).Source
    if (-not $nvimPath) {
        Write-Host "Neovim not found on the PATH - install it first." -ForegroundColor Red
        return
    }
    gsudo {
        param($path, $cmdArgs)
        try {
            $hklm  = [Microsoft.Win32.Registry]::LocalMachine
            $shell = $hklm.CreateSubKey("SOFTWARE\Classes\*\shell\EditWithNeovim")
            $shell.SetValue("", "Edit with Neovim")
            $shell.SetValue("Icon", "$path,0")
            $cmd = $shell.CreateSubKey("command")
            $cmd.SetValue("", $cmdArgs)
            $cmd.Close(); $shell.Close()
            Write-Host "Added" -ForegroundColor Green
        } catch {
            Write-Host "Failed to add: $($_.Exception.Message)" -ForegroundColor Red
        }
    } -args $nvimPath, "wt.exe nvim `"%1`""
}

function _Tweak_OpenWithOpenCode
{
    Write-Host "`n04. Add 'Open with Opencode' to Folder Context Menu" -ForegroundColor Blue

    $parents = @(
        "SOFTWARE\Classes\Directory\shell"
        "SOFTWARE\Classes\Directory\Background\shell"
    )
    $cmdFolder     = "wt.exe -d `"%1`" opencode"
    $cmdBackground = "wt.exe -d `"%V`" opencode"
    $opencodeExe   = (Get-Command opencode -ErrorAction SilentlyContinue).Source

    foreach ($parent in $parents)
    {
        $isBackground = $parent -match "Background"
        $cmd  = if ($isBackground) { $cmdBackground } else { $cmdFolder }
        # gsudo flatten/joins array args with spaces, so only pass scalars here.
        gsudo {
            param($parent, $cmd, $icon)
            try {
                $hklm  = [Microsoft.Win32.Registry]::LocalMachine
                $parentKey = $hklm.OpenSubKey($parent, $true)
                if ($parentKey)
                {
                    foreach ($sub in @($parentKey.GetSubKeyNames()))
                    {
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
                $where = if ($parent -match "Background") { "folder background menu" } else { "folder menu" }
                Write-Host "Added 'Open with Opencode' to the $where." -ForegroundColor Green
            } catch {
                Write-Host "Failed to add: $($_.Exception.Message)" -ForegroundColor Red
            }
        } -args $parent, $cmd, $opencodeExe
    }
}

function _Tweak_TakeOwnership
{
    Write-Host "`n05. Add 'Take Ownership' to Context Menu" -ForegroundColor Blue

    # Based on Shawn Brink's take-ownership verbs (the .reg WinHance imports),
    # reworked to run silently: a hidden elevated cmd does the work, its output
    # and exit code are captured to a temp file, and the result is shown in a
    # native dialog. Folder/drive verbs are suppressed on system locations.
    # The verb scripts use single-quoted strings only: powershell -command eats
    # the \" delimiters of inner double-quoted strings, breaking the parse.
    # gsudo rebuilds the scriptblock into the elevated child's command line,
    # which fails ("The command line is too long") past ~2.7k chars, so each
    # verb is installed by its own small call.
    $ok = $true

    gsudo {
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine

            # Clear any earlier form of this tweak first (the [-key] lines in
            # the .reg) so stale values cannot linger. Note: HKLM\SOFTWARE\Classes
            # itself refuses a writable handle even for admins, so verbs are
            # created/deleted by full path from the hive root (like tweaks 03/04).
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

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''regtwk-to-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c takeown /f \"%1\" > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c /l >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Ownership taken:'' + [char]10 + [char]10 + ''%1'', ''Take Ownership'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Take Ownership'', ''OK'', ''Exclamation'') }"'

    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\*\shell\TakeOwnership")
            $key.SetValue("", "Take Ownership")
            $key.SetValue("HasLUAShield", "")
            $key.SetValue("NoWorkingDirectory", "")
            $key.SetValue("NeverDefault", "")
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd)
            $cmdKey.SetValue("IsolatedCommand", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch {
            Write-Host "Failed to add file verb: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''regtwk-to-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c takeown /f \"%1\" /r /d y > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c /l /q >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Ownership taken:'' + [char]10 + [char]10 + ''%1'', ''Take Ownership'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Take Ownership'', ''OK'', ''Exclamation'') }"'

    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\Directory\shell\TakeOwnership")
            $key.SetValue("", "Take Ownership")
            $key.SetValue("AppliesTo", 'NOT (System.ItemPathDisplay:="C:\Users" OR System.ItemPathDisplay:="C:\ProgramData" OR System.ItemPathDisplay:="C:\Windows" OR System.ItemPathDisplay:="C:\Windows\System32" OR System.ItemPathDisplay:="C:\Program Files" OR System.ItemPathDisplay:="C:\Program Files (x86)")')
            $key.SetValue("HasLUAShield", "")
            $key.SetValue("NoWorkingDirectory", "")
            $key.SetValue("Position", "middle")
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd)
            $cmdKey.SetValue("IsolatedCommand", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch {
            Write-Host "Failed to add folder verb: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''regtwk-to-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c takeown /f \"%1\" /r /d y > \"'' + $r + ''\" 2>&1 && icacls \"%1\" /grant *S-1-3-4:F /t /c >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Ownership taken:'' + [char]10 + [char]10 + ''%1'', ''Take Ownership'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Take Ownership'', ''OK'', ''Exclamation'') }"'

    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\Drive\shell\runas")
            $key.SetValue("", "Take Ownership")
            $key.SetValue("HasLUAShield", "")
            $key.SetValue("NoWorkingDirectory", "")
            $key.SetValue("Position", "middle")
            $key.SetValue("AppliesTo", 'NOT (System.ItemPathDisplay:="C:\")')
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd)
            $cmdKey.SetValue("IsolatedCommand", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch {
            Write-Host "Failed to add drive verb: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    if ($ok) { Write-Host "Added 'Take Ownership' to the file, folder and drive menus." -ForegroundColor Green }
}

function _Tweak_WindowsFirewall
{
    Write-Host "`n06. Add 'Windows Firewall' to Context Menu" -ForegroundColor Blue

    # A cascading 'Windows Firewall' submenu on .exe files: allow, block, or
    # remove the rules it added. Like _Tweak_TakeOwnership, each verb runs a
    # hidden elevated cmd and shows the result in a native dialog. Rules are
    # named after the program's full path and created for both directions;
    # switching deletes the other rule first.
    # Split into small gsudo calls like _Tweak_TakeOwnership (command-line size).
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
        } catch {
            Write-Host "Failed to add firewall submenu: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''regtwk-fw-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c netsh advfirewall firewall delete rule name=\"regtwk allow: %1\" > \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall delete rule name=\"regtwk block: %1\" >> \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall add rule name=\"regtwk allow: %1\" dir=in action=allow program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall add rule name=\"regtwk allow: %1\" dir=out action=allow program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Allowed through Windows Firewall:'' + [char]10 + [char]10 + ''%1'', ''Windows Firewall'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Windows Firewall'', ''OK'', ''Exclamation'') }"'

    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\exefile\shell\RegtwkFirewall\shell\01Allow")
            $key.SetValue("MUIVerb", "Allow through Windows Firewall")
            $key.SetValue("HasLUAShield", "")
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch {
            Write-Host "Failed to add allow verb: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''regtwk-fw-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c netsh advfirewall firewall delete rule name=\"regtwk allow: %1\" > \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall delete rule name=\"regtwk block: %1\" >> \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall add rule name=\"regtwk block: %1\" dir=in action=block program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall add rule name=\"regtwk block: %1\" dir=out action=block program=\"%1\" enable=yes >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Blocked in Windows Firewall:'' + [char]10 + [char]10 + ''%1'', ''Windows Firewall'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Windows Firewall'', ''OK'', ''Exclamation'') }"'

    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\exefile\shell\RegtwkFirewall\shell\02Block")
            $key.SetValue("MUIVerb", "Block in Windows Firewall")
            $key.SetValue("HasLUAShield", "")
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch {
            Write-Host "Failed to add block verb: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    $cmd = 'powershell -windowstyle hidden -command "$r = Join-Path $env:TEMP (''regtwk-fw-'' + [guid]::NewGuid().ToString(''N'') + ''.log''); Start-Process cmd -WindowStyle Hidden -Verb runAs -Wait -ArgumentList (''/v:on /c netsh advfirewall firewall delete rule name=\"regtwk allow: %1\" > \"'' + $r + ''\" 2>&1 & netsh advfirewall firewall delete rule name=\"regtwk block: %1\" >> \"'' + $r + ''\" 2>&1 & echo EXITCODE=!ERRORLEVEL!>>\"'' + $r + ''\"''); $o = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -Force -ErrorAction SilentlyContinue; $code = if ($o -match ''EXITCODE=(\d+)'') { [int]$Matches[1] } else { -1 }; if ($o.Length -gt 3000) { $o = $o.Substring(0,3000) + [char]10 + ''... (truncated)'' }; Add-Type -AssemblyName System.Windows.Forms; if ($code -eq 0) { [void][System.Windows.Forms.MessageBox]::Show(''Removed regtwk firewall rules:'' + [char]10 + [char]10 + ''%1'', ''Windows Firewall'', ''OK'', ''Information'') } else { [void][System.Windows.Forms.MessageBox]::Show(''Failed (exit code '' + $code + '').'' + [char]10 + [char]10 + $o, ''Windows Firewall'', ''OK'', ''Exclamation'') }"'

    gsudo { param($cmd)
        try {
            $hklm = [Microsoft.Win32.Registry]::LocalMachine
            $key = $hklm.CreateSubKey("SOFTWARE\Classes\exefile\shell\RegtwkFirewall\shell\03Remove")
            $key.SetValue("MUIVerb", "Remove regtwk rules")
            $key.SetValue("HasLUAShield", "")
            $cmdKey = $key.CreateSubKey("command")
            $cmdKey.SetValue("", $cmd)
            $cmdKey.Close(); $key.Close()
        } catch {
            Write-Host "Failed to add remove verb: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    } -args $cmd
    if ($LASTEXITCODE -ne 0) { $ok = $false }

    if ($ok) { Write-Host "Added 'Windows Firewall' submenu to .exe files." -ForegroundColor Green }
}

# ==============================================================================
# MENU
# ==============================================================================
$tweaks = @(
    "01  Remove Git GUI & Bash Here from Context Menu"
    "02  Disable Windows Update Auto Reboots"
    "03  Add 'Edit with Neovim' to File Context Menu"
    "04  Add 'Open with Opencode' to Folder Context Menu"
    "05  Add 'Take Ownership' to Context Menu"
    "06  Add 'Windows Firewall' to Context Menu"
)

$selected = $tweaks | fzf --exact --multi --reverse `
    --header "Registry Tweaks (Tab: multi-select, Enter: apply)"

if (-not $selected) { exit }

foreach ($item in $selected)
{
    switch -Regex ($item)
    {
        "^01" { _Tweak_RemoveGitContextMenu }
        "^02" { _Tweak_WindowsUpdateReboots }
        "^03" { _Tweak_EditWithNeovim }
        "^04" { _Tweak_OpenWithOpenCode }
        "^05" { _Tweak_TakeOwnership }
        "^06" { _Tweak_WindowsFirewall }
    }
}
