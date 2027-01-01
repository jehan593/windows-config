# ==============================================================================
# 1. ENVIRONMENT & INITIALIZATION
# ==============================================================================
$ConfigPath = $env:WINDOWS_CONFIG_PATH
# Optional programs are resolved only by the commands that use them.
. "$ConfigPath\helpers\repo-list.ps1"
. "$ConfigPath\helpers\packages.ps1"
. "$ConfigPath\helpers\font-install.ps1"
. "$ConfigPath\helpers\betterfox.ps1"

$env:FZF_DEFAULT_OPTS = '--exact --cycle --border=rounded --color=bg+:#3b4252,bg:#2e3440,spinner:#81a1c1,hl:#c2a166,fg:#d8dee9,header:#5e81ac,info:#b48ead,pointer:#88c0d0,marker:#ebcb8b,fg+:#e5e9f0,prompt:#81a1c1,hl+:#ebcb8b,border:#4c566a --bind "ctrl-a:toggle-all"'

function _WriteProfileCache([string]$Path, [string[]]$Lines)
{
    # Keep the last good file visible to concurrent shells until the write succeeds.
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    $tmp = "$Path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllLines($tmp, $Lines)
        [IO.File]::Move($tmp, $Path, $true)
    }
    finally { [IO.File]::Delete($tmp) }
}

function Import-CachedCommand
{
    param([string]$Command, [string]$CacheName)
    $src = Get-Command $Command -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if (-not $src) { return $false }

    try {
        $exe = [IO.FileInfo]::new($src.Source)
        $cache = "$env:LOCALAPPDATA\windows-config-files\ps-cache\$CacheName.ps1"
        $stamp = "# $($exe.FullName) $($exe.LastWriteTimeUtc.Ticks) $($exe.Length)"
        if (-not [IO.File]::Exists($cache) -or (Get-Content -LiteralPath $cache -TotalCount 1 -ErrorAction Stop) -cne $stamp) {
            $options = @('init', 'powershell')
            if ($Command -eq 'starship') { $options += '--print-full-init' }
            $lines = @(& $exe.FullName @options)
            if ($LASTEXITCODE -ne 0 -or -not ($lines -join '').Trim()) { throw 'Empty or failed initialization' }
            $null = [scriptblock]::Create(($lines -join [Environment]::NewLine))
            _WriteProfileCache $cache (@($stamp) + $lines)
        }
        $null = . $cache
        return $true
    }
    catch {
        Write-Warning "Could not initialize $Command. $($_.Exception.Message)"
        return $false
    }
}

# Only wrap a freshly initialized prompt. On a second load the existing
# prompt may already be our wrapper or the zoxide hook.
$_origPromptDef = if (Import-CachedCommand -Command "starship" -CacheName "starship_init") {
    (Get-Item Function:\prompt).ScriptBlock
}

Register-ArgumentCompleter -Native -CommandName winget -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    if (-not (Get-Command winget -CommandType Application -ErrorAction Ignore)) { return }
    $position = $cursorPosition - $commandAst.Extent.StartOffset
    winget complete --word="$wordToComplete" --commandline $commandAst.ToString() --position $position 2>$null |
        ForEach-Object { if ($_) { [Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_) } }
}

# ==============================================================================
# 2. DEFERRED LOADING
# ==============================================================================
$_deferredWork = {
    if (-not $script:_iconsScheduled) {
        $null = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -MaxTriggerCount 1 -Action {
            Import-Module Terminal-Icons -Global -ErrorAction SilentlyContinue
        }
        $script:_iconsScheduled = $true
    }
    $null = Import-CachedCommand -Command "zoxide" -CacheName "zoxide_init"
    if (-not [Console]::IsOutputRedirected -and (Get-Command Set-PSReadLineOption -ErrorAction Ignore)) {
        Set-PSReadLineOption -PredictionSource HistoryAndPlugin -PredictionViewStyle InlineView
    }
}

function prompt
{
    if ($script:_deferredWork)
    {
        & $script:_deferredWork
        $script:_deferredWork = $null
    }
    if ($script:_origPromptDef) { & $script:_origPromptDef } else { "PS $PWD$('>' * ($nestedPromptLevel + 1)) " }
}

# ==============================================================================
# 3. INTERNAL HELPERS
# ==============================================================================
function _RequireApplication([string[]]$Names)
{
    foreach ($name in $Names) {
        if (-not (Get-Command $name -CommandType Application -ErrorAction Ignore)) {
            throw "$name is required for this command."
        }
    }
}

