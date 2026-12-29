# ==============================================================================
# WINGET PACKAGE LIST
# ==============================================================================
function Get-WingetApps
{
    return @(
        "junegunn.fzf", "Git.Git",
        "sharkdp.fd",
        "Starship.Starship", "ajeetdsouza.zoxide", "topgrade-rs.topgrade", "mcmilk.7zip-zstd",
        "WireGuard.WireGuard", "ViRb3.wgcf", "gerardog.gsudo",
        "jurplel.qView", "mpv.net", "Neovim.Neovim", "OliverBetz.ExifTool",
        "Microsoft.WindowsTerminal", "BurntSushi.ripgrep.MSVC"
    )
}

# ==============================================================================
# POWERSHELL MODULE LIST
# ==============================================================================
function Get-PsModules
{
    return @("Microsoft.WinGet.Client", "Terminal-Icons")
}

# Setup and interactive package commands share the same WinGet exit codes.
function Get-WinGetOutcome([int]$Code, [string]$Verb)
{
    if ($Code -eq 0) { return 'Succeeded' }
    if ($Verb -eq 'upgrade' -and $Code -eq 0x8A15002B) { return 'Current' }
    if ($Verb -in 'install','upgrade' -and $Code -eq 0x8A150061) { return 'Present' }
    if ($Code -in 3010, 1641, 0x8A150109, 0x8A15010B) { return 'Restart' }
    # 0x8A15010A requires a restart BEFORE installation can succeed.
    return 'Failed'
}
