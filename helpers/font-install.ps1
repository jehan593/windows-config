# Silent install and version check shared by setup, cup and upfont.
function Get-FontRegistryName
{
    param([Parameter(Mandatory)][string]$FontName)

    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($FontName)
    $type     = if ($FontName -like "*.otf") { "OpenType" } else { "TrueType" }
    return "$baseName ($type)"
}

function Get-MartianMonoFiles {
    foreach ($variant in '', 'Mono', 'Propo') {
        foreach ($style in 'Regular','Medium','Bold','CondensedRegular','CondensedMedium','CondensedBold') {
            "MartianMonoNerdFont$variant-$style.ttf"
        }
    }
}

function Test-MartianMonoInstallation($Directory, $RegistryPath) {
    $registered = Get-ItemProperty -LiteralPath $RegistryPath -ErrorAction SilentlyContinue
    foreach ($name in Get-MartianMonoFiles) {
        if (!(Test-Path -LiteralPath (Join-Path $Directory $name) -PathType Leaf) -or
            $registered.(Get-FontRegistryName $name) -ne $name) { return $false }
    }
    return $true
}

# A running application can lock a font against overwrite but still allow
# renaming it. Keep the old copy until its replacement is in place.
function Update-LockedFont($Source, $Path, $Result) {
    $old = "$Path.old"
    try {
        Move-Item -LiteralPath $Path -Destination $old -Force -ErrorAction Stop
        Copy-Item -LiteralPath $Source.FullName -Destination $Path -Force -ErrorAction Stop
    } catch {
        if ((Test-Path -LiteralPath $old) -and !(Test-Path -LiteralPath $Path)) {
            Move-Item -LiteralPath $old -Destination $Path -Force -ErrorAction SilentlyContinue
        }
        $Result.SkippedInUse += $Source.Name
        return
    }
    $Result.Updated += $Source.Name
    try { Remove-Item -LiteralPath $old -Force -ErrorAction Stop }
    catch {
        if (!('Win32.FontUtil' -as [type])) {
            Add-Type -Namespace Win32 -Name FontUtil -ErrorAction Stop -MemberDefinition '
                [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
                public static extern bool MoveFileEx(string source, string target, int flags);'
        }
        # MOVEFILE_DELAY_UNTIL_REBOOT with a null target schedules deletion.
        if ([Win32.FontUtil]::MoveFileEx($old, [NullString]::Value, 4)) {
            $Result.RebootCleanup += "$($Source.Name).old"
        }
    }
}

function Install-MartianMonoFont
{
    # -Update overwrites existing font files; without it they're untouched.
    # -CheckOnly verifies the release tag, files and registrations without downloading.
    param(
        [switch]$Update,
        [switch]$CheckOnly
    )

    $result = [pscustomobject]@{
        Success       = $true
        UpToDate      = $false
        Error         = $null
        Installed     = @()
        Updated       = @()
        Registered    = @()
        SkippedInUse  = @()
        RebootCleanup = @()
    }

    $stage = $null
    try {
        $versionFile    = "$env:LOCALAPPDATA\windows-config-files\martianmono.version"
        $fontsRegPath   = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"
        $windowsFontDir = "$env:WINDIR\Fonts"
        # Follow the public release redirect without consuming GitGet's GitHub API quota.
        $response = Invoke-WebRequest -Method Head -Uri 'https://github.com/ryanoasis/nerd-fonts/releases/latest' -ErrorAction Stop
        if ($response.BaseResponse.RequestMessage.RequestUri.AbsoluteUri -notmatch '^https://github\.com/ryanoasis/nerd-fonts/releases/tag/(v[0-9]+(?:\.[0-9]+)*)$') {
            throw 'Could not resolve latest nerd-fonts release'
        }
        $latestTag = $Matches[1]
        if ((Test-Path -LiteralPath $versionFile) -and
            ([string](Get-Content -LiteralPath $versionFile -Raw -ErrorAction Stop)).Trim() -eq $latestTag -and
            (Test-MartianMonoInstallation $windowsFontDir $fontsRegPath)) {
            $result.UpToDate = $true
            return $result
        }
        if ($CheckOnly) { return $result }

        $fontZipUrl = "https://github.com/ryanoasis/nerd-fonts/releases/download/$latestTag/MartianMono.zip"
        $stage = [IO.Directory]::CreateTempSubdirectory('MartianMono-').FullName
        $fontTempDir = Join-Path $stage 'fonts'
        $fontZipPath = Join-Path $stage 'MartianMono.zip'

        Invoke-WebRequest -Uri $fontZipUrl -OutFile $fontZipPath -UseBasicParsing -ErrorAction Stop
        Expand-Archive -Path $fontZipPath -DestinationPath $fontTempDir -Force -ErrorAction Stop

        $fontFiles = @(Get-ChildItem -LiteralPath $fontTempDir -File -Recurse -ErrorAction Stop |
            Where-Object Name -match '^MartianMono.*\.(ttf|otf)$')
        foreach ($expected in Get-MartianMonoFiles) {
            if ($expected -notin $fontFiles.Name) { throw "Missing $expected in font archive" }
        }

        # Get-ItemPropertyValue throws for an absent value even with SilentlyContinue.
        # Read the key once so a fresh install can register missing fonts.
        $registered = Get-ItemProperty -LiteralPath $fontsRegPath -ErrorAction Stop
        foreach ($font in $fontFiles) {
            $destPath  = Join-Path $windowsFontDir $font.Name
            if ($Update) { Remove-Item -LiteralPath "$destPath.old" -Force -ErrorAction SilentlyContinue }

            if (!(Test-Path -LiteralPath $destPath)) {
                Copy-Item -LiteralPath $font.FullName -Destination $destPath -Force -ErrorAction Stop
                $result.Installed += $font.Name
            }
            elseif ((Get-FileHash -LiteralPath $destPath -ErrorAction Stop).Hash -ne
                    (Get-FileHash -LiteralPath $font.FullName -ErrorAction Stop).Hash) {
                if (!$Update) { throw "Existing $($font.Name) differs. Run with -Update." }
                try {
                    Copy-Item -LiteralPath $font.FullName -Destination $destPath -Force -ErrorAction Stop
                    $result.Updated += $font.Name
                } catch [IO.IOException] {
                    Update-LockedFont $font $destPath $result
                }
            }

            $regName  = Get-FontRegistryName $font.Name

            if ($registered.$regName -ne $font.Name) {
                New-ItemProperty -Path $fontsRegPath -Name $regName -Value $font.Name -PropertyType String -Force -ErrorAction Stop | Out-Null
                $result.Registered += $font.Name
            }
        }

        if ($result.SkippedInUse.Count) { throw "Fonts still in use: $($result.SkippedInUse -join ', ')" }
        if (!(Test-MartianMonoInstallation $windowsFontDir $fontsRegPath)) { throw 'Incomplete font installation' }
        $null = [IO.Directory]::CreateDirectory((Split-Path $versionFile))
        $pending = "$versionFile.$([guid]::NewGuid()).tmp"
        try {
            [IO.File]::WriteAllText($pending, $latestTag)
            [IO.File]::Move($pending, $versionFile, $true)
        }
        finally { [IO.File]::Delete($pending) }

        return $result
    }
    catch {
        $result.Success = $false
        $result.Error   = $_.Exception.Message
        return $result
    }
    finally {
        if ($stage -and (Split-Path $stage -Parent) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
            (Split-Path $stage -Leaf) -like 'MartianMono-*') {
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
