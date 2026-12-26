param([switch]$Reset)

$ErrorActionPreference = 'Stop'
if (-not (Get-AppxPackage Microsoft.WindowsStore)) { return }

try {
    $data = [Windows.Management.Core.ApplicationDataManager, Windows.Management.Core, ContentType=WindowsRuntime]::CreateForPackageFamily('Microsoft.WindowsStore_8wekyb3d8bbwe')
    $settings = $data.LocalSettings
    if ($Reset) {
        [void]$settings.Values.Remove('UpdateAppsAutomatically')
        [void]$settings.Values.Remove('VideoAutoplay')
        $persistent = $settings.Containers['PersistentSettings']
        if ($persistent) { [void]$persistent.Values.Remove('PersonalizationEnabled') }
    } else {
        $settings.Values['UpdateAppsAutomatically'] = $false
        $settings.Values['VideoAutoplay'] = $false
        $persistent = $settings.CreateContainer('PersistentSettings', 'Always')
        $persistent.Values['PersonalizationEnabled'] = $false
    }
} catch {
    Write-Warning "Failed to configure Microsoft Store: $_"
}
