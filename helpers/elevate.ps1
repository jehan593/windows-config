# ==============================================================================
# SELF-ELEVATION
# ==============================================================================
function Assert-Elevated
{
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][string]$Title,
        [string[]]$Arguments = @()
    )

    if (([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
    {
        return
    }

    $currentRuntime = (Get-Process -Id $PID).Path
    $psArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
    if ($Arguments.Count -gt 0)
    {
        $psArgs += " " + ($Arguments -join " ")
    }

    if (Get-Command wt -ErrorAction SilentlyContinue)
    {
        Start-Process -FilePath wt -ArgumentList "new-tab --title `"$Title`" `"$currentRuntime`" $psArgs" -Verb RunAs -ErrorAction Stop
    }
    else
    {
        Start-Process -FilePath $currentRuntime -ArgumentList $psArgs -Verb RunAs -ErrorAction Stop
    }

    # 2 tells the launching batch file that this window handed off to an
    # elevated one, so it can hold itself open or close accordingly. A cancelled
    # or failed elevation throws instead (the caller reports it and exits 1).
    exit 2
}
