# Keep each backup separate so a retry cannot overwrite the last good copy.
function Backup-Configs {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$BackupDir
    )

    try {
        $source = Get-Item -LiteralPath $SourcePath -Force -ErrorAction Stop
        if ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link: $SourcePath" }
        $files = if ($source.PSIsContainer) {
            Get-ChildItem -LiteralPath $source.FullName -Recurse -Force -ErrorAction Stop | ForEach-Object {
                if ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link: $($_.FullName)" }
                if (-not $_.PSIsContainer) { $_ }
            }
        } else { $source }
        if (-not $files) { return $true }

        $snapshot = Join-Path $BackupDir ("{0:yyyyMMdd-HHmmss}-{1}" -f (Get-Date), [guid]::NewGuid().ToString('N').Substring(0,8))
        foreach ($file in $files) {
            $relative = if ($source.PSIsContainer) { [IO.Path]::GetRelativePath($source.FullName, $file.FullName) } else { $file.Name }
            $dest = Join-Path $snapshot $relative
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest)) | Out-Null
            [IO.File]::Copy($file.FullName, $dest)
            $original = Get-FileHash -LiteralPath $file.FullName -ErrorAction Stop
            $copy = Get-FileHash -LiteralPath $dest -ErrorAction Stop
            if (-not $original.Hash -or $original.Hash -ne $copy.Hash) { throw "Verification failed: $relative" }
        }
        Write-Host "Backup verified: $snapshot" -ForegroundColor Green
        return $true
    } catch {
        Write-Warning "Backup failed for '$SourcePath': $($_.Exception.Message)"
        return $false
    }
}
