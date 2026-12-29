param([switch]$Reset)

$ErrorActionPreference = 'Stop'
if (-not (Get-AppxPackage Microsoft.WindowsStore)) { exit 3 }

function Set-StorePreference($Values, [string]$Name) {
    # Windows PowerShell cannot write the WinRT indexer directly.
    $dictionary = [System.Collections.Generic.IDictionary[string,object]]
    if ($Reset) {
        [void]$dictionary.GetMethod('Remove').Invoke($Values, @($Name))
    } else {
        $dictionary.GetProperty('Item').SetValue($Values, $false, @($Name))
    }
}

try {
    $data = [Windows.Management.Core.ApplicationDataManager, Windows.Management.Core, ContentType=WindowsRuntime]::CreateForPackageFamily('Microsoft.WindowsStore_8wekyb3d8bbwe')
    $settings = $data.LocalSettings
    Set-StorePreference $settings.Values 'UpdateAppsAutomatically'
    Set-StorePreference $settings.Values 'VideoAutoplay'
    $persistent = $settings.Containers['PersistentSettings']
    if (-not $Reset -and $null -eq $persistent) {
        $persistent = $settings.CreateContainer('PersistentSettings', 'Always')
    }
    if ($null -ne $persistent) {
        Set-StorePreference $persistent.Values 'PersonalizationEnabled'
    }
} catch {
    Write-Warning "Failed to configure Microsoft Store: $_"
    exit 1
}
