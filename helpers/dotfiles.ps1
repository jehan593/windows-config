function Test-DotfileLink {
    param($Item, [string]$Target)

    # Resolve only the immediate target. A different link chain is not ours.
    return $Item.LinkType -eq 'SymbolicLink' -and -not $Item.PSIsContainer -and
        $Item.ResolveLinkTarget($false).FullName -eq [IO.Path]::GetFullPath($Target)
}

function Set-Symlink {
    param([string]$Path, [string]$Target)

    $backup = "$Path.bak"
    $moved = $false
    try {
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
        $existing = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        if (Test-DotfileLink $existing $Target) {
            Write-Host "Already linked: $Path" -ForegroundColor Green
            return 'Current'
        }
        if ($existing -and ($existing.PSIsContainer -or $existing.LinkType -or
            ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            Write-Warning "Leaving unrelated link or directory in place: $Path"
            return 'Skipped'
        }
        if (Get-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue) {
            Write-Warning "Skipping '$Path' to preserve existing backup '$backup'."
            return 'Skipped'
        }
        if ($existing) {
            [IO.File]::Move($Path, $backup)
            $moved = $true
        }
        New-Item -ItemType SymbolicLink -Path $Path -Value $Target -ErrorAction Stop | Out-Null
        Write-Host "Linked: $Path -> $Target" -ForegroundColor Green
        return 'Succeeded'
    } catch {
        Write-Warning "Failed to link '$Path': $_"
        if ($moved) {
            try { [IO.File]::Move($backup, $Path) }
            catch { Write-Warning "Original saved at '$backup'. Could not restore it: $_" }
        }
        return 'Failed'
    }
}

function Remove-Symlink {
    param([string]$Path, [string]$Target)

    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        if (-not (Test-DotfileLink $item $Target)) {
            Write-Host "Skipping unmanaged path: $Path" -ForegroundColor Gray
            return
        }
        $backup = Get-Item -LiteralPath "$Path.bak" -Force -ErrorAction SilentlyContinue
        if ($backup -and ($backup.PSIsContainer -or $backup.LinkType -or
            ($backup.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            Write-Warning "Leaving '$Path' in place because '$Path.bak' is not a regular file."
            return
        }
        [IO.File]::Delete($Path)
        Write-Host "Unlinked: $Path" -ForegroundColor Green
        if ($backup) {
            [IO.File]::Move($backup.FullName, $Path)
            Write-Host "Restored original: $Path" -ForegroundColor Green
        }
    } catch {
        Write-Warning "Failed to reset '$Path': $_"
    }
}
