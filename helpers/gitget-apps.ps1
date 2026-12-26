# ==============================================================================
# GITGET-MANAGED APPS — portable tools installed/updated/purged by gitget.
# Format: name|repo|kind|asset glob|optional EXE arguments
#
# A tool listed here must NOT also be in the winget list - two owners means
# two copies, and whichever one gets uninstalled leaves a broken link behind.
# ==============================================================================
function Get-GitgetApps
{
    return @(
        "wireproxy|windtf/wireproxy|archive|wireproxy_windows_amd64.tar.gz"
        "servy|aelassas/servy|installer|servy-*-net48-x64-installer.exe|/VERYSILENT /NORESTART /SUPPRESSMSGBOXES /SP- /TYPE=custom /COMPONENTS=install_cli"
    )
}
