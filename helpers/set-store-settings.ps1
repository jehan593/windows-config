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
    if ($Reset) {
        # Windows PowerShell's indexer can return null for an existing WinRT container.
        # TryGetValue returns the container through its second (out) argument.
        $containers = [Collections.Generic.IReadOnlyDictionary[string,Windows.Storage.ApplicationDataContainer]]
        $lookup = @('PersistentSettings', $null)
        if (!$containers.GetMethod('TryGetValue').Invoke($settings.Containers, $lookup)) { return }
        $persistent = $lookup[1]
    } else {
        $persistent = $settings.CreateContainer('PersistentSettings', 'Always')
    }
    Set-StorePreference $persistent.Values 'PersonalizationEnabled'
} catch {
    Write-Warning "Failed to configure Microsoft Store: $_"
    exit 1
}
