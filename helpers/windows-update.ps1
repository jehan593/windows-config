# Windows PowerShell 5.1 supplies the WinRT projection for the Update Orchestrator.
param([switch]$Apply)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:PSModulePath = "$PSHOME\Modules"

function Test-WindowsUpdatePaused {
    $root = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate'
    $policy = if (Test-Path "$root\UpdatePolicy\Settings") { Get-ItemProperty "$root\UpdatePolicy\Settings" }
    if ($policy.PausedFeatureStatus -eq 1 -or $policy.PausedQualityStatus -eq 1) { return $true }
    $ux = if (Test-Path "$root\UX\Settings") { Get-ItemProperty "$root\UX\Settings" }
    foreach ($until in $ux.PauseUpdatesExpiryTime, $ux.PauseQualityUpdatesEndTime, $ux.PauseFeatureUpdatesEndTime) {
        if ($until -and [datetimeoffset]$until -gt [datetimeoffset]::Now) { return $true }
    }
    return $false
}

function Get-WindowsUpdateBlock {
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
        return 'Restart pending'
    }
    if (Get-Process NVCleanstall -ErrorAction SilentlyContinue) { return 'NVCleanstall is open' }
}

function Get-WindowsUpdateActionButton {
    $settings = Get-Process SystemSettings -ErrorAction SilentlyContinue | Where-Object {
        $_.SessionId -eq [Diagnostics.Process]::GetCurrentProcess().SessionId -and
        $_.Path -eq "$env:windir\ImmersiveControlPanel\SystemSettings.exe"
    }
    if (!$settings) { return }
    $root = [Windows.Automation.AutomationElement]::RootElement
    $condition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::AutomationIdProperty, 'SystemSettings_MusUpdate_UpdateActionButton3_Button')
    # Settings can be hosted in a separate ApplicationFrameHost window.
    foreach ($window in $root.FindAll([Windows.Automation.TreeScope]::Children, [Windows.Automation.Condition]::TrueCondition)) {
        if ($window.Current.ProcessId -notin $settings.Id -and $window.Current.ClassName -ne 'ApplicationFrameWindow') { continue }
        $button = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
        if ($button -and $button.Current.ProcessId -in $settings.Id) { return $button }
    }
}

function Resume-WindowsUpdate {
    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
    Start-Process 'ms-settings:windowsupdate'
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Milliseconds 500
        try {
            $button = Get-WindowsUpdateActionButton
            if (!$button -or !$button.Current.IsEnabled -or $button.Current.IsOffscreen) { continue }
            # The same control can also offer a restart. Never invoke it by ID alone.
            if ($button.Current.Name -ne 'Resume updates') { continue }
            $action = $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern)
            if (!(Test-WindowsUpdatePaused)) { return }
            if ($button.Current.Name -ne 'Resume updates') { continue }
        } catch [Windows.Automation.ElementNotAvailableException] {
            # The page is still loading.
            continue
        }
        $action.Invoke()
        return
    }
    throw 'Could not identify the enabled Resume updates button. Resume updates manually in Settings > Windows Update.'
}

function Get-WindowsUpdateManager([switch]$Apply) {
    # Check the installed WinRT contract, independent of the reported OS build.
    $type = 'Windows.Management.Update.WindowsUpdateManager,Windows.Management.Update,ContentType=WindowsRuntime' -as [type]
    if (!$type -or !$type.GetConstructor([type[]]@([string],[string[]])) -or !$type.GetProperty('ProviderIds')) { return }
    if ($Apply) {
        if (!$type.GetMethod('StartScan',[type[]]@([bool])) -or !$type.GetProperty('LastSuccessfulScanTimestamp')) { return }
    } else {
        $mode = 'Windows.Management.Update.WindowsUpdateManagerScanMode,Windows.Management.Update,ContentType=WindowsRuntime' -as [type]
        if (!$mode -or !$type.GetMethod('PerformScan',[type[]]@($mode)) -or [int]$mode::WhatIf -ne 100) { return }
    }
    $manager = $type::new('windows-config', [string[]]@('WuProvider'))
    if (($manager.ProviderIds -join ',') -eq 'WuProvider') { return $manager }
}

function Get-WindowsUpdateScan($Manager) {
    $mode = [Windows.Management.Update.WindowsUpdateManagerScanMode,Windows.Management.Update,ContentType=WindowsRuntime]::WhatIf
    return $Manager.PerformScan($mode)
}

function Invoke-WindowsUpdate($Manager, [switch]$Apply) {
    if (!$Manager) {
        return @{ Unavailable=$true; Text='Windows Update API unavailable. Use Settings > Windows Update.'; Color='Gray' }
    }
    if ($Apply -and $Manager.IsScanning) { return @{ Text='Windows is already scanning'; Color='Yellow' } }
    if ($Apply) {
        $block = Get-WindowsUpdateBlock
        if ($block) { return @{ Text="$block. Skipped Windows Update."; Color='Yellow' } }
        $before = $Manager.LastSuccessfulScanTimestamp
        $paused = Test-WindowsUpdatePaused
        # Resume updates starts its own scan. Leave automatic updates enabled.
        if ($paused) { Resume-WindowsUpdate }
        else { $Manager.StartScan($true) }
        for ($i = 0; $i -lt 60; $i++) {
            Start-Sleep -Milliseconds 1000
            if ($paused -and (Test-WindowsUpdatePaused)) { continue }
            if ($Manager.LastSuccessfulScanTimestamp -gt $before) {
                $prefix = if ($paused) { 'Updates resumed. ' }
                return @{ Text="${prefix}Scan completed. Check Settings > Windows Update for installation and restart status."; Color='Gray' }
            }
        }
        if ($paused -and (Test-WindowsUpdatePaused)) { throw 'Windows Update is still paused. Check Settings > Windows Update.' }
        throw 'Scan requested but completion unconfirmed. Check Settings > Windows Update.'
    }

    $result = Get-WindowsUpdateScan $Manager
    if (!$result.Succeeded -or $null -eq $result.Updates) {
        throw "Windows scan failed (code $($result.ResultCode), error $($result.ExtendedError))"
    }
    $lines = foreach ($update in $result.Updates) {
        if (!$update.Title) { throw 'Windows returned an unnamed update' }
        $category = [string]$update.UpdateCategory
        if ($update.IsSeeker) { $category += ', seeker' }
        "[$category] $($update.Title)"
    }
    $block = if (Test-WindowsUpdatePaused) { 'Updates paused in Settings' } else { Get-WindowsUpdateBlock }
    $color = if ($block -or $lines) { 'Yellow' } else { 'Green' }
    if (!$lines) { $lines = 'No updates found by this scan' }
    if ($block) { $lines = @($block) + @($lines) }
    return @{ Text=($lines -join [Environment]::NewLine); Color=$color }
}

try {
    $manager = Get-WindowsUpdateManager -Apply:$Apply
    Invoke-WindowsUpdate $manager -Apply:$Apply | ConvertTo-Json -Compress
} catch {
    @{ Error=$_.Exception.Message } | ConvertTo-Json -Compress
    exit 1
}