function _WingetAction
{
    param([string]$Verb, [string[]]$Ids, [string[]]$ExtraArgs = @(), [switch]$Batch)

    # Multi-select picks become one winget process: positional exact queries
    # are processed one by one inside it, so a failing package does not stop
    # the rest. Only used where the caller opts in (inst/uinst) - upp keeps
    # its per-package loop.
    if ($Batch -and $Ids.Count -gt 1)
    {
        $argsStr = if ($ExtraArgs) { " " + ($ExtraArgs -join " ") } else { "" }
        $cmdEntry = "winget $Verb -e $($Ids -join ' ') --interactive$argsStr"

        Write-Host ""
        winget $Verb -e @Ids --interactive @ExtraArgs
        $code = $LASTEXITCODE
        if ('Microsoft.PowerShell.PSConsoleReadLine' -as [type]) {
            [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory($cmdEntry)
        }
        if (-not (_WinGetSucceeded $code $Verb)) { throw "WinGet $Verb batch failed (exit $code)" }
        return
    }

    $failedIds = @()
    foreach ($id in $Ids)
    {
        Write-Host ""
        winget $Verb --id $id --exact --interactive @ExtraArgs
        if (-not (_WinGetSucceeded $LASTEXITCODE $Verb)) {
            $failedIds += "$id (exit $LASTEXITCODE)"
        }

        $argsStr = if ($ExtraArgs) { " " + ($ExtraArgs -join " ") } else { "" }
        $cmdEntry = "winget $Verb --id $id --exact --interactive$argsStr"

        if ('Microsoft.PowerShell.PSConsoleReadLine' -as [type]) {
            [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory($cmdEntry)
        }
    }
    if ($failedIds.Count) { throw "WinGet $Verb failed for $($failedIds -join ', ')" }
}

function _WinGetSucceeded($Code, $Verb)
{
    $outcome = Get-WinGetOutcome $Code $Verb
    if ($outcome -eq 'Restart') {
        Write-Host "WinGet reported a required or initiated restart." -ForegroundColor Yellow
    }
    return $outcome -ne 'Failed'
}

# ==============================================================================
# 4. PROFILE MANAGEMENT
# ==============================================================================
function reload
{
    $loc = $PWD.Path -replace "'", "''"
    pwsh -NoExit -Command "Set-Location '$loc'"
    exit
}

function rexp
{
    Stop-Process -Name explorer -Force
}

# ==============================================================================
# 5. SHELL ADDITIONS
# ==============================================================================
function lsf{ Get-ChildItem -Force @args }
function rmf { Remove-Item -Force @args }
function rmr { Remove-Item -Recurse @args }
function rmrf { Remove-Item -Recurse -Force @args }
function cpr { Copy-Item -Recurse @args }
function .. { Set-Location .. }
function ... { Set-Location ../.. }

function trash {
    Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
    foreach ($item in $args) {
        $path = Get-Item -LiteralPath $item -Force -ErrorAction SilentlyContinue
        try {
            if ($path.PSIsContainer) {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($path.FullName, 'OnlyErrorDialogs', 'SendToRecycleBin')
            } else {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($path.FullName, 'OnlyErrorDialogs', 'SendToRecycleBin')
            }
        } catch {
            Write-Host "Failed: $_" -ForegroundColor Red
        }
    }
}

function sz {
    param(
        [Parameter(ValueFromPipeline=$true)]
        [string]$path = "."
    )

    begin {
        # -Strict surfaces access-denied instead of swallowing it, so un-elevated
        # attempts detect when to escalate without spawning gsudo every call.
        $sizeScript = {
            param($targetPath, [switch]$Strict)
            $eap = if ($Strict) { 'Stop' } else { 'SilentlyContinue' }

            $obj = Get-Item -LiteralPath $targetPath -ErrorAction Stop
            $fullName = $obj.FullName
            $size = 0
            if ($obj.PSIsContainer) {
                $size = (Get-ChildItem -LiteralPath $fullName -Recurse -Force -File -ErrorAction $eap |
                         Measure-Object -Property Length -Sum).Sum
                if ($null -eq $size) { $size = 0 }
            } else {
                $size = $obj.Length
            }

            $friendlySize = if ($size -lt 1KB) { "$size bytes" }
                            elseif ($size -lt 1MB) { "{0:N2} KB" -f ($size / 1KB) }
                            elseif ($size -lt 1GB) { "{0:N2} MB" -f ($size / 1MB) }
                            else { "{0:N2} GB" -f ($size / 1GB) }

            Write-Host "$friendlySize ($fullName)"
        }
    }
    process {
        try {
            & $sizeScript $path -Strict
        }
        catch [System.UnauthorizedAccessException] {
            _RequireApplication gsudo
            Write-Host "Access denied, retrying elevated..." -ForegroundColor Yellow
            gsudo $sizeScript -args $path
        }
        catch {
            Write-Host "Failed: $_" -ForegroundColor Red
        }
    }
}

function wage
{
   try{
    $installDate = (Get-CimInstance Win32_OperatingSystem).InstallDate
    $days = (New-TimeSpan -Start $installDate -End (Get-Date)).Days
        Write-Host "$days day(s)"
    }
    catch {
        Write-Host "Failed: $_" -ForegroundColor Red
    }
}

function cleanimg
{
    if (-not $args) { Write-Host "Usage: cleanimg <image>..." -ForegroundColor Yellow; return }

    _RequireApplication exiftool
    foreach ($img in $args)
    {
        $filePath = (Get-Item -LiteralPath $img -ErrorAction SilentlyContinue)?.FullName
        if (-not $filePath) { Write-Host "Not found: $img" -ForegroundColor Red; continue }

        # -q keeps exiftool silent on success; the exit code decides the result
        # and its error text is shown on failure. A full path is passed rather
        # than '$img' so leading-dash filenames can't be parsed as options.
        $output = & exiftool -q -all= -overwrite_original $filePath 2>&1
        if ($LASTEXITCODE -ne 0)
        {
            Write-Host "Failed to clean: $img" -ForegroundColor Red
            $output | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
            continue
        }

        Write-Host "Cleaned metadata: $img" -ForegroundColor Green

        # Rename to a random 12-char alphanumeric name, keeping the extension.
        $chars = ([char[]](48..57)) + ([char[]](65..90)) + ([char[]](97..122))
        $newName = -join ($chars | Get-Random -Count 12)
        try
        {
            $newPath = Join-Path (Split-Path $filePath -Parent) "$newName$([System.IO.Path]::GetExtension($filePath))"
            if (Test-Path -LiteralPath $newPath) { throw "name collision: $newName" }
            Rename-Item -LiteralPath $filePath -NewName "$newName$([System.IO.Path]::GetExtension($filePath))" -ErrorAction Stop
            Write-Host "Renamed to: $newName" -ForegroundColor Green
        }
        catch
        {
            Write-Host "Rename failed: $($_.Exception.Message.Trim())" -ForegroundColor Red
        }
    }
}

# ==============================================================================
# 6. CORE UTILITIES
# ==============================================================================
function rr
{
    $lastCommand = (Get-History -Count 1).CommandLine
    if (-not $lastCommand)
    {
        Write-Host "No history found in current session." -ForegroundColor Yellow
        return
    }
    gsudop $lastCommand
}

function gsudop
{
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        [string[]]$CommandArgs
    )
    _RequireApplication gsudo
    if ($CommandArgs.Count -eq 1) {
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($CommandArgs[0]))
        gsudo --loadProfile pwsh -EncodedCommand $encoded
    }
    elseif ($CommandArgs) {
        gsudo --loadProfile $CommandArgs
    }
    else {
        gsudo
    }
}

function cleanup
{
    _RequireApplication gsudo
    gsudo {
        param($userTemp, $sysTemp)
        Write-Host "`n>DISM Cleanup" -ForegroundColor Blue
        try {
            dism.exe /online /Cleanup-Image /StartComponentCleanup
            if ($LASTEXITCODE -eq 3010) { Write-Host "DISM cleanup requires a restart" -ForegroundColor Yellow }
            elseif ($LASTEXITCODE -ne 0) { throw "Exit code $LASTEXITCODE" }
        } catch {
            Write-Host "DISM Failed: $($_.Exception.Message)" -ForegroundColor Red
        }

        Write-Host "`n>Disk Cleanup" -ForegroundColor Blue
        try {
            # Wait for the GUI executable so the exit code belongs to this run.
            cleanmgr.exe /d C: /VERYLOWDISK | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "Exit code $LASTEXITCODE" }
            Write-Host "Disk Cleanup completed" -ForegroundColor Green
        } catch {
            Write-Host "Disk Cleanup Failed: $($_.Exception.Message)" -ForegroundColor Red
        }

        Write-Host "`n>Temp Folder Cleanup" -ForegroundColor Blue
        foreach ($path in @($userTemp, $sysTemp))
        {
            try {
                Remove-Item -Path "$path\*" -Recurse -Force -ErrorAction Stop
                Write-Host "Cleared items inside: $path" -ForegroundColor Green
            }
            catch {
                Write-Host "Failed to clear ${path}: $($_.Exception.Message)" -ForegroundColor Red
            }
        }

        Write-Host "`n>Recycle Bin Cleanup" -ForegroundColor Blue
        try {
            Clear-RecycleBin -Force -ErrorAction Stop
            Write-Host "Recycle Bin Cleaned" -ForegroundColor Green
        }
        catch {
            Write-Host "Recycle Bin Cleanup Failed: $($_.Exception.Message)" -ForegroundColor Red
        }

    } -args $env:TEMP, "$env:SystemRoot\Temp"
}

