param([Parameter(Mandatory)][string]$Folder)

$ErrorActionPreference = 'Stop'
$image = Get-ChildItem -LiteralPath $Folder -File |
    Where-Object { $_.Extension -in '.png', '.jpg', '.jpeg' } |
    Select-Object -First 1
if (-not $image) { throw "No lock screen picture in $Folder" }

Add-Type -AssemblyName System.Runtime.WindowsRuntime
$file = $image.OpenRead()
try {
    $stream = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($file)
    $action = [Windows.System.UserProfile.LockScreen,Windows.System.UserProfile,ContentType=WindowsRuntime]::SetImageStreamAsync($stream)
    [System.WindowsRuntimeSystemExtensions]::AsTask($action).GetAwaiter().GetResult()
}
finally {
    $file.Dispose()
}
