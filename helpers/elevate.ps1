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
        # Activate the actual terminal window, not wt.exe's short-lived launcher.
        # Terminal updates its title asynchronously; distinguish concurrent runs.
        try {
            $caption = "Windows Config - $Title ($PID)"
            $Host.UI.RawUI.WindowTitle = $caption
            $shell = New-Object -ComObject WScript.Shell -ErrorAction Stop
            for ($attempt = 0; $attempt -lt 15; $attempt++) {
                Start-Sleep -Milliseconds 100
                if ($shell.AppActivate($caption)) { break }
            }
        }
        catch {
            Write-Verbose "Could not activate the $Title window: $_"
        }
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
        # A new tab can land in a minimized or background Terminal window.
        Start-Process -FilePath wt.exe -ArgumentList "-w new new-tab --useApplicationTitle --title `"$Title`" `"$currentRuntime`" $psArgs" -Verb RunAs -WindowStyle Normal -ErrorAction Stop
    }
    else
    {
        Start-Process -FilePath $currentRuntime -ArgumentList $psArgs -Verb RunAs -WindowStyle Normal -ErrorAction Stop
    }

    # Both launchers close on handoff (2) and pause on failure (1).
    exit 2
}
