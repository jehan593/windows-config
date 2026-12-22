# ==============================================================================
# WINGET PACKAGE LIST
# ==============================================================================
function Get-WingetApps
{
    return @(
        "junegunn.fzf", "Git.Git",
        "sharkdp.fd",
        "WireGuard.WireGuard", "ViRb3.wgcf", "gerardog.gsudo",
        "jurplel.qView", "mpv.net", "Neovim.Neovim", "OliverBetz.ExifTool",
        "Microsoft.WindowsTerminal", "BurntSushi.ripgrep.MSVC"
        if ((Test-Path "$env:LOCALAPPDATA\Softdeluxe\Free Download Manager\db.sqlite") -and
            -not (Get-Command sqlite3.exe -ErrorAction SilentlyContinue)) { "SQLite.SQLite" }
    )
}

# ==============================================================================
# POWERSHELL MODULE LIST
# ==============================================================================
function Get-PsModules
{
    return @("Microsoft.WinGet.Client", "Terminal-Icons")
}
