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

function _WingetUpgradePackages([switch]$ForBulk)
{
    $packages = @(Get-WinGetPackage -Source winget -ErrorAction Stop)
    $excluded = 'TechPowerUp.NVCleanstall'
    $updates = @($packages | Where-Object { $_.IsUpdateAvailable -and $_.Id -ne $excluded })
    if ($ForBulk -and $updates.Count -and $excluded -in $packages.Id) {
        # WinGet resolves --all independently of our displayed list. A blocking
        # pin also protects unknown versions and is idempotent on repeat runs.
        $null = winget pin add --source winget --id $excluded --exact --blocking --disable-interactivity
        if ($LASTEXITCODE) { throw "Cannot protect $excluded from bulk upgrade (exit $LASTEXITCODE)" }
    }
    $updates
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
