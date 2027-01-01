# ==============================================================================
# GITGET-MANAGED APPS
# Format: name|repo|kind|asset glob|optional EXE arguments
# ==============================================================================
function Get-GitgetApps
{
    return @(
        "wireproxy|windtf/wireproxy|archive|wireproxy_windows_amd64.tar.gz"
        "servy|aelassas/servy|installer|servy-*-net48-x64-installer.exe|/VERYSILENT /NORESTART /SUPPRESSMSGBOXES /SP- /TYPE=custom /COMPONENTS=install_cli"
    )
}
