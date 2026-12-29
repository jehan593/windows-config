# ==============================================================================
# BETTERFOX USER.JS FETCH + HASH
# ==============================================================================
# Silent - pure functions over the repo's firefox data files. The upstream
# fetch is cached (ETag + body in the ps-cache dir): an unchanged upstream
# answers 304 instead of a full download, and a fetch failure falls back to
# the cached body so cup/upf keep working offline.
function _GetSha256([string]$Text)
{
    $sha = [System.Security.Cryptography.SHA256]::Create()
    [System.Convert]::ToHexString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text)))
}

# Only Firefox's numbered profile sections are user profiles. Ignore install
# defaults, background tasks and unregistered folders left behind on disk.
function _GetBetterfoxProfiles
{
    $root = Join-Path $env:APPDATA 'Mozilla\Firefox'
    $ini = Join-Path $root 'profiles.ini'
    if (![IO.File]::Exists($ini)) { return }
    $seen = @{}
    foreach ($section in [IO.File]::ReadAllText($ini) -split '(?m)(?=^\[)') {
        if ($section -notmatch '^\[Profile\d+\]\s' -or $section -notmatch '(?m)^Path=(.+)$') { continue }
        $path = $Matches[1].Trim()
        if (!$path -or $path -eq '.') { continue }
        if ($section -match '(?m)^IsRelative=1\s*$') {
            if ([IO.Path]::IsPathRooted($path) -or $path -match '(^|[\\/])\.\.([\\/]|$)') { continue }
            $path = [IO.Path]::GetFullPath($path, $root)
        } elseif ($section -notmatch '(?m)^IsRelative=0\s*$' -or ![IO.Path]::IsPathFullyQualified($path)) {
            continue
        }
        $dir = [IO.DirectoryInfo]::new([IO.Path]::TrimEndingDirectorySeparator($path))
        if (!$dir.Exists -or $seen[$dir.FullName]) { continue }
        $seen[$dir.FullName] = $true
        $dir
    }
}

# Reject error pages, incomplete downloads and malformed preferences. Never
# evaluate downloaded JavaScript. Upstream puts one preference on each line.
function _TestBetterfoxBody([string]$Text)
{
    if ($Text -notmatch '(?m)^\s*\*\s+Betterfox\s+\*' -or
        $Text -notmatch '(?m)^\s*\*\s+version:\s*\d+' -or
        $Text -notmatch 'END: BETTERFOX\s+\*+\s+\*+/\s*$') { return $false }

    $prefs = 0
    foreach ($line in ($Text -replace '(?s)/\*.*?\*/', '') -split '\n') {
        if ($line -match '^\s*(//|$)') { continue }
        if ($line -cnotmatch '^\s*user_pref\("[^"]+",\s*(true|false|-?\d+|"(?:[^"\\]|\\.)*")\);\s*(//.*)?$') { return $false }
        $prefs++
    }
    # A normal release has over 100 active entries, before local overrides.
    return $prefs -ge 50
}

# Stage beside the destination so a failed write never truncates the old file.
function _WriteBetterfoxFile([string]$Path, [string]$Content, [string]$Backup)
{
    $tmp = "$Path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, $Content)
        if (!$Backup) { [IO.File]::Move($tmp, $Path, $true) }
        elseif (![IO.File]::Exists($Path)) { [IO.File]::Move($tmp, $Path) }
        else {
            foreach ($file in $Path, $Backup) {
                $item = Get-Item -LiteralPath $file -Force -ErrorAction Ignore
                if ($item -and ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
                    throw "Expected a regular file at $file"
                }
            }
            [IO.File]::Replace($tmp, $Path, $Backup)
        }
    }
    finally { [IO.File]::Delete($tmp) }
}

function _TestBetterfoxCurrent([string]$Path, [string]$Hash)
{
    if (![IO.File]::Exists($Path)) { return $false }
    $text = ([IO.File]::ReadAllText($Path) -replace "`r`n", "`n").TrimEnd()
    return (_GetSha256 $text) -eq $Hash
}

# Shared by 'cup' (check) and 'upf' (apply) so both hash the same content.
function _GetBetterfoxUserJs
{
    $url           = "https://raw.githubusercontent.com/yokoffing/Betterfox/main/user.js"
    $removalsPath  = "$ConfigPath\data\firefox\user-removals.txt"
    $overridesPath = "$ConfigPath\data\firefox\overrides.txt"
    $cacheDir      = "$env:LOCALAPPDATA\windows-config-files\ps-cache"
    $bodyCache     = Join-Path $cacheDir "betterfox_user.js"
    $etagCache     = Join-Path $cacheDir "betterfox_etag.txt"

    $headers = @{}
    $cached = if ([IO.File]::Exists($bodyCache)) { [IO.File]::ReadAllText($bodyCache) }
    if (!(_TestBetterfoxBody $cached)) { $cached = $null }
    if ($cached -and [IO.File]::Exists($etagCache)) {
        $tag = [IO.File]::ReadAllText($etagCache).Trim()
        if ($tag) { $headers['If-None-Match'] = $tag }
    }

    $offline = $false
    $response = $null
    try {
        $response = Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing -ErrorAction Stop
    }
    catch
    {
        # A 304 validates the stored body. Other failures leave its freshness unknown.
        $offline = [int]$_.Exception.Response.StatusCode -ne 304
        if (!$cached) { throw }
        $raw = $cached
    }
    if ($null -ne $response) {
        $raw = $response.Content
        if (!(_TestBetterfoxBody $raw)) { throw 'Invalid or incomplete Betterfox download. Cache and profiles unchanged.' }
        try {
            $null = [IO.Directory]::CreateDirectory($cacheDir)
            [IO.File]::Delete($etagCache)
            _WriteBetterfoxFile $bodyCache $raw
            $etag = $response.Headers['ETag']
            if ($etag) { _WriteBetterfoxFile $etagCache ([string]$etag) }
        }
        catch { Write-Verbose "Betterfox cache refresh failed: $_" }
    }

    $lines = $raw -split "`n"

    $removals = Get-Content -LiteralPath $removalsPath -ErrorAction Stop | Where-Object { $_.Trim() -ne "" }
    foreach ($key in $removals)
    {
        $escaped = [regex]::Escape($key.Trim())
        $lines   = $lines | Where-Object { $_ -notmatch "user_pref\(`"$escaped`"" }
    }

    $content = $lines -join "`n"

    $overrides = [IO.File]::ReadAllText($overridesPath).Trim()
    if ($overrides)
    { $content = $content.TrimEnd() + "`n`n// overrides.txt`n" + $overrides + "`n" }

    $content = ($content -replace "`r`n", "`n").TrimEnd()
    return @{ Content = $content; Hash = _GetSha256 $content; Offline = $offline }
}
