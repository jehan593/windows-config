# ==============================================================================
# CONFIG MERGE (JSON / TOML)
# ==============================================================================
# Silent - merges only the keys listed in Get-MergeTargets into an existing
# config file, so the rest of the file (machine-local state, sibling keys) is
# kept. The original is saved to <file>.ai-bak once and restored by Restore-Settings.
# A file that did not exist before setup is left in place on restore.
# Key names and values were checked against the official docs/schemas.

function Get-MergeTargets
{
    return @(
        [pscustomobject]@{
            Name     = 'Codex'
            Path     = "$HOME\.codex\config.toml"
            Format   = 'toml'
            Settings = [ordered]@{
                'check_for_update_on_startup' = 'false'
                'analytics.enabled'           = 'false'
                'feedback.enabled'            = 'false'
            }
        }
        [pscustomobject]@{
            Name     = 'OpenCode'
            Path     = "$HOME\.config\opencode\opencode.jsonc"
            Format   = 'json'
            Settings = [ordered]@{
                'update' = 'disable'
                'share'  = 'disabled'
            }
        }
        [pscustomobject]@{
            Name     = 'Antigravity CLI'
            Path     = "$HOME\.gemini\antigravity-cli\settings.json"
            Format   = 'json'
            Settings = [ordered]@{
                'showTips'           = $false
                'showFeedbackSurvey' = $false
            }
        }
        [pscustomobject]@{
            Name     = 'Zed'
            Path     = "$HOME\AppData\Roaming\Zed\settings.json"
            Format   = 'json'
            Settings = [ordered]@{
                'telemetry' = [ordered]@{
                    'diagnostics' = $false
                    'metrics'     = $false
                }
            }
        }
    )
}

function _ValueMatches($Current, $Wanted)
{
    if ($Wanted -is [System.Collections.IDictionary])
    {
        if ($Current -isnot [System.Collections.IDictionary]) { return $false }
        foreach ($key in $Wanted.Keys)
        {
            if (-not (_ValueMatches $Current[$key] $Wanted[$key])) { return $false }
        }
        return $true
    }
    return ($null -ne $Current) -and ($Current -eq $Wanted)
}

# Nested objects are merged key by key, so sibling keys the user set stay put.
function _MergeValue($Current, $Wanted)
{
    if ($Wanted -is [System.Collections.IDictionary])
    {
        $target = if ($Current -is [System.Collections.IDictionary]) { $Current } else { @{} }
        foreach ($key in $Wanted.Keys)
        {
            $target[$key] = _MergeValue $target[$key] $Wanted[$key]
        }
        return $target
    }
    return $Wanted
}

function _BackupMergeFile([string]$Path)
{
    $backup = "$Path.ai-bak"
    if ((Test-Path $Path) -and -not (Test-Path $backup)) { Copy-Item $Path $backup }
}

function Set-JsonSettings([string]$Path, [System.Collections.IDictionary]$Settings)
{
    $result = [pscustomobject]@{ Path = $Path; Success = $false; Changed = $false; Error = $null }
    try
    {
        $data = @{}
        if (Test-Path $Path)
        {
            $text = Get-Content $Path -Raw
            if ($text.Trim())
            {
                if ($text -match '(?m)^\s*(//|/\*)')
                {
                    # Rewriting would drop comments. A commented file is only accepted
                    # when it already has every wanted value, otherwise it is left for hand edits.
                    $data = $text -replace '(?m)^\s*//.*$', '' -replace ',(\s*[}\]])', '$1' | ConvertFrom-Json -AsHashtable
                    $allMatch = $true
                    foreach ($key in $Settings.Keys)
                    {
                        if (-not (_ValueMatches $data[$key] $Settings[$key])) { $allMatch = $false }
                    }
                    $result.Success = $allMatch
                    if (-not $allMatch) { $result.Error = 'contains comments; edit by hand' }
                    return $result
                }
                $data = $text | ConvertFrom-Json -AsHashtable
            }
        }

        $changed = $false
        foreach ($key in $Settings.Keys)
        {
            if (-not (_ValueMatches $data[$key] $Settings[$key]))
            {
                $data[$key] = _MergeValue $data[$key] $Settings[$key]
                $changed = $true
            }
        }

        $result.Success = $true
        if (-not $changed) { return $result }

        _BackupMergeFile $Path
        $null = New-Item -ItemType Directory -Path (Split-Path $Path) -Force
        [System.IO.File]::WriteAllText($Path, (($data | ConvertTo-Json -Depth 20) + "`n"))
        $result.Changed = $true
    }
    catch
    {
        $result.Success = $false
        $result.Error = $_.Exception.Message
    }
    return $result
}

