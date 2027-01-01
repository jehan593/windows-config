param(
    [Parameter(Mandatory)][ValidateSet('Office','Windows','Nvidia')][string]$Name,
    [switch]$Apply,
    [scriptblock]$OnReady
)
$ErrorActionPreference = 'Stop'

function Get-OfficeProductName($Config) {
    $names = foreach ($id in ($Config.ProductReleaseIds -split '\s*,\s*')) {
        if (!$id) { continue }
        $name = $null
        if ($Config.ClientCulture) {
            $key = "$id - $($Config.ClientCulture)"
            foreach ($base in 'HKLM:\SOFTWARE','HKLM:\SOFTWARE\WOW6432Node') {
                $path = "$base\Microsoft\Windows\CurrentVersion\Uninstall\$key"
                $name = Get-ItemPropertyValue -LiteralPath $path -Name DisplayName -ErrorAction Ignore
                if ($name) { break }
            }
        }
        if ($name) { $name -replace (' - ' + [regex]::Escape($Config.ClientCulture) + '$'), '' }
        else { $id }
    }
    if ($names) { return ($names -join ', ') }
    return 'Office Click-to-Run'
}

function Get-OfficeDescriptorPath($Config) {
    $dir = $Config.InstallationPath
    if (!$dir) {
        $base = if ($Config.Platform -eq 'x86') { ${env:ProgramFiles(x86)} } else { $env:ProgramW6432 }
        if (!$base) { $base = $env:ProgramFiles }
        $dir = Join-Path $base 'Microsoft Office'
    }
    return [IO.Path]::Combine($dir, 'Updates\Detection\Version\VersionDescriptor.xml')
}

