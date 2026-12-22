# ==============================================================================
# TWEAK REGISTRY
# ==============================================================================

function Get-TwkTweaks
{
    return @(
        [pscustomobject]@{
            Id='01'; Name='Remove Git GUI & Bash Here from Context Menu'; CanReset=$false
            Preview=@('Delete HKLM:\...\Directory\shell\git_gui, git_shell (and Background variants)')
            ResetPreview=@('Not resettable (reinstall Git or restore keys manually).')
            Apply={ _Apply_RemoveGitContextMenu }; Reset=$null
        }
        [pscustomobject]@{
            Id='02'; Name='Disable Windows Update Auto Reboots'; CanReset=$true
            Preview=@('Set HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU NoAutoRebootWithLoggedOnUsers=1, AUPowerManagement=0')
            ResetPreview=@('Remove NoAutoRebootWithLoggedOnUsers and AUPowerManagement from AU policy key')
            Apply={ _Apply_WindowsUpdateReboots }; Reset={ _Reset_WindowsUpdateReboots }
        }
        [pscustomobject]@{
            Id='03'; Name="Add 'Edit with Neovim' to File Context Menu"; CanReset=$true
            Preview=@("Create HKLM:\SOFTWARE\Classes\*\shell\EditWithNeovim running: wt.exe nvim ""%1""")
            ResetPreview=@("Delete HKLM:\SOFTWARE\Classes\*\shell\EditWithNeovim")
            Apply={ _Apply_EditWithNeovim }; Reset={ _Reset_EditWithNeovim }
        }
        [pscustomobject]@{
            Id='04'; Name="Add 'Open with Opencode' to Folder Context Menu"; CanReset=$true
            Preview=@("Create OpenWithOpenCode verbs under Directory\shell and Directory\Background\shell (runs: wt.exe -d ... opencode)")
            ResetPreview=@('Delete OpenWithOpenCode* verbs from Directory\shell and Directory\Background\shell')
            Apply={ _Apply_OpenWithOpenCode }; Reset={ _Reset_OpenWithOpenCode }
        }
        [pscustomobject]@{
            Id='05'; Name="Add 'Take Ownership' to Context Menu"; CanReset=$true
            Preview=@("Create Take Ownership verbs for files/folders/drives (HKLM\SOFTWARE\Classes\*\shell\TakeOwnership, Directory\...\TakeOwnership, Drive\...\runas)")
            ResetPreview=@('Delete Take Ownership verbs from file/folder/drive shell keys')
            Apply={ _Apply_TakeOwnership }; Reset={ _Reset_TakeOwnership }
        }
        [pscustomobject]@{
            Id='06'; Name="Add 'Windows Firewall' to Context Menu"; CanReset=$true
            Preview=@("Create Windows Firewall submenu on .exe (HKLM\...\exefile\shell\RegtwkFirewall) with allow/block/remove rule commands")
            ResetPreview=@('Delete RegtwkFirewall/WinhanceFirewall context menu keys')
            Apply={ _Apply_WindowsFirewall }; Reset={ _Reset_WindowsFirewall }
        }
        [pscustomobject]@{
            Id='07'; Name='DISM Component Cleanup (ResetBase)'; CanReset=$false
            Preview=@('Run: DISM /Online /Cleanup-Image /StartComponentCleanup /ResetBase','Note: removes ability to uninstall installed Windows updates')
            ResetPreview=@('Not resettable.')
            Apply={ _Apply_CleanupImage }; Reset=$null
        }
        [pscustomobject]@{
            Id='08'; Name='Repair System Image + SFC Scan'; CanReset=$false
            Preview=@('Run: DISM /Online /Cleanup-Image /RestoreHealth','Then run: sfc /scannow')
            ResetPreview=@('Not resettable.')
            Apply={ _Apply_RepairImageAndSfc }; Reset=$null
        }
        [pscustomobject]@{
            Id='09'; Name='Clear Icon Cache'; CanReset=$false
            Preview=@('Stop explorer, delete IconCache.db and iconcache* in LocalAppData, restart explorer')
            ResetPreview=@('Not resettable.')
            Apply={ _Apply_ClearIconCache }; Reset=$null
        }
        [pscustomobject]@{
            Id='10'; Name='Repair Codex CLI command (WinGet)'; CanReset=$false
            Preview=@(
                "Repair a missing or broken $env:LOCALAPPDATA\Microsoft\WinGet\Links\codex.exe symlink"
                'Target the Codex executable in WinGet\Packages\OpenAI.Codex_* for this user. Keep working links and regular files.'
            )
            ResetPreview=@('Not resettable.')
            Apply={ Repair-CodexWinGetLink }; Reset=$null
        }
        [pscustomobject]@{
            Id='11'; Name='Restrict FDM to local proxies (Windows Firewall)'; CanReset=$true
            Preview=@(
                'Block inbound and outbound non-loopback IPv4 and IPv6 for fdm.exe on all profiles.'
                'Requires a local proxy for downloads. All loopback ports remain accessible.'
                'Direct downloads, remote proxies and some torrent features may stop working. System DNS and helper apps are outside these rules.'
            )
            ResetPreview=@('Remove only the twk FDM firewall rules. Direct connections may resume.')
            Apply={ Set-FdmFirewall }; Reset={ Set-FdmFirewall -Restore }
        }
        [pscustomobject]@{
            Id='12'; Name='Restrict Open Video Downloader to local proxies (Windows Firewall)'; CanReset=$true
            Preview=@(
                'Block non-loopback IPv4 and IPv6 in both directions for Open Video Downloader and its bundled yt-dlp, ffmpeg, ffprobe and deno on all profiles.'
                'All loopback ports remain accessible. Configure a local socks5h:// proxy separately. Thumbnails and updates may fail.'
                'System DNS, WebView2 and tools outside the bundled paths are outside these rules.'
            )
            ResetPreview=@('Remove only the twk Open Video Downloader firewall rules. Direct connections may resume.')
            Apply={ Set-OvdFirewall }; Reset={ Set-OvdFirewall -Restore }
        }
        [pscustomobject]@{
            Id='13'; Name='Restrict Firefox to local proxies (Windows Firewall)'; CanReset=$true
            Preview=@(
                'Block inbound and outbound non-loopback IPv4 and IPv6 for standard Mozilla Firefox installations across all profiles. Tor Browser is excluded.'
                'Direct internet and LAN access will stop. All local ports remain accessible. System DNS and proxy settings stay unchanged.'
            )
            ResetPreview=@('Remove only the twk Firefox firewall rules. Direct connections may resume.')
            Apply={ Set-BrowserFirewall Firefox }; Reset={ Set-BrowserFirewall Firefox -Restore }
        }
        [pscustomobject]@{
            Id='14'; Name='Restrict Mullvad Browser to local proxies (Windows Firewall)'; CanReset=$true
            Preview=@(
                'Block inbound and outbound non-loopback IPv4 and IPv6 for standard Mullvad Browser Release installations across all profiles.'
                'Direct internet and LAN access will stop. All local ports remain accessible. System DNS and proxy settings stay unchanged.'
            )
            ResetPreview=@('Remove only the twk Mullvad Browser firewall rules. Direct connections may resume.')
            Apply={ Set-BrowserFirewall MullvadBrowser }; Reset={ Set-BrowserFirewall MullvadBrowser -Restore }
        }
    )
}
