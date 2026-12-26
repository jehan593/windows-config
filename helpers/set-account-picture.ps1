param([Parameter(Mandatory)][string]$Folder)

$ErrorActionPreference = 'Stop'
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$key = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AccountPicture\Users\$sid"
$current = (Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue).Image96
$dest = Join-Path $env:ProgramData "windows-config\AccountPictures\$sid"
$pictures = @(Get-ChildItem -LiteralPath $Folder -Filter '*.bmp' -File)
if (!$pictures.Count) { throw "No account pictures in $Folder" }
if ($pictures.Count -gt 1) {
    $pictures = $pictures | Where-Object { "$dest\$($_.BaseName)-96.jpg" -ne $current }
}
$picture = $pictures | Get-Random
$prefix = Join-Path $dest $picture.BaseName
$sizes = 32, 40, 48, 64, 96, 192, 208, 240, 424, 448, 1080

Add-Type -AssemblyName System.Drawing
New-Item -ItemType Directory -Path $dest -Force | Out-Null
$source = [Drawing.Image]::FromFile($picture.FullName)
try {
    foreach ($size in $sizes) {
        $bitmap = [Drawing.Bitmap]::new($source, $size, $size)
        try { $bitmap.Save("$prefix-$size.jpg", [Drawing.Imaging.ImageFormat]::Jpeg) }
        finally { $bitmap.Dispose() }
    }
}
finally { $source.Dispose() }

# Existing account picture keys can be writable only by SYSTEM.
$gsudo = Join-Path $env:ProgramFiles 'gsudo\Current\gsudo.exe'
if (-not (Test-Path -LiteralPath $gsudo)) { $gsudo = 'gsudo' }
& $gsudo --system --loglevel Warning {
    param($key, $prefix, $sizes)
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    foreach ($size in $sizes.Split(',')) {
        New-ItemProperty -Path $key -Name "Image$size" -PropertyType String -Value "$prefix-$size.jpg" -Force | Out-Null
    }
} -args ($key, $prefix, ($sizes -join ','))
if ($LASTEXITCODE -ne 0 -or (Get-ItemPropertyValue $key Image96) -ne "$prefix-96.jpg") {
    throw 'Windows did not register the new account picture.'
}
$picture.Name