function fixgpu
{
    _RequireApplication gsudo
    gsudo {
        Write-Host "`n>GPU Processes Cleanup" -ForegroundColor Blue
        try {
            $smiPath = "C:\Windows\System32\nvidia-smi.exe"
            $smiOutput = (& $smiPath --query-compute-apps=pid --format=csv,noheader 2>$null) |
                             Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
            if ($null -eq $smiOutput -or $smiOutput.Count -eq 0) {
                Write-Host "No active GPU processes found to clean." -ForegroundColor Yellow
            } else {
                foreach ($line in $smiOutput) {
                    $procId = $line.Trim()
                    if ($procId -match '^\d+$') {
                        try {
                            Stop-Process -Id ([int]$procId) -Force -ErrorAction Stop
                            Write-Host "Stopped GPU Process: $procId" -ForegroundColor Green
                        }
                        catch {
                            Write-Host "Failed to stop ${procId}: $($_.Exception.Message)" -ForegroundColor Red
                        }
                    }
                }
            }
            Start-Sleep -Milliseconds 500
        }catch {
            Write-Host "Process cleanup critical failure: $($_.Exception.Message)" -ForegroundColor Red
        }

        Write-Host "`n>GPU Quick Kick" -ForegroundColor Blue
        try {
            $Definition = @"
            using System;
            using System.Runtime.InteropServices;
            public class GPUKick {
                [DllImport("d3d9.dll")] public static extern IntPtr Direct3DCreate9(uint sdkVersion);
            }
"@
            if (-not ([System.Management.Automation.PSTypeName]'GPUKick').Type) {
                Add-Type -TypeDefinition $Definition -ErrorAction Stop
            }

            [GPUKick]::Direct3DCreate9(32) | Out-Null
            Start-Sleep -Milliseconds 800
            Write-Host "GPU Quick Kick completed" -ForegroundColor Green
        }catch {
            Write-Host "GPU Kick Failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function _SyscheckRow($level, $label, $value)
{
    switch ($level) {
        'ok'   { $color = 'Green';  $icon = '✓' }
        'warn' { $color = 'Yellow'; $icon = '!' }
        'bad'  { $color = 'Red';    $icon = '✗' }
    }
    $script:syscheckLevels += $level
    Write-Host ("  {0}  {1,-16} {2}" -f $icon, $label, $value) -ForegroundColor $color
}

function _SyscheckClock
{
    $service = Get-Service -Name W32Time -ErrorAction Stop
    if ($service.StartType -eq 'Disabled') {
        _SyscheckRow warn "Clock" "Windows Time is disabled"
        return
    }
    if ($service.Status -eq 'Stopped') {
        # Windows Time can stop after syncing. Event 261 records a clock adjustment.
        $last = Get-WinEvent -FilterHashtable @{
            LogName = 'Microsoft-Windows-Time-Service/Operational'; Id = 261
        } -MaxEvents 1 -ErrorAction Stop
        $now = Get-Date
        if (!$last.TimeCreated -or $last.TimeCreated -gt $now) {
            _SyscheckRow warn "Clock" "could not verify last sync"
            return
        }
        $age = $now - $last.TimeCreated
        $elapsed = if ($age.Days) { "$($age.Days)d $($age.Hours)h" }
                   elseif ($age.Hours) { "$($age.Hours)h $($age.Minutes)m" }
                   else { "$($age.Minutes)m" }
        $level = if ($age.TotalDays -gt 7) { 'warn' } else { 'ok' }
        _SyscheckRow $level "Clock" "last synced $elapsed ago"
        return
    }

    $timeStatus = (w32tm /query /status 2>$null) -join "`n"
    if ($LASTEXITCODE -ne 0 -or -not $timeStatus) { _SyscheckRow warn "Clock" "could not be checked" }
    elseif ($timeStatus -match 'not synchronized') { _SyscheckRow warn "Clock" "not synced" }
    else { _SyscheckRow ok "Clock" "synced" }
}

function syscheck
{
    $script:syscheckLevels = @()
    $os = $battery = $null
    try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop }
    catch { _SyscheckRow warn "OS" "could not be read" }
    try { $battery = Get-CimInstance Win32_Battery -ErrorAction Stop | Select-Object -First 1 }
    catch { _SyscheckRow warn "Battery" "could not be read" }
    $batteryScript = {
        $report = Join-Path $env:TEMP "syscheck-battery-$PID.html"
        powercfg /batteryreport /output $report | Out-Null
        try {
            if ($LASTEXITCODE -ne 0) { return }
            $html = Get-Content -Raw -LiteralPath $report -ErrorAction Stop
        }
        finally { Remove-Item -LiteralPath $report -Force -ErrorAction SilentlyContinue }
        if ($html -match 'DESIGN CAPACITY</span></td><td>([\d,]+) mWh') { [pscustomobject]@{ Design = [int64]($Matches[1] -replace ',', ''); Full = $(if ($html -match 'FULL CHARGE CAPACITY</span></td><td>([\d,]+) mWh') { [int64]($Matches[1] -replace ',', '') }) } }
    }
    $batteryJob = $null
    $batteryNow = $null
    if ($battery) {
        try { $batteryJob = Start-ThreadJob $batteryScript -ErrorAction Stop }
        catch { try { $batteryNow = & $batteryScript } catch { $batteryNow = $null } }
    }

    Write-Host "`n>Services" -ForegroundColor Blue
    try {
        $failed = @(Get-CimInstance Win32_Service -Filter "StartMode='Auto' AND State='Stopped'" -ErrorAction Stop |
            Where-Object { $_.ExitCode -ne 0 } | ForEach-Object Name)
        if ($failed.Count -eq 0) { _SyscheckRow ok "Failed services" "none" }
        else { _SyscheckRow bad "Failed services" ($failed -join ', ') }
    }
    catch { _SyscheckRow warn "Failed services" "could not be read" }

    Write-Host "`n>Disk usage" -ForegroundColor Blue
    try { $volumes = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop | Where-Object Size -gt 0) }
    catch { $volumes = @() }
    if (-not $volumes.Count) { _SyscheckRow warn "Disk usage" "could not be read" }
    foreach ($v in $volumes) {
        if ($null -eq $v.FreeSpace) { _SyscheckRow warn $v.DeviceID "free space unavailable"; continue }
        $used = [math]::Floor(100 - $v.FreeSpace * 100 / $v.Size)
        $free = [math]::Round($v.FreeSpace / 1GB, 1)
        $level = if ($used -ge 95) { 'bad' } elseif ($used -ge 85) { 'warn' } else { 'ok' }
        _SyscheckRow $level $v.DeviceID "$used% used · $free GB free"
    }

    Write-Host "`n>Disk health" -ForegroundColor Blue
    try { $disks = @(Get-PhysicalDisk -ErrorAction Stop) }
    catch { $disks = @() }
    if ($disks.Count -eq 0) { _SyscheckRow warn "Disks" "could not be read" }
    foreach ($d in $disks) {
        $level = switch ($d.HealthStatus) { 'Healthy' { 'ok' } 'Unhealthy' { 'bad' } default { 'warn' } }
        _SyscheckRow $level $d.FriendlyName "$($d.HealthStatus)"
    }

    Write-Host "`n>Memory" -ForegroundColor Blue
    if ($os.TotalVisibleMemorySize -gt 0 -and $null -ne $os.FreePhysicalMemory) {
        $freeMb = [int]($os.FreePhysicalMemory / 1KB)
        $mpct = [int](100 - $os.FreePhysicalMemory * 100 / $os.TotalVisibleMemorySize)
        $level = if ($mpct -ge 90) { 'warn' } else { 'ok' }
        _SyscheckRow $level "RAM" "$mpct% used · $freeMb MB available"
    }
    else { _SyscheckRow warn "RAM" "could not be read" }

    if ($battery) {
        Write-Host "`n>Battery" -ForegroundColor Blue
        $onAc = $battery.BatteryStatus -in 2, 3, 6, 7, 8, 9
        if ($null -eq $battery.EstimatedChargeRemaining) { _SyscheckRow warn "Charge" "unknown" }
        else { _SyscheckRow ok "Charge" "$($battery.EstimatedChargeRemaining)% · $(if ($onAc) { 'on AC power' } else { 'on battery' })" }
        $capacity = $batteryNow
        if ($batteryJob) {
            try { $capacity = Receive-Job $batteryJob -Wait -ErrorAction Stop }
            catch { $capacity = $null }
            finally { Remove-Job $batteryJob -Force -ErrorAction SilentlyContinue }
        }
        if ($capacity -and $capacity.Design -gt 0 -and $capacity.Full) {
            $health = [math]::Floor($capacity.Full * 100 / $capacity.Design)
            $level = if ($health -lt 80) { 'warn' } else { 'ok' }
            _SyscheckRow $level "Health" "$health% of design capacity"
        }
        else { _SyscheckRow warn "Health" "could not be read" }
    }

    Write-Host "`n>System" -ForegroundColor Blue
    try {
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired' -ErrorAction Stop) {
            _SyscheckRow warn "Restart" "Windows Update needs a restart"
        } else {
            _SyscheckRow ok "Restart" "no Windows Update request"
        }
    }
    catch { _SyscheckRow warn "Restart" "could not be checked" }

    try { _SyscheckClock }
    catch { _SyscheckRow warn "Clock" "could not be checked" }

    $bootErrors = $null
    if ($os.LastBootUpTime) {
        try {
            $bootErrors = @(Get-WinEvent -FilterHashtable @{
                LogName = 'System', 'Application'; Level = 1, 2; StartTime = $os.LastBootUpTime
            } -ErrorAction Stop)
        }
        catch {
            # Get-WinEvent raises this specific error for a successful empty query.
            if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound,*') { $bootErrors = @() }
        }
    }
    if ($null -eq $bootErrors) { _SyscheckRow warn "Events" "could not be checked" }
    elseif ($bootErrors.Count) {
        _SyscheckRow warn "Events" "$($bootErrors.Count) error(s) this boot"
        foreach ($entry in $bootErrors) {
            $source = $entry.ProviderName -replace '^Microsoft-Windows-', ''
            $message = ([string]$entry.Message -replace '[\s\p{Cc}]+', ' ').Trim()
            if (!$message) { $message = 'No message available' }
            $color = if ($entry.Level -eq 1) { 'Red' } else { 'Yellow' }
            Write-Host ("     {0:HH:mm:ss}  {1} · {2} [{3}]" -f $entry.TimeCreated, $entry.LogName, $source, $entry.Id) -ForegroundColor $color
            Write-Host "       $message" -ForegroundColor Gray
        }
    }
    else { _SyscheckRow ok "Events" "no errors this boot" }

    $bad = @($script:syscheckLevels | Where-Object { $_ -eq 'bad' }).Count
    $warn = @($script:syscheckLevels | Where-Object { $_ -eq 'warn' }).Count
    Write-Host ("`n" + ("-" * 46)) -ForegroundColor DarkGray
    if ($bad -eq 0 -and $warn -eq 0) { Write-Host "  ✓  All checks passed" -ForegroundColor Green }
    elseif ($bad -eq 0) { Write-Host "  !  $warn warning(s)" -ForegroundColor Yellow }
    else { Write-Host "  ✗  $bad problem(s), $warn warning(s)" -ForegroundColor Red }
}