function Get-OfficeReleaseFeed {
    # curl can try IPv4 while an IPv6 connection is still pending.
    $PSNativeCommandUseErrorActionPreference = $false
    $url = 'https://clients.config.office.net/releases/v1.0/OfficeReleases'
    $response = @(& "$env:SystemRoot\System32\curl.exe" --disable --fail --silent --show-error --max-time 15 $url 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Office release feed request failed (curl $LASTEXITCODE). $($response[-1])" }
    $response | ConvertFrom-Json -ErrorAction Stop
}

# Read Click-to-Run's own detection record separately from the published channel.
function Get-OfficeUpdate {
    $ErrorActionPreference = 'Stop'
    $config = $null
    foreach ($base in 'HKLM:\SOFTWARE','HKLM:\SOFTWARE\WOW6432Node') {
        $root = "$base\Microsoft\Office\ClickToRun"
        if (!(Test-Path "$root\Configuration")) { continue }
        $config = Get-ItemProperty "$root\Configuration"
        if ($config.VersionToReport -or $config.ProductReleaseIds) { break }
        $config = $null
    }
    if (!$config) { return @{ Unavailable=$true; Text='Office Click-to-Run not installed'; Color='Gray' } }
    $product = Get-OfficeProductName $config
    $installed = $config.VersionToReport -as [version]
    if (!$installed) { return @{ Text="$product  Installed version unknown"; Color='Yellow' } }
    $label = "$product [$installed]"
    $updates = if (Test-Path "$root\Updates") { Get-ItemProperty "$root\Updates" }
    if ($updates.UpdatesReadyToApply -eq 1) {
        return @{ Text="$label  Ready to apply. Use File > Account > Update Options > Update Now."; Color='Yellow' }
    }
    if ($config.UpdatePath -or $config.OfficeMgmtCOM -eq 'True' -or
        $config.UpdateChannel -notmatch '^https?://officecdn\.microsoft\.com/pr/([0-9a-f-]{36})/?$') {
        return @{ Text="$label  Check the configured Office update source manually"; Color='Yellow' }
    }
    $channelId = $Matches[1]
    $cached = Get-OfficeDescriptorPath $config
    $detected = $null
    # Click-to-Run can be rewriting this optional file during a check.
    try {
        if (Test-Path -LiteralPath $cached) {
            $local = ([xml](Get-Content -LiteralPath $cached -Raw)).Version
            if ($local.DeliveryMechanism.FFNRoot -eq $channelId) {
                $detected = $local.Available.Build -as [version]
            }
        }
    } catch {
        Write-Verbose "Ignoring unreadable Office detection record: $($_.Exception.Message)"
    }
    if ($detected -gt $installed) {
        return @{ Text="$product [$installed -> $detected]  Detected by Office. Use Update Now in Office."; Color='Yellow' }
    }
    $feed = Get-OfficeReleaseFeed
    $channels = @($feed | Where-Object {
        $_.officeVersions -and ([uri]$_.officeVersions[0].cdnBaseUrl).AbsolutePath.TrimEnd('/') -eq "/pr/$channelId"
    })
    if ($channels.Count -ne 1 -or !$channels[0].latestVersion) { throw "Cannot identify the release channel for $label" }
    $latest = [version]$channels[0].latestVersion
    $label = "$product ($($channels[0].channelId))"
    if ($latest -gt $installed) {
        return @{ Text="$label [$installed -> $latest]  Published, availability on this PC unconfirmed"; Color='Yellow' }
    }
    if ($latest -lt $installed) { return @{ Text="$label [$installed]  Ahead of published channel"; Color='Gray' } }
    return @{ Text="$label [$installed]  Matches published version"; Color='Green' }
}

function Get-NVCleanstallPath {
    $dirs = foreach ($base in 'HKLM:\SOFTWARE','HKLM:\SOFTWARE\WOW6432Node') {
        Get-ItemProperty "$base\Microsoft\Windows\CurrentVersion\Uninstall\*" -ErrorAction Ignore |
            Where-Object DisplayName -eq 'NVCleanstall' | ForEach-Object { $_.InstallLocation }
    }
    $userDir = Get-ItemPropertyValue -LiteralPath 'HKCU:\Software\TechPowerUp\NVCleanstall' -Name InstallPath -ErrorAction Ignore
    foreach ($dir in @($dirs) + @($userDir, "$env:ProgramFiles\NVCleanstall")) {
        if ($dir -notmatch '^[A-Z]:\\') { continue }
        $exe = [IO.Path]::Combine($dir, 'NVCleanstall.exe')
        if (Test-Path -LiteralPath $exe -PathType Leaf) { return $exe }
    }
}

function Get-NvidiaTarget {
    $adapters = Get-CimInstance Win32_VideoController -Property PNPDeviceID,AdapterCompatibility,Name -ErrorAction Stop
    $gpu = $adapters | Where-Object {
        $_.PNPDeviceID -like 'PCI\VEN_10DE&*' -or $_.AdapterCompatibility -match '^NVIDIA\b' -or $_.Name -match '^NVIDIA\b'
    }
    if (!$gpu) { return @{ Unavailable=$true; Text='No NVIDIA GPU detected'; Color='Gray' } }
    $exe = Get-NVCleanstallPath
    if (!$exe) { return @{ Unavailable=$true; Text='NVCleanstall not installed'; Color='Gray' } }
    return @{ Exe=$exe }
}

function Invoke-UpdateHelper($Name, $Command, $Options, [int]$TimeoutSeconds) {
    $info = [Diagnostics.ProcessStartInfo]::new($Command)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($arg in $Options) { $info.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::Start($info)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        # Bound both execution and output capture, including inherited pipe handles.
        $done = [Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]@($output, $errors, $process.WaitForExitAsync()))
        if (!$done.Wait($TimeoutSeconds * 1000)) {
            if (!$process.HasExited) { $process.Kill() }
            $message = "$Name helper timed out after $TimeoutSeconds seconds."
            # A driver installer may already have been handed over to the user.
            if ($Name -eq 'NVCleanstall' -and (Get-Process NVCleanstall -ErrorAction SilentlyContinue)) {
                $message += ' Close NVCleanstall manually to resume Windows driver downloads.'
            }
            throw $message
        }
        $json = $output.Result
        $code = $process.ExitCode
        if (!$json -and $errors.Result) { throw $errors.Result.Trim() }
    } finally { $process.Dispose() }
    if ($code -and !("$json".TrimStart().StartsWith('{'))) { throw "$Name helper failed (exit $code). $json" }
    $result = $json | ConvertFrom-Json
    if ($result.Error) { throw $result.Error }
    if ($code -or !$result.Text) { throw "$Name helper failed (exit $code)" }
    return $result
}

if ($Name -eq 'Office') { return Get-OfficeUpdate }

# Both WinRT and the elevated UI Automation helper run under Windows PowerShell.
$shell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
if (!(Test-Path -LiteralPath $shell -PathType Leaf)) {
    return @{ Unavailable=$true; Text='Windows PowerShell 5.1 is unavailable'; Color='Gray' }
}
$options = @('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File',"$PSScriptRoot\$Name-update.ps1")
if ($Apply) { $options += '-Apply' }
if ($Name -eq 'Nvidia') {
    $target = Get-NvidiaTarget
    if ($target.Unavailable) { return $target }
    if ($OnReady) { & $OnReady }
    # Killing the gsudo client does not reliably stop the elevated PowerShell process.
    # Share one deadline so the helper can end polling and close its own window.
    $timeoutSeconds = 180
    $deadline = [datetime]::UtcNow.AddSeconds($timeoutSeconds).Ticks
    $options = @('--direct', $shell) + $options + @('-Exe', $target.Exe, '-DeadlineTicks', $deadline)
    $gsudo = (Get-Command gsudo.exe -CommandType Application -ErrorAction Stop).Source
    $activity = 'Waiting for NVCleanstall...'
    Write-Progress -Activity $activity
    try { return Invoke-UpdateHelper 'NVCleanstall' $gsudo $options $timeoutSeconds }
    finally { Write-Progress -Activity $activity -Completed }
}
return Invoke-UpdateHelper 'Windows Update' $shell $options 120
