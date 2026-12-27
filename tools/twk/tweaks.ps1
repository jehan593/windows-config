# ==============================================================================
# TWEAK REGISTRY
# ==============================================================================

function Get-TwkTweaks
{
    $items = @(
        [pscustomobject]@{
            Id='CleanupImage'; Name='DISM Component Cleanup (ResetBase)'; CanReset=$false
            Preview=@('Run DISM component cleanup with /ResetBase.', 'You won''t be able to uninstall existing Windows updates.')
            ResetPreview=@('No reset available.')
            Apply={ _Apply_CleanupImage }; Reset=$null
        }
        [pscustomobject]@{
            Id='RepairImage'; Name='Repair System Image + SFC Scan'; CanReset=$false
            Preview=@('Repair the Windows image with DISM. If successful, run SFC to repair system files.')
            ResetPreview=@('No reset available.')
            Apply={ _Apply_RepairImageAndSfc }; Reset=$null
        }
        [pscustomobject]@{
            Id='ClearIconCache'; Name='Clear Icon Cache'; CanReset=$false
            Preview=@('Close Explorer windows, delete the icon cache and restart Explorer.')
            ResetPreview=@('No reset available.')
            Apply={ _Apply_ClearIconCache }; Reset=$null
        }
        [pscustomobject]@{
            Id='RepairCodex'; Name='Repair Codex CLI command (WinGet)'; CanReset=$false
            Preview=@('Recreate the Codex CLI link from the installed WinGet package.', 'Keep working links and regular files.')
            ResetPreview=@('No reset available.')
            Apply={ Repair-CodexWinGetLink }; Reset=$null
        }
        [pscustomobject]@{
            Id='GitMenu'; Name='Remove Git GUI & Bash Here from Context Menu'; CanReset=$false
            Preview=@('Remove Git GUI and Git Bash from folder and background menus. No undo in twk.')
            ResetPreview=@('No reset available.')
            Apply={ _Apply_RemoveGitContextMenu }; Reset=$null
        }
        [pscustomobject]@{
            Id='NeovimMenu'; Name="Add 'Edit with Neovim' to File Context Menu"; CanReset=$true
            Preview=@('Open files in Neovim through Windows Terminal from the right-click menu.')
            ResetPreview=@('Remove Edit with Neovim from the file menu.')
            Apply={ _Apply_EditWithNeovim }; Reset={ _Reset_EditWithNeovim }
        }
        [pscustomobject]@{
            Id='OpenCodeMenu'; Name="Add 'Open with Opencode' to Folder Context Menu"; CanReset=$true
            Preview=@('Replace OpenCode shortcuts on folders and folder backgrounds. Open in Windows Terminal.')
            ResetPreview=@('Remove OpenCode shortcuts from folders and folder backgrounds.')
            Apply={ Set-OpenCodeMenu }; Reset={ Set-OpenCodeMenu -Reset }
        }
        [pscustomobject]@{
            Id='OwnershipMenu'; Name="Add 'Take Ownership' to Context Menu"; CanReset=$true
            Preview=@('Add Take Ownership to file, folder and drive menus. Replace existing ownership and runas entries.', 'Permissions change only when you use the shortcut.')
            ResetPreview=@('Remove Take Ownership and related runas entries. File permissions stay unchanged.')
            Apply={ Set-TakeOwnershipMenu }; Reset={ Set-TakeOwnershipMenu -Reset }
        }
        [pscustomobject]@{
            Id='FirewallMenu'; Name="Add 'Windows Firewall' to Context Menu"; CanReset=$true
            Preview=@('Add Allow, Block and Remove firewall commands to the .exe menu.', 'Replace older twk and Winhance firewall menus.')
            ResetPreview=@('Remove twk and Winhance firewall menus. Existing firewall rules stay in place.')
            Apply={ Set-FirewallMenu }; Reset={ Set-FirewallMenu -Reset }
        }
        [pscustomobject]@{
            Id='FDM'; Name='Restrict FDM to local proxies (Windows Firewall)'; CanReset=$true
            Preview=@('Limit Free Download Manager (fdm.exe) to local connections.', 'Downloads and torrents may fail without a local proxy.')
            ResetPreview=@('Remove twk rules for Free Download Manager. Direct connections can resume.')
            Apply={ Set-FdmFirewall }; Reset={ Set-FdmFirewall -Restore }
        }
        [pscustomobject]@{
            Id='OVD'; Name='Restrict Open Video Downloader to local proxies (Windows Firewall)'; CanReset=$true
            Preview=@('Allow only local connections for Open Video Downloader, yt-dlp, ffmpeg, ffprobe and deno.', 'Configure a local proxy separately. Thumbnails and updates may fail.')
            ResetPreview=@('Remove twk rules for Open Video Downloader and its four bundled tools.')
            Apply={ Set-OvdFirewall }; Reset={ Set-OvdFirewall -Restore }
        }
        [pscustomobject]@{
            Id='Firefox'; Name='Restrict Firefox to local proxies (Windows Firewall)'; CanReset=$true
            Preview=@('Block Firefox internet and LAN access except through a local proxy. Exclude Tor Browser.')
            ResetPreview=@('Remove twk rules for Firefox. Direct connections can resume.')
            Apply={ Set-BrowserFirewall Firefox }; Reset={ Set-BrowserFirewall Firefox -Restore }
        }
        [pscustomobject]@{
            Id='MullvadBrowser'; Name='Restrict Mullvad Browser to local proxies (Windows Firewall)'; CanReset=$true
            Preview=@('Block Mullvad Browser Release internet and LAN access except through a local proxy.')
            ResetPreview=@('Remove twk rules for Mullvad Browser Release. Direct connections can resume.')
            Apply={ Set-BrowserFirewall MullvadBrowser }; Reset={ Set-BrowserFirewall MullvadBrowser -Restore }
        }
        Get-ManagedTweaks
    )
    # Number the full list before filtering so reset keeps the same menu numbers.
    for ($i = 0; $i -lt $items.Count; $i++) {
        $items[$i] | Add-Member -NotePropertyName Number -NotePropertyValue ('{0:00}' -f ($i + 1)) -PassThru
    }
}
