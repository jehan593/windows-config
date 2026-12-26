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

# Block catalog contents only. Leave permission changes and deletion available for reset.
$folder = "$env:LOCALAPPDATA\Packages\Microsoft.WindowsStore_8wekyb3d8bbwe\LocalState"
if (-not (Test-Path -LiteralPath $folder)) { return }

$everyone = [System.Security.Principal.SecurityIdentifier]::new('S-1-1-0')
$rule = [System.Security.AccessControl.FileSystemAccessRule]::new($everyone, 'ReadData, WriteData', 'Deny')
$state = "$env:LOCALAPPDATA\windows-config\StoreSearch"
foreach ($file in Get-ChildItem -LiteralPath $folder -File -Force -Attributes !ReparsePoint) {
    if ($file.Name -notlike 'store*.db') { continue }
    try {
        $marker = Join-Path $state "$($file.Name).$($file.CreationTimeUtc.Ticks)"
        $acl = $file.GetAccessControl()
        if ($Reset) {
            if (-not (Test-Path -LiteralPath $marker)) { continue }
            $acl.RemoveAccessRuleSpecific($rule)
            $file.SetAccessControl($acl)
            Remove-Item -LiteralPath $marker
        } else {
            # Avoid merging our rule with an existing deny rule that belongs to someone else.
            $explicit = $acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])
            if ($explicit | Where-Object { $_.IdentityReference -eq $everyone -and $_.AccessControlType -eq 'Deny' }) { continue }
            New-Item -ItemType File -Path $marker -Force | Out-Null
            $acl.AddAccessRule($rule)
            $file.SetAccessControl($acl)
        }
    } catch {
        Write-Warning "Failed to configure Store search database $($file.Name): $_"
    }
}
