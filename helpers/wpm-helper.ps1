# ==============================================================================
# wpm-helper.ps1
# ==============================================================================

function Remove-WpmService
{
    param(
        [Parameter(Mandatory)][string]$ServiceName,
        [switch]$UseGsudo
    )

    try {
        if ($UseGsudo -and (Get-Command gsudo -ErrorAction SilentlyContinue)) {
            gsudo {
                param($n)
                servy-cli stop      --name="$n"
                servy-cli uninstall --name="$n"
                exit $LASTEXITCODE
            } -args $ServiceName | Out-Host
        } else {
            servy-cli stop      --name="$ServiceName" | Out-Host
            servy-cli uninstall --name="$ServiceName" | Out-Host
        }
        if ($LASTEXITCODE -ne 0) { throw "Uninstall exited with code $LASTEXITCODE." }
        if (Get-CimInstance Win32_Service -Filter "Name LIKE '%-wpm'" -ErrorAction Stop | Where-Object Name -eq $ServiceName) {
            throw "Service is still registered."
        }
        return $true
    } catch {
        Write-Warning "Failed to remove '$ServiceName': $_"
        return $false
    }
}
