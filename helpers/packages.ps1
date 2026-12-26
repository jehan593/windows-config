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