function _SetTomlKey([string[]]$Lines, [string]$Table, [string]$Key, [string]$Value)
{
    $assignment = "$Key = $Value"
    $list = [System.Collections.Generic.List[string]]::new([string[]]$Lines)

    $start = 0
    if ($Table)
    {
        $header = -1
        for ($i = 0; $i -lt $list.Count; $i++)
        {
            if ($list[$i].Trim() -eq "[$Table]") { $header = $i; break }
        }
        if ($header -lt 0)
        {
            if ($list.Count -gt 0 -and $list[-1].Trim()) { $list.Add('') }
            $list.Add("[$Table]")
            $list.Add($assignment)
            return , $list.ToArray()
        }
        $start = $header + 1
    }

    # A region runs from its header (or the file top) to the next table header.
    $end = $list.Count
    for ($i = $start; $i -lt $list.Count; $i++)
    {
        if ($list[$i].Trim().StartsWith('[')) { $end = $i; break }
    }

    for ($i = $start; $i -lt $end; $i++)
    {
        if ($list[$i] -match "^\s*$([regex]::Escape($Key))\s*=")
        {
            $list[$i] = $assignment
            return , $list.ToArray()
        }
    }

    $insertAt = $start
    for ($i = $start; $i -lt $end; $i++)
    {
        if ($list[$i].Trim()) { $insertAt = $i + 1 }
    }
    $list.Insert($insertAt, $assignment)
    return , $list.ToArray()
}

function Set-TomlSettings([string]$Path, [System.Collections.IDictionary]$Settings)
{
    $result = [pscustomobject]@{ Path = $Path; Success = $false; Changed = $false; Error = $null }
    try
    {
        $original = @()
        if (Test-Path $Path) { $original = @(Get-Content $Path) }
        $lines = $original

        foreach ($dotted in $Settings.Keys)
        {
            if ($dotted.Contains('.')) { $table, $key = $dotted.Split('.', 2) }
            else { $table, $key = '', $dotted }
            $lines = _SetTomlKey $lines $table $key $Settings[$dotted]
        }

        $result.Success = $true
        if (($lines -join "`n") -eq ($original -join "`n")) { return $result }

        _BackupMergeFile $Path
        $null = New-Item -ItemType Directory -Path (Split-Path $Path) -Force
        [System.IO.File]::WriteAllText($Path, (($lines -join "`n") + "`n"))
        $result.Changed = $true
    }
    catch
    {
        $result.Success = $false
        $result.Error = $_.Exception.Message
    }
    return $result
}

function Set-Settings
{
    foreach ($target in Get-MergeTargets)
    {
        $r = if ($target.Format -eq 'toml') { Set-TomlSettings $target.Path $target.Settings }
             else { Set-JsonSettings $target.Path $target.Settings }
        $r | Add-Member -NotePropertyName Name -NotePropertyValue $target.Name -PassThru
    }
}

function Restore-Settings
{
    foreach ($target in Get-MergeTargets)
    {
        $result = [pscustomobject]@{ Name = $target.Name; Path = $target.Path; Restored = $false; Error = $null }
        $backup = "$($target.Path).ai-bak"
        try
        {
            if (Test-Path $backup)
            {
                Move-Item -Path $backup -Destination $target.Path -Force
                $result.Restored = $true
            }
        }
        catch
        {
            $result.Error = $_.Exception.Message
        }
        $result
    }
}
