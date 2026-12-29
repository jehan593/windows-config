# Data only. The launcher displays results as they arrive and again at the end.
function New-SetupResult($Section, $Name, $Status, $Detail = '') {
    [pscustomobject]@{ Section = $Section; Name = $Name; Status = $Status; Detail = $Detail }
}

function Get-SetupSummary($Results) {
    $lines = foreach ($group in ($Results | Group-Object Section)) {
        $counts = foreach ($outcome in ($group.Group | Group-Object Status)) {
            "$($outcome.Count) $($outcome.Name)"
        }
        '{0,-20} {1}' -f $group.Name, ($counts -join ', ')
    }
    [pscustomobject]@{
        Lines = @($lines)
        Issues = @($Results | Where-Object Status -in 'Failed','Warning','Skipped','Restart')
        Failures = @($Results | Where-Object Status -eq 'Failed').Count
    }
}

# wt.exe can reuse a different environment. Pass only the small WinGet report
# as a single command-line argument. No shared temporary state across elevation.
function ConvertTo-WinGetReport($Results) {
    $json = ConvertTo-Json -InputObject @($Results) -Compress
    [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
}

function ConvertFrom-WinGetReport([string]$Report) {
    $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Report))
    $rows = @(ConvertFrom-Json -InputObject $json -ErrorAction Stop)
    $expected = @(Get-WingetApps)
    if ($rows.Count -ne $expected.Count) { throw 'Incomplete WinGet report.' }
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $row = $rows[$i]
        if ($row.Section -ne 'WinGet' -or $row.Name -ne $expected[$i] -or
            $row.Status -notin 'Present','Succeeded','Restart','Failed') {
            throw 'Invalid WinGet report.'
        }
    }
    $rows
}

function Invoke-SetupWinGet {
    $apps = @(Get-WingetApps)
    if (!(Get-Command winget -ErrorAction Ignore)) {
        foreach ($app in $apps) { New-SetupResult WinGet $app Failed 'WinGet unavailable' }
        return
    }

    # One inventory on the common path. Export can omit installed applications.
    $export = Join-Path $env:TEMP "winget-setup-$([guid]::NewGuid()).json"
    $ids = @()
    try {
        winget export -o $export -s winget --accept-source-agreements --disable-interactivity --nowarn 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $data = Get-Content -LiteralPath $export -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $ids = @($data.Sources.Packages.PackageIdentifier)
        }
    }
    catch { Write-Verbose "Using individual WinGet queries: $_" }
    finally { Remove-Item -LiteralPath $export -Force -ErrorAction SilentlyContinue }

    foreach ($app in $apps) {
        try {
            if ($app -in $ids) {
                New-SetupResult WinGet $app Present
                continue
            }
            # Only an explicit no-match permits installation. A catalog error
            # gets one retry, never an installer retry.
            for ($attempt = 0; $attempt -lt 2; $attempt++) {
                winget list --id $app --exact --source winget --accept-source-agreements --disable-interactivity 2>&1 | Out-Null
                $code = $LASTEXITCODE
                if ($code -in 0, 0x8A150014) { break }
                if (!$attempt) { Start-Sleep -Milliseconds 300 }
            }
            if ($code -eq 0) {
                New-SetupResult WinGet $app Present
                continue
            }
            if ($code -ne 0x8A150014) {
                New-SetupResult WinGet $app Failed ('Detection failed (0x{0:X8})' -f $code)
                continue
            }

            winget install --id $app --exact --source winget --silent --no-upgrade --accept-package-agreements --accept-source-agreements | Out-Host
            $code = $LASTEXITCODE
            $status = Get-WinGetOutcome $code install
            $detail = if ($code -eq 0x8A15010A) { 'Restart before retrying installation' }
                      elseif ($code) { 'WinGet exit 0x{0:X8}' -f $code }
                      else { 'Installed' }
            New-SetupResult WinGet $app $status $detail
        }
        catch { New-SetupResult WinGet $app Failed $_.Exception.Message }
    }
}

function Invoke-SetupModules {
    $names = @(Get-PsModules)
    $gallery = @{}
    $lookupError = $null
    try {
        # Keep results already received if one of the other names fails.
        Find-Module -Name $names -Repository PSGallery -ErrorAction Stop |
            ForEach-Object { $gallery[$_.Name] = $_.Version }
    }
    catch { $lookupError = $_.Exception.Message }

    foreach ($name in $names) {
        try {
            $installed = Get-Module -ListAvailable -Name $name -ErrorAction Stop |
                Sort-Object Version -Descending | Select-Object -First 1
            if (!$gallery[$name]) {
                $reason = if ($lookupError) { $lookupError } else { 'No PSGallery result' }
                $status = if ($installed) { 'Warning' } else { 'Failed' }
                New-SetupResult Modules $name $status "Could not check version. $reason"
                continue
            }
            $latest = [version]$gallery[$name]
            if ($installed -and $installed.Version -ge $latest) {
                New-SetupResult Modules $name Current "v$($installed.Version)"
                continue
            }
        }
        catch {
            New-SetupResult Modules $name Failed "Version check failed. $($_.Exception.Message)"
            continue
        }

        $action = if ($installed) { 'Update' } else { 'Install' }
        try {
            Install-Module -Name $name -Repository PSGallery -RequiredVersion $latest -Force -Scope CurrentUser -AllowClobber -AcceptLicense -ErrorAction Stop
            New-SetupResult Modules $name Succeeded "$action to v$latest"
        }
        catch { New-SetupResult Modules $name Failed "$action to v$latest failed. $($_.Exception.Message)" }
    }
}
