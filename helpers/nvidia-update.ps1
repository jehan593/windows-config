# Read NVCleanstall's first page. Never drive the installer or accept a reboot.
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][long]$DeadlineTicks, [switch]$Apply)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
# gsudo inherits the caller's PowerShell 7 modules. Only load 5.1 inbox modules.
$env:PSModulePath = "$PSHOME\Modules"

function Get-DriverRecommendation($Fields) {
    if (!$Fields.DeviceName -or $Fields.CurrentDriverVersion -notmatch '^\d{3}\.\d{2}$' -or
        $Fields.BestDriver -notmatch '^(\d{3}\.\d{2})(?:-|$)') { return }
    $best = $Matches[1]
    $current = $Fields.CurrentDriverVersion
    $name = $Fields.DeviceName -replace ' \([0-9A-F]{4}\)$',''
    if ([version]$best -gt [version]$current) {
        return @{ Text="$name [$current -> $best]"; Color='Yellow'; Newer=$true }
    }
    if ($best -eq $current) { return @{ Text="$name [$current]  Up to date"; Color='Green' } }
    return @{ Text="$name [$current]  Newer than the recommended $best"; Color='Gray' }
}

function Close-NVCleanstall($Process, $Window, $Failure) {
    if ($Process.HasExited) { return }
    try {
        $pattern = $null
        if ($Window -and $Window.TryGetCurrentPattern([Windows.Automation.WindowPattern]::Pattern,[ref]$pattern)) {
            $pattern.Close()
        } else {
            [void]$Process.CloseMainWindow()
        }
        if ($Process.WaitForExit(5000)) { return }
    } catch {
        if ($Process.HasExited) { return }
        $Failure = "$Failure $($_.Exception.Message)".Trim()
    }
    throw "$Failure Close NVCleanstall manually to resume Windows driver updates.".Trim()
}

function Assert-NvidiaHelperActive([long]$DeadlineTicks) {
    if ([datetime]::UtcNow.Ticks -ge $DeadlineTicks) { throw 'NVCleanstall helper timed out.' }
}

function Invoke-NvidiaUpdate([string]$Exe, [long]$DeadlineTicks, [switch]$Apply) {
    # Recheck the selected file inside the elevated process before launching it.
    if ($Exe -notmatch '^[A-Z]:\\' -or [IO.Path]::GetFileName($Exe) -ne 'NVCleanstall.exe') {
        throw 'Invalid NVCleanstall path'
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $exe
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(?:^|, )CN=TechPowerUp LLC(?:,|$)' -or
        (Get-Item -LiteralPath $exe).VersionInfo.OriginalFilename -ne 'NVCleanstall.exe') {
        throw 'Cannot verify the NVCleanstall publisher'
    }
    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
    if (Get-Process NVCleanstall -ErrorAction SilentlyContinue) {
        return @{ Text='NVCleanstall is already open. Check its first page.'; Color='Yellow' }
    }
    $handoff = $false
    $failure = $null
    $window = $null
    Assert-NvidiaHelperActive $DeadlineTicks
    $process = Start-Process -FilePath $exe -WindowStyle Hidden -PassThru
    try {
        $condition = New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty,$process.Id)
        # Wait for the recommendation until the caller's overall deadline.
        while ($true) {
            Start-Sleep -Milliseconds 500
            Assert-NvidiaHelperActive $DeadlineTicks
            if ($process.HasExited) { throw 'NVCleanstall exited before detecting the driver' }
            $window = [Windows.Automation.AutomationElement]::RootElement.FindFirst([Windows.Automation.TreeScope]::Children,$condition)
            if (!$window) { continue }
            $fields = @{}
            foreach ($element in $window.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)) {
                $control = $element.Current
                if ($control.AutomationId -in 'DeviceName','CurrentDriverVersion','BestDriver') {
                    $fields[$control.AutomationId] = $control.Name
                }
            }
            $result = Get-DriverRecommendation $fields
            if (!$result) { continue }
            Assert-NvidiaHelperActive $DeadlineTicks
            if ($result.Newer -and $Apply) {
                Add-Type -Namespace WindowsConfig -Name Window -MemberDefinition '
                    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr handle, int command);'
                $handle = [IntPtr]$window.Current.NativeWindowHandle
                if ($handle -eq [IntPtr]::Zero) { throw 'Cannot show the NVCleanstall window' }
                [void][WindowsConfig.Window]::ShowWindow($handle, 9)
                $handoff = $true
                $result.Text += '  Continue in NVCleanstall. Review reboot options before installing.'
            } elseif ($result.Newer) { $result.Text += '  Run upnv' }
            break
        }
    } catch {
        $failure = $_.Exception.Message
        throw
    } finally {
        try {
            if (!$handoff) { Close-NVCleanstall $process $window $failure }
        } finally { $process.Dispose() }
    }
    return $result
}

try {
    Invoke-NvidiaUpdate -Exe $Exe -DeadlineTicks $DeadlineTicks -Apply:$Apply | ConvertTo-Json -Compress
} catch {
    @{ Error=$_.Exception.Message } | ConvertTo-Json -Compress
    exit 1
}