function twk
{
    & "$ConfigPath\tools\twk.ps1" @args
}

# ==============================================================================
# 7. PACKAGE MANAGEMENT (WINGET + FZF)
# ==============================================================================
function _FzfWingetPicker
{
    param(
        [Parameter(Mandatory)][string[]]$Ids,
        [Parameter(Mandatory)][string]$Header,
        [string]$Height,
        [string]$Prompt
    )

    _RequireApplication fzf
    $fzfArgs = @(
        "--multi", "--reverse",
        "--header", $Header,
        "--preview-window", "right:60%:hidden",
        "--bind", "ctrl-p:toggle-preview"
    )

    # Preview through the cached resolver when it is available - the ids are
    # winget-only, so lookups stay fast and never touch the dead msstore
    # endpoint. Fall back to a bare source-pinned lookup otherwise.
    $previewScript = "$env:WINDOWS_CONFIG_PATH\tools\fzf-winget-preview.ps1"
    if ($env:WINDOWS_CONFIG_PATH -and (Test-Path $previewScript))
    {
        $fzfArgs += @("--preview", "powershell -NoProfile -ExecutionPolicy Bypass -File $previewScript {}")
    }
    else
    {
        $fzfArgs += @("--preview", "winget show --id {} -s winget --exact --accept-source-agreements --disable-interactivity")
    }

    if ($Height) { $fzfArgs += @("--height", $Height) }
    if ($Prompt) { $fzfArgs += @("--prompt", $Prompt) }

    $selected = $Ids | fzf @fzfArgs
    return @($selected | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function inst
{
    param(
        [switch]$Refresh
    )

    _RequireApplication winget,fzf
    $cacheFile = "$env:LOCALAPPDATA\windows-config-files\winget_search_cache.txt"
    $cached = Get-Item -LiteralPath $cacheFile -ErrorAction Ignore
    if ($Refresh -or -not $cached.Length -or $cached.LastWriteTime -lt (Get-Date).AddDays(-7)) {
        Write-Host "Fetching package list..." -ForegroundColor Gray
        try {
            $newIds = @(Find-WinGetPackage -Source winget -ErrorAction Stop | ForEach-Object {
                if ([string]::IsNullOrWhiteSpace($_.Id)) { throw 'Invalid package ID' }
                $_.Id
            })
            if (-not $newIds.Count) { throw 'Empty package list' }
            _WriteProfileCache $cacheFile $newIds
        }
        catch {
            if (-not $cached.Length) { throw }
            Write-Warning "Using the previous WinGet list. $($_.Exception.Message)"
        }
    }

    $cacheIds = Get-Content -LiteralPath $cacheFile -ErrorAction Stop
    $ids = _FzfWingetPicker -Ids $cacheIds -Header "[Ctrl-P]: Preview Info | [Tab]: Multi-select"
    if (-not $ids.Count) { return }

    Write-Host ""
    Write-Host "Selected to install:" -ForegroundColor Green
    $ids | ForEach-Object { Write-Host "+ $_" }

    _WingetAction -Verb "install" -Ids $ids -ExtraArgs @('--source', 'winget') -Batch
}

function uinst
{
    _RequireApplication winget,fzf
    $allIds = Get-WinGetPackage -ErrorAction Stop | Select-Object -ExpandProperty Id
    $ids = _FzfWingetPicker -Ids $allIds -Header "[Ctrl-P]: Preview Info | [Tab]: Multi-select | [Ctrl-A]: Toggle All"
    if (-not $ids.Count) { return }

    Write-Host ""
    Write-Host "Selected to remove:" -ForegroundColor Red
    $ids | ForEach-Object { Write-Host "- $_"}

    _WingetAction -Verb "uninstall" -Ids $ids -Batch
}

function upp
{
    param([switch]$all)

    _RequireApplication winget
    $updates = @(_WingetUpgradePackages -ForBulk:$all)
    if (-not $updates.Count) { Write-Host "Up to date" -ForegroundColor Green; return }

    $allIds = $updates | Select-Object -ExpandProperty Id

    if ($all)
    {
        $ids = $allIds
    }
    else
    {
        $ids = _FzfWingetPicker -Ids $allIds -Header "[Ctrl-P]: Preview | [Tab]: Multi-select | [Ctrl-A]: Toggle All" -Height "70%" -Prompt "Upgrade › "
        if (-not $ids.Count) { return }
    }

    Write-Host ""
    Write-Host "Selected to update:" -ForegroundColor Yellow
    foreach ($id in $ids)
    {
        $pkg = $updates | Where-Object { $_.Id -eq $id } | Select-Object -First 1
        $cur = if ($pkg -and $pkg.InstalledVersion) { $pkg.InstalledVersion } else { "?" }
        $new = if ($pkg -and $pkg.AvailableVersions -and $pkg.AvailableVersions.Count -gt 0) { $pkg.AvailableVersions[0] } else { "?" }
        Write-Host "-> $id " -ForegroundColor Yellow -NoNewline
        Write-Host "[$cur -> $new]" -ForegroundColor White
    }

    if ($all)
    {
        # Keep a single WinGet process and allow apps with unknown installed versions.
        Write-Host "WinGet may also update apps with unknown versions." -ForegroundColor Gray
        $options = @('upgrade', '--all', '--source', 'winget', '--include-unknown', '--interactive',
                     '--accept-package-agreements', '--accept-source-agreements')
        winget @options
        $code = $LASTEXITCODE
        if ('Microsoft.PowerShell.PSConsoleReadLine' -as [type]) {
            [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory("winget $($options -join ' ')")
        }
        if (-not (_WinGetSucceeded $code 'upgrade')) { throw "WinGet upgrade failed (exit $code)" }
    }
    else
    {
        _WingetAction -Verb "upgrade" -Ids $ids -ExtraArgs @('--source', 'winget')
    }
}

# ==============================================================================
# 8. UPDATES & MAINTENANCE
# ==============================================================================

function _ShowGitUpdateStatus
{
    param(
        [string]$RepoPath,
        [string]$Label,
        [string]$Hint,
        [switch]$AsObject
    )

    if (-not (Test-Path (Join-Path $RepoPath ".git")))
    {
        if ($AsObject) { return [pscustomobject]@{ Status = "missing"; Label = $Label; Message = "$Label not found" } }
        Write-Host "$Label not found" -ForegroundColor Yellow; return
    }

    git -C $RepoPath fetch --quiet 2>$null
    if ($LASTEXITCODE -ne 0)
    {
        if ($AsObject) { return [pscustomobject]@{ Status = "error"; Label = $Label; Message = "$Label fetch failed" } }
        Write-Host "$Label fetch failed" -ForegroundColor Red; return
    }

    $behind = git -C $RepoPath rev-list --count 'HEAD..@{u}' 2>$null
    if ($LASTEXITCODE -ne 0)
    {
        if ($AsObject) { return [pscustomobject]@{ Status = "error"; Label = $Label; Message = "$Label has no upstream branch" } }
        Write-Host "$Label has no upstream branch" -ForegroundColor Yellow; return
    }

    if ([int]$behind -gt 0)
    {
        $msg = "$Label $behind commit(s) behind"
        if ($Hint) { $msg += ", run '$Hint'" }
        if ($AsObject) { return [pscustomobject]@{ Status = "update"; Label = $Label; Message = $msg } }
        Write-Host $msg -ForegroundColor Yellow
    }
    else
    {
        if ($AsObject) { return [pscustomobject]@{ Status = "ok"; Label = $Label; Message = "$Label up to date" } }
        Write-Host "$Label up to date" -ForegroundColor Green
    }
}

function _ShowWinGetUpdates($wingetJob)
{
    $packages = $null
    if ($wingetJob)
    {
        try {
            $packages = @(Receive-Job $wingetJob -Wait -ErrorAction Stop)
            if ($wingetJob.State -ne 'Completed') { $packages = $null }
        } catch { $packages = $null }
        Remove-Job $wingetJob -Force -ErrorAction SilentlyContinue
    }
    if ($null -eq $packages) { $packages = @(_WingetUpgradePackages) }
    if ($packages.Count -gt 0) {
        foreach ($p in $packages) {
            $new = if ($p.AvailableVersions -and $p.AvailableVersions.Count -gt 0) { $p.AvailableVersions[0] } else { "?" }
            Write-Host "-> $($p.Id) " -ForegroundColor Yellow -NoNewline
            Write-Host "[$($p.InstalledVersion) -> $new]" -ForegroundColor White
        }
        Write-Host ""
        Write-Host "$($packages.Count) update(s) available" -ForegroundColor Yellow
    } else {
        Write-Host "Up to date" -ForegroundColor Green
    }
}

function _ShowStoreUpdates
{
    $lines = @(store updates --format jsonl)
    if ($LASTEXITCODE -ne 0) { throw "Store CLI exited with code $LASTEXITCODE" }
    $completed = $null
    $updates = foreach ($line in $lines) {
        if (-not $line.Trim()) { continue }
        $event = $line | ConvertFrom-Json -ErrorAction Stop
        switch ($event.type) {
            'item' {
                if ($event.data.status -eq 'StoreUpdateAvailable') {
                    $name = $event.data.displayName ?? $event.data.packageId
                    if (-not $name) { throw 'Store returned an unnamed update' }
                    $name
                }
            }
            'error' { throw ($event.data.message ?? 'Store reported an error') }
            'completed' { $completed = $event.data }
        }
    }
    if ($completed.status -ne 'succeeded' -or $completed.partial -or
        $null -eq $completed.count -or $completed.count -ne @($updates).Count) {
        throw 'Store returned incomplete update results'
    }
    if (-not $updates) { Write-Host "Up to date" -ForegroundColor Green; return }
    foreach ($name in $updates) { Write-Host "-> $name" -ForegroundColor Yellow }
    Write-Host "$($completed.count) update(s) available" -ForegroundColor Yellow
}

function _ShowSystemUpdate($Name, $Job, [switch]$Apply, [switch]$Standalone)
{
    $title = @{ Office='Microsoft Office'; Windows='Windows Update'; Nvidia='NVIDIA Driver' }[$Name]
    # An available check can start reporting progress before its result arrives.
    $shown = [ref]$false
    $showTitle = {
        if (!$shown.Value) {
            Write-Host "`n>$title" -ForegroundColor Blue
            $shown.Value = $true
        }
    }
    if ($Standalone) { & $showTitle }
    try {
        if ($Job) {
            $result = Receive-Job $Job -Wait -ErrorAction Stop
            if ($Job.State -ne 'Completed' -or !$result.Text) { throw "$Name check returned no result" }
        } else {
            $result = & "$ConfigPath\helpers\system-updates.ps1" $Name -Apply:$Apply -OnReady $showTitle
        }
        if (!$Standalone -and $result.Unavailable) { return }
    } catch {
        & $showTitle
        throw
    } finally {
        if ($Job) { Remove-Job $Job -Force -ErrorAction SilentlyContinue }
    }
    & $showTitle
    Write-Host $result.Text -ForegroundColor $result.Color
}

function upw
{
    _ShowSystemUpdate Windows -Apply -Standalone
}

function upnv
{
    _ShowSystemUpdate Nvidia -Apply -Standalone
}

function cup
{
    # The slow independent checks below fan out first: Start-ThreadJob adds
    # extra runspaces in-process, which also means a job calling Write-Host
    # would print through this very console - so every job is compute-only
    # and silent, and colors are applied when its result is received. The
    # sections keep printing in the usual order; each waits only on its own
    # job. Without ThreadJob (or on a job failure) the check runs inline.
    $wingetJob = $foxJob = $fontJob = $windowsJob = $officeJob = $null
    if (Get-Command Start-ThreadJob -ErrorAction SilentlyContinue)
    {
        # Jobs dot-source the helpers themselves - no session state crosses a
        # runspace, so the functions they need must come from files.
        $systemChecks = "$ConfigPath\helpers\system-updates.ps1"
        $windowsJob = try { Start-ThreadJob { & $using:systemChecks Windows } } catch { $null }
        $officeJob = try { Start-ThreadJob { & $using:systemChecks Office } } catch { $null }
        $wingetJob = try { Start-ThreadJob {
            Import-Module Microsoft.WinGet.Client -ErrorAction Stop
            . "$using:ConfigPath\helpers\packages.ps1"
            _WingetUpgradePackages
        } } catch { $null }
        $foxJob = try { Start-ThreadJob {
            $ConfigPath = $using:ConfigPath
            . "$ConfigPath\helpers\betterfox.ps1"
            _GetBetterfoxUserJs
        } } catch { $null }
        $fontJob = try { Start-ThreadJob {
            . "$using:ConfigPath\helpers\font-install.ps1"
            Install-MartianMonoFont -CheckOnly
        } } catch { $null }
    }

    Write-Host "`n>GitGet" -ForegroundColor Blue
    try { gitget check }
    catch { Write-Host "Check failed: $($_.Exception.Message)" -ForegroundColor Red }

    Write-Host "`n>Winget" -ForegroundColor Blue
    try { _ShowWinGetUpdates $wingetJob }
    catch { Write-Host "Check failed: $($_.Exception.Message)" -ForegroundColor Red }

    Write-Host "`n>Microsoft Store" -ForegroundColor Blue
    try { _ShowStoreUpdates }
    catch { Write-Host "Check failed: $($_.Exception.Message)" -ForegroundColor Red }

    Write-Host "`n>Betterfox" -ForegroundColor Blue
    try
    {
        $profiles = @(_GetBetterfoxProfiles)
        if ($profiles.Count -eq 0)
        { Write-Host "No Firefox profiles found" -ForegroundColor Red }
        else
        {
            $fox = $null
            if ($foxJob)
            {
                try { $fox = Receive-Job $foxJob -Wait -ErrorAction Stop } catch { $fox = $null }
            }
            if (-not $fox) { $fox = _GetBetterfoxUserJs }
            $newHash = $fox.Hash
            if ($fox.Offline) { Write-Host "Betterfox unavailable. Comparing against cached settings." -ForegroundColor Yellow }
            $behind = @()
            foreach ($prof in $profiles)
            {
                $jsPath = Join-Path $prof.FullName "user.js"
                $current = _TestBetterfoxCurrent $jsPath $newHash
                if (-not $current)
                { $behind += $prof.Name }
            }
            if ($behind.Count -eq 0) {
                if ($fox.Offline) { Write-Host "Profiles match the cache" -ForegroundColor Yellow }
                else { Write-Host "Up to date" -ForegroundColor Green }
            }
            else
            {
                Write-Host "New or outdated profile(s), run 'upf'" -ForegroundColor Yellow
                foreach ($p in $behind) { Write-Host "  $p" -ForegroundColor Yellow }
            }
        }
    }
    catch { Write-Host "Check failed: $($_.Exception.Message)" -ForegroundColor Red }
    finally { if ($foxJob) { Remove-Job $foxJob -Force -ErrorAction SilentlyContinue } }

    Write-Host "`n>Martian Mono Nerd Font" -ForegroundColor Blue
    try
    {
        $r = $null
        if ($fontJob)
        {
            try { $r = @(Receive-Job $fontJob -Wait -ErrorAction Stop) | Select-Object -First 1 } catch { $r = $null }
            Remove-Job $fontJob -Force -ErrorAction SilentlyContinue
        }
        if (-not ($r -and $r.PSObject.Properties['Success'])) { $r = Install-MartianMonoFont -CheckOnly }
        if     ($r.UpToDate) { Write-Host "Up to date" -ForegroundColor Green }
        elseif ($r.Success)  { Write-Host "Update available, run 'upfont'" -ForegroundColor Yellow }
        else                 { Write-Host "Check failed: $($r.Error)" -ForegroundColor Red }
    }
    catch { Write-Host "Check failed: $($_.Exception.Message)" -ForegroundColor Red }

    # NVCleanstall temporarily blocks Windows driver downloads while open.
    $checks = [ordered]@{ Office=$officeJob; Windows=$windowsJob; Nvidia=$null }
    foreach ($name in $checks.Keys) {
        try { _ShowSystemUpdate $name $checks[$name] }
        catch { Write-Host "Check failed: $($_.Exception.Message)" -ForegroundColor Red }
    }

    Write-Host "`n>Cloned Repos" -ForegroundColor Blue
    if (-not (Get-Command git -CommandType Application -ErrorAction Ignore)) {
        Write-Host "Git is required to check repository and Windows Config updates." -ForegroundColor Red
        return
    }
    # Repos are independent, so the fetches run in parallel, then results are
    # re-sorted into repo-list order so the report prints exactly as the serial
    # loop did. ForEach-Object -Parallel cannot take a function as a $using:
    # variable, so this inlines _ShowGitUpdateStatus's -AsObject branch - keep
    # the two in sync.
    $repos    = @(Get-RepoList | ForEach-Object { Get-RepoEntry $_ })
    $orderIds = @{}
    for ($i = 0; $i -lt $repos.Count; $i++) { $orderIds[$repos[$i].Name] = $i }
    $repoResults = $repos | ForEach-Object -Parallel {
        $repoPath = $_.Path
        $label    = $_.Name

        if (-not (Test-Path (Join-Path $repoPath ".git")))
        { [pscustomobject]@{ Status = "missing"; Label = $label; Message = "$label not found" }; return }

        git -C $repoPath fetch --quiet 2>$null
        if ($LASTEXITCODE -ne 0)
        { [pscustomobject]@{ Status = "error"; Label = $label; Message = "$label fetch failed" }; return }

        $behind = git -C $repoPath rev-list --count 'HEAD..@{u}' 2>$null
        if ($LASTEXITCODE -ne 0)
        { [pscustomobject]@{ Status = "error"; Label = $label; Message = "$label has no upstream branch" }; return }

        if ([int]$behind -gt 0)
        { [pscustomobject]@{ Status = "update"; Label = $label; Message = "$label $behind commit(s) behind, run 'uprep'" } }
        else
        { [pscustomobject]@{ Status = "ok"; Label = $label; Message = "$label up to date" } }
    } | Sort-Object { $orderIds[$_.Label] }
    $repoUpdates = @($repoResults | Where-Object { $_.Status -eq "update" })
    $repoErrors  = @($repoResults | Where-Object { $_.Status -ne "update" -and $_.Status -ne "ok" })
    if ($repoUpdates.Count -gt 0 -or $repoErrors.Count -gt 0) {
        $repoResults | Where-Object { $_.Status -ne "ok" } | ForEach-Object {
            $color = if ($_.Status -eq "update") { "Yellow" } else { if ($_.Status -eq "missing") { "Yellow" } else { "Red" } }
            Write-Host $_.Message -ForegroundColor $color
        }
    } else {
        Write-Host "Up to date" -ForegroundColor Green
    }

    Write-Host "`n>Windows Config" -ForegroundColor Blue
    $r = _ShowGitUpdateStatus -RepoPath $ConfigPath -Label "windows-config" -Hint "upc" -AsObject
    if ($r.Status -eq "ok") { Write-Host "Up to date" -ForegroundColor Green }
    else                    { Write-Host $r.Message -ForegroundColor $(if ($r.Status -eq "missing") { "Yellow" } else { "Red" }) }
}

function upall
{
    $sectionFailures = [System.Collections.Generic.List[string]]::new()
    function _RunUpdateSection($Label, [scriptblock]$Action)
    {
        try { & $Action }
        catch {
            $sectionFailures.Add($Label)
            Write-Host "$Label failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    # gitget update pauses any tunnel it hosts and restarts them after - it
    # must run alone, before anything else.
    Write-Host "`n>GitGet Update" -ForegroundColor Blue
    _RunUpdateSection 'GitGet' {
        gitget update -All
        if ($LASTEXITCODE -ne 0) { throw "One or more apps could not be checked or updated" }
    }

    Write-Host "`n>Winget Updates" -ForegroundColor Blue
    _RunUpdateSection 'WinGet source' {
        winget source update --name winget
        if ($LASTEXITCODE -ne 0) { throw "Source refresh exited with code $LASTEXITCODE" }
    }
    Write-Host ""
    _RunUpdateSection 'WinGet' { upp -all }

    # The remaining independent steps overlap with Store and font updates.
    # Each job dot-sources this profile (runspaces share no state) and runs
    # the step's silent compute half; when its section is reached the caller
    # prints the result with full colors, in the usual order. upfont stays
    # inline: its gsudo elevation prompt needs the real console. A job that
    # could not run or failed falls back to the inline call, which computes
    # and prints itself.
    $upfJob = $uprepJob = $upcJob = $null
    if (Get-Command Start-ThreadJob -ErrorAction SilentlyContinue)
    {
        $profPath = $PROFILE
        $upfJob   = try { Start-ThreadJob { . "$using:profPath" -ErrorAction SilentlyContinue; _UpfCompute } } catch { $null }
        $uprepJob = try { Start-ThreadJob { . "$using:profPath" -ErrorAction SilentlyContinue; _UrepCompute } } catch { $null }
        $upcJob   = try { Start-ThreadJob { . "$using:profPath" -ErrorAction SilentlyContinue; _UpcCompute } } catch { $null }
    }

    function _ReceiveSection($Job, [switch]$All)
    {
        # Waits for the job so a slow step is never double-run; a failed or
        # missing job yields $null and the caller falls back inline. -All keeps
        # every object a list-returning step emits, not just the first.
        if (-not $Job) { return $null }
        $r = $null
        try {
            $items = @(Receive-Job $Job -Wait -ErrorAction Stop)
            $r = if ($All) { ,$items } else { $items | Select-Object -First 1 }
        } catch { $r = $null }
        Remove-Job $Job -Force -ErrorAction SilentlyContinue
        return $r
    }

    _RunUpdateSection 'Betterfox' { upf -Precomputed (_ReceiveSection $upfJob) }
    _RunUpdateSection 'Microsoft Store' { ups }
    _RunUpdateSection 'Martian Mono' { upfont }
    _RunUpdateSection 'Cloned repos' { uprep -Precomputed (_ReceiveSection $uprepJob -All) }
    _RunUpdateSection 'Windows Config' { upc -Precomputed (_ReceiveSection $upcJob) }
    _RunUpdateSection 'NVIDIA driver' { _ShowSystemUpdate Nvidia -Apply }
    _RunUpdateSection 'Windows Update' { _ShowSystemUpdate Windows -Apply }

    if ($sectionFailures.Count) {
        Write-Host "`nFailed sections: $($sectionFailures -join ', ')" -ForegroundColor Red
    }
}

function ups
{
    Write-Host "`n>Store App Updates" -ForegroundColor Blue
    store updates --apply
    if ($LASTEXITCODE -ne 0) { throw "Store update exited with code $LASTEXITCODE" }
}

# Does the betterfox work silently and returns per-profile outcomes - upf
# prints them standalone, and upall's background job returns them so the
# caller can print with full colors.
function _UpfCompute
{
    $profiles = @(_GetBetterfoxProfiles)
    if ($profiles.Count -eq 0) { return @{ Status = 'none' } }

    $fox = _GetBetterfoxUserJs
    $content = $fox.Content
    $newHash = $fox.Hash

    $results = [System.Collections.Generic.List[pscustomobject]]::new()
    $current = 0
    foreach ($prof in $profiles)
    {
        $jsPath = Join-Path $prof.FullName "user.js"
        try
        {
            if (_TestBetterfoxCurrent $jsPath $newHash) { $current++; continue }
            _WriteBetterfoxFile $jsPath $content "$jsPath.windows-config.bak"
            $results.Add([pscustomobject]@{ Name = $prof.Name; Outcome = 'updated' })
        }
        catch
        {
            $results.Add([pscustomobject]@{ Name = $prof.Name; Outcome = 'failed'; Error = $_.Exception.Message })
        }
    }
    return @{ Status = 'ok'; Results = @($results); Current = $current; Offline = $fox.Offline }
}

function upf
{
    param([hashtable]$Precomputed)

    Write-Host "`n>Betterfox - Firefox user.js Update" -ForegroundColor Blue
    $r = if ($Precomputed) { $Precomputed } else { _UpfCompute }
    if ($r.Status -eq 'none')
    { Write-Host "No Firefox profiles found" -ForegroundColor Yellow; return }

    if ($r.Offline) { Write-Host "Betterfox unavailable. Using cached settings." -ForegroundColor Yellow }
    $failed = 0
    foreach ($res in @($r.Results))
    {
        if ($res.Outcome -eq 'updated')
        { Write-Host "Updated profile: $($res.Name)" -ForegroundColor Green }
        else
        { Write-Host "Failed profile: $($res.Name) $($res.Error)" -ForegroundColor Red; $failed++ }
    }

    if ($r.Current -gt 0) {
        if ($r.Offline) { Write-Host "$($r.Current) profile(s) match the cache" -ForegroundColor Yellow }
        else { Write-Host "$($r.Current) profile(s) already up to date" -ForegroundColor Green }
    }

    if ($failed) { throw "$failed profile(s) could not be updated" }
}

function upfont
{
    _RequireApplication gsudo
    Write-Host "`n>Martian Mono Nerd Font Update" -ForegroundColor Blue
    gsudo {
        param($configPath)
        $ErrorActionPreference = 'Stop'
        . "$configPath\helpers\font-install.ps1"
        $r = Install-MartianMonoFont -Update
        if (-not $r.Success) {
            Write-Host "Font update failed: $($r.Error)" -ForegroundColor Red
            exit 1
        }
        elseif ($r.UpToDate) {
            Write-Host "Font already up to date." -ForegroundColor Green
        }
        else {
            foreach ($name in $r.Installed)     { Write-Host "Installed: $name" -ForegroundColor Gray }
            foreach ($name in $r.Updated)       { Write-Host "Updated: $name" -ForegroundColor Gray }
            foreach ($name in $r.SkippedInUse)  { Write-Host "In use, skipped: $name" -ForegroundColor Yellow }
            if ($r.RebootCleanup.Count -gt 0)   { Write-Host "Old copies pending deletion at next reboot." -ForegroundColor Yellow }
            Write-Host "Font update complete." -ForegroundColor Green
            Write-Host "Restart terminal apps to pick up new font glyphs" -ForegroundColor Yellow
        }
    } -args $ConfigPath
    if ($LASTEXITCODE -ne 0) { throw "Font update exited with code $LASTEXITCODE" }
}

# Runs the config pull silently - upc prints it standalone, and upall's
# background job returns it so the caller can print with full colors.
function _UpcCompute
{
    _RequireApplication git
    $output = git -C $ConfigPath pull --rebase --autostash 2>&1
    return @{ Ok = ($LASTEXITCODE -eq 0); Output = @($output | ForEach-Object { "$_" }) }
}

function upc
{
    param([hashtable]$Precomputed)

    Write-Host "`n>Windows Config Update" -ForegroundColor Blue
    $r = if ($Precomputed) { $Precomputed } else { _UpcCompute }
    @($r.Output) | ForEach-Object { Write-Host "$_" }
    if (-not $r.Ok)
    { throw "Configuration pull failed" }
    Write-Host "`n'reload' to apply changes" -ForegroundColor Yellow
}

# Runs the parallel pulls silently and returns the per-repo results in
# repo-list order - uprep prints them standalone, and upall's background
# job returns them so the caller can print with full colors.
function _UrepCompute
{
    _RequireApplication git
    $repos    = @(Get-RepoList | ForEach-Object { Get-RepoEntry $_ })
    $orderIds = @{}
    for ($i = 0; $i -lt $repos.Count; $i++) { $orderIds[$repos[$i].Name] = $i }

    @($repos | ForEach-Object -Parallel {
        $repoPath = $_.Path
        $label    = $_.Name
        $display  = $_.DisplayPath

        if (-not (Test-Path $repoPath)) {
            [pscustomobject]@{ Kind = "missing"; Name = $label; Display = $display; Output = @() }; return
        }

        $output = @(git -C $repoPath pull --rebase --autostash 2>&1)
        if ($LASTEXITCODE -ne 0) {
            [pscustomobject]@{ Kind = "failed"; Name = $label; Display = $display; Output = $output }; return
        }

        if ($output -match "Already up to date") {
            [pscustomobject]@{ Kind = "current"; Name = $label; Display = $display; Output = @() }; return
        }

        [pscustomobject]@{ Kind = "updated"; Name = $label; Display = $display; Output = $output }
    } | Sort-Object { $orderIds[$_.Name] })
}

function uprep
{
    param([array]$Precomputed)

    Write-Host "`n>Repo Updates" -ForegroundColor Blue
    $repoResults = if ($Precomputed) { @($Precomputed) } else { _UrepCompute }

    $anyUpdated = $false
    $failed = $false
    foreach ($result in $repoResults)
    {
        switch ($result.Kind)
        {
            "missing" {
                Write-Host "$($result.Name) not found, skipping." -ForegroundColor Yellow
            }
            "failed" {
                Write-Host "$($result.Name) pull failed:" -ForegroundColor Red
                @($result.Output) | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
                $failed = $true
            }
            "updated" {
                Write-Host "$($result.Name) ($($result.Display))" -ForegroundColor Yellow
                @($result.Output) | ForEach-Object { Write-Host "  $_" -ForegroundColor Gray }
                $anyUpdated = $true
            }
        }
    }
    if ($failed) { throw "One or more repository pulls failed" }
    if (-not $anyUpdated) { Write-Host "Up to date" -ForegroundColor Green }
}

# ==============================================================================
# 9. INTERACTIVE TOOLS (FZF)
# ==============================================================================
function ff
{
    param(
        [Parameter(Position = 0)]
        [string]$Path = "C:\"
    )
    $search = (Resolve-Path $Path -ErrorAction SilentlyContinue).Path
    if (-not $search) { Write-Host "Path not found: $Path" -ForegroundColor Red; return }

    # ForEach-Object avoids the raw OS pipe that throws "pipe is being closed"
    # when fzf exits before fd finishes (PowerShell/PowerShell#20827).
    _RequireApplication fd,fzf
    $selection = fd . $search --hidden --color never --exclude "Windows" |
        ForEach-Object { $_ } |
        fzf --no-multi --layout=reverse --header "Searching: $search"

    if (-not $selection) { return }

    "`"$($selection.Trim())`"" | Set-Clipboard
    Write-Host "Copied path to clipboard" -ForegroundColor Green
}

function _GetHistoryCommands([string]$Path)
{
    # PSReadLine escapes each embedded newline with a trailing backtick.
    # Read the shared file so the picker also includes other sessions.
    $history = [Collections.Generic.List[string]]::new()
    $entry = [Text.StringBuilder]::new()
    foreach ($line in (Get-Content -LiteralPath $Path -ErrorAction Stop)) {
        if ($line.EndsWith('`')) {
            $null = $entry.Append($line, 0, $line.Length - 1).Append("`n")
            continue
        }
        $history.Add($entry.Append($line).ToString())
        $null = $entry.Clear()
    }
    $seen = [Collections.Generic.HashSet[string]]::new()
    for ($i = $history.Count - 1; $i -ge 0; $i--) {
        if ($history[$i] -and $seen.Add($history[$i])) { $history[$i] }
    }
}

function _SelectHistoryCommand([string]$Path)
{
    $history = @(_GetHistoryCommands $Path)
    if (-not $history.Count) { return }
    # Display one row per command, then restore the original text by index.
    $rows = for ($i = 0; $i -lt $history.Count; $i++) {
        "$i`t$($history[$i] -replace '\n', ' ↵ ')"
    }
    $selected = $rows | fzf --no-multi --reverse --height 40% --delimiter="`t" --with-nth=2..
    if ($selected -match '^(\d+)\t') { $history[[int]$Matches[1]] }
}

if (Get-Command Set-PSReadLineKeyHandler -ErrorAction Ignore) {
    Set-PSReadLineKeyHandler -Key "Ctrl+h" -ScriptBlock {
        $historyFile = (Get-PSReadLineOption).HistorySavePath
        if (-not (Test-Path -LiteralPath $historyFile)) { return }
        _RequireApplication fzf
        $selected = _SelectHistoryCommand $historyFile
        if ($null -eq $selected) { return }
        [Microsoft.PowerShell.PSConsoleReadLine]::DeleteLine()
        [Microsoft.PowerShell.PSConsoleReadLine]::Insert($selected)
    }
}

# ==============================================================================
# 10. NETWORK & UTILITIES
# ==============================================================================
function wpm
{
    & "$ConfigPath\tools\wpm.ps1" @args
}

function wgm
{
    & "$ConfigPath\tools\wgm.ps1" @args
}

function timer
{
    & "$ConfigPath\tools\timer.ps1" @args
}

function gitget
{
    & "$ConfigPath\tools\gitget.ps1" @args
}

function keepawake
{
    . "$ConfigPath\helpers\keep-awake.ps1"
    Write-Host "Keeping screen awake. Press Ctrl+C to cancel..." -ForegroundColor Gray
    try
    {
        _EnableKeepAwake
        while ($true)
        {
            Start-Sleep -Seconds 60
        }
    }
    finally
    {
        _DisableKeepAwake
        Write-Host "Keepawake cancelled." -ForegroundColor Yellow
    }
}

function _SetConservationMode([bool]$On)
{
    if (-not ([System.Management.Automation.PSTypeName]'LenovoEnergyDrv').Type)
    {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class LenovoEnergyDrv
{
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle device, uint code, ref uint inBuffer, uint inSize, out uint outBuffer, uint outSize, out uint returned, IntPtr overlapped);

    public static SafeFileHandle Open()
    {
        var h = CreateFileW(@"\\.\EnergyDrv", 0x3, 0x3, IntPtr.Zero, 3, 0x80, IntPtr.Zero);
        if (h.IsInvalid) throw new InvalidOperationException("EnergyDrv not available");
        return h;
    }

    public static uint Call(SafeFileHandle h, uint code, uint input)
    {
        uint output;
        uint returned;
        if (!DeviceIoControl(h, code, ref input, 4, out output, 4, out returned, IntPtr.Zero))
            throw new InvalidOperationException("EnergyDrv call failed");
        return output;
    }
}
"@
    }

    $ioctl = [Convert]::ToUInt32('831020F8', 16)
    $codes = if ($On) { 0x08, 0x03 } else { 0x05, 0x08 }
    $regValue = if ($On) { 'Storage' } else { 'Normal' }

    $handle = [LenovoEnergyDrv]::Open()
    try
    {
        foreach ($code in $codes) { [void][LenovoEnergyDrv]::Call($handle, $ioctl, [uint32]$code) }
        $raw = [LenovoEnergyDrv]::Call($handle, $ioctl, [uint32]0xFF)
    }
    finally { $handle.Dispose() }

    $key = 'HKCU:\Software\Lenovo\VantageService\AddinData\IdeaNotebookAddin'
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    Set-ItemProperty -Path $key -Name BatteryChargeMode -Value $regValue

    $isOn = ($raw -band 0x20) -ne 0
    if ($isOn -eq $On) { Write-Host "Conservation mode $(if ($On) { 'on' } else { 'off' })" -ForegroundColor Green }
    else { Write-Host "Conservation mode did not change" -ForegroundColor Red }
}

function cons-mode
{
    param([string]$State = 'on')

    if ($State -notin 'on', 'off') { Write-Host "Usage: cons-mode on|off" -ForegroundColor Yellow; return }
    _SetConservationMode ($State -eq 'on')
}

# ==============================================================================
# 11. THIRD PARTY TOOLS
# ==============================================================================
function _DownloadBraveProfileManager($Path)
{
    $url = 'https://raw.githubusercontent.com/jehan593/brave-profile-manager/main/brave-profile-manager.ps1'
    & "$env:SystemRoot\System32\curl.exe" --disable --fail --silent --show-error --max-time 60 --output $Path $url
    if ($LASTEXITCODE -ne 0 -or !(Get-Item -LiteralPath $Path -ErrorAction Ignore).Length) {
        throw 'Failed to download Brave Profile Manager.'
    }
}

function bpm
{
    $path = Join-Path ([IO.Path]::GetTempPath()) "brave-profile-manager-$([guid]::NewGuid()).ps1"
    try {
        _DownloadBraveProfileManager $path
        & "$PSHOME\pwsh.exe" -NoProfile -File $path @args
        if ($LASTEXITCODE -ne 0) { throw "Brave Profile Manager exited with code $LASTEXITCODE." }
    } finally { [IO.File]::Delete($path) }
}

function ctt
{
    Invoke-RestMethod https://christitus.com/win | Invoke-Expression
}

function massgrave
{
    Invoke-RestMethod https://get.activated.win | Invoke-Expression
}

