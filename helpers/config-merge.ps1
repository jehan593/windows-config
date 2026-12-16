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
                'tui.theme'                   = '"nord"'
            }
        }
        [pscustomobject]@{
            Name     = 'T3 Code'
            Path     = "$HOME\.t3\userdata\client-settings.json"
            Format   = 'json'
            Settings = [ordered]@{
                'browserDefaultAppearance' = 'system'
                'appearanceContrast'       = 100
                'fontSizeInterface'        = 14
                'fontSizePrompt'           = 14
                'fontSizeCode'             = 12
                'fontSizeTerminal'         = 12
                'fontFamilySans'           = 'MartianMono Nerd Font'
                'fontFamilyCode'           = 'MartianMono Nerd Font Mono'
                'fontFamilyComposer'       = ''
                'fontFamilyTerminal'       = ''
                'fontSmoothing'            = $true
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
            Name     = 'OpenCode CLI theme'
            Path     = "$HOME\.config\opencode\cli.json"
            Format   = 'json'
            Settings = [ordered]@{
                'theme' = [ordered]@{
                    'name' = 'nord'
                    'mode' = 'system'
                }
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
                'ui_font_family' = 'MartianMono Nerd Font'
                'buffer_font_family' = 'MartianMono Nerd Font Mono'
                'markdown_preview' = [ordered]@{
                    'font_family' = 'MartianMono Nerd Font Mono'
                }
                'terminal' = [ordered]@{
                    'font_family' = 'MartianMono Nerd Font Mono'
                }
                'ui_font_size' = 13.0
                'buffer_font_size' = 12.0
                'theme' = [ordered]@{
                    'mode' = 'system'
                    'light' = 'One Light'
                    'dark' = 'Nord Dark'
                }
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

function _HasJsonComments([string]$Text)
{
    foreach ($m in [regex]::Matches($Text, '"(?:\\.|[^"\\])*"|(//|/\*)'))
    {
        if ($m.Groups[1].Success) { return $true }
    }
    return $false
}

function _EnsureTrailingComma([string]$Line)
{
    $commentIndex = -1
    foreach ($m in [regex]::Matches($Line, '"(?:\\.|[^"\\])*"|(//|/\*)'))
    {
        if ($m.Groups[1].Success) { $commentIndex = $m.Index; break }
    }

    $code   = if ($commentIndex -ge 0) { $Line.Substring(0, $commentIndex) } else { $Line }
    $suffix = if ($commentIndex -ge 0) { $Line.Substring($commentIndex) } else { '' }
    $trimmed = $code.TrimEnd()
    if ($trimmed.EndsWith(',')) { return $Line }

    $ws = $code.Substring($trimmed.Length)
    return "$trimmed,$ws$suffix"
}

function _FormatJsoncEntry([string]$Key, $Value, [string]$Indent)
{
    if ($Value -is [System.Collections.IDictionary])
    {
        $out = [System.Collections.Generic.List[string]]::new()
        $out.Add("$Indent`"$Key`": {")
        $keys = @($Value.Keys)
        for ($i = 0; $i -lt $keys.Count; $i++)
        {
            $subLines = _FormatJsoncEntry -Key $keys[$i] -Value $Value[$keys[$i]] -Indent "$Indent  "
            if ($i -lt $keys.Count - 1) { $subLines[-1] = "$($subLines[-1])," }
            foreach ($l in $subLines) { $out.Add($l) }
        }
        $out.Add("$Indent}")
        return , $out.ToArray()
    }

    $valJson = $Value | ConvertTo-Json -Compress
    return , @("$Indent`"$Key`": $valJson")
}

function _LineHasJsonCode([string]$Line, [ref]$InBlockComment)
{
    $hasCode = $false
    foreach ($m in [regex]::Matches($Line, '"(?:\\.|[^"\\])*"|//[^\r\n]*|/\*|\*/|[^\s"/]+|/'))
    {
        $tok = $m.Value
        if ($InBlockComment.Value)
        {
            if ($tok -eq '*/') { $InBlockComment.Value = $false }
            continue
        }
        if ($tok -eq '/*') { $InBlockComment.Value = $true; continue }
        if ($tok.StartsWith('//')) { break }
        $hasCode = $true
    }
    return $hasCode
}

# Inserts missing keys as lines into a JSONC file so comments and formatting survive.
# Existing keys with a different value are left untouched and reported for hand editing.
function _SetJsoncSettings([string]$Path, [string]$Text, [System.Collections.IDictionary]$Settings)
{
    $result = [pscustomobject]@{ Path = $Path; Success = $false; Changed = $false; Error = $null }
    $data = $Text | ConvertFrom-Json -AsHashtable
    if ($data -isnot [System.Collections.IDictionary])
    {
        $result.Error = 'invalid JSON object; edit by hand'
        return $result
    }

    $edits = [System.Collections.Generic.List[object]]::new()
    foreach ($key in $Settings.Keys)
    {
        if (-not $data.ContainsKey($key))
        {
            $edits.Add([pscustomobject]@{ Parent = ''; Key = $key; Value = $Settings[$key] })
        }
        elseif ($Settings[$key] -is [System.Collections.IDictionary])
        {
            if ($data[$key] -isnot [System.Collections.IDictionary])
            {
                $result.Error = "wrong existing value for '$key'; edit by hand"
                return $result
            }
            foreach ($sub in $Settings[$key].Keys)
            {
                if (-not $data[$key].ContainsKey($sub))
                {
                    $edits.Add([pscustomobject]@{ Parent = $key; Key = $sub; Value = $Settings[$key][$sub] })
                }
                elseif (-not (_ValueMatches $data[$key][$sub] $Settings[$key][$sub]))
                {
                    $result.Error = "wrong existing value for '$key.$sub'; edit by hand"
                    return $result
                }
            }
        }
        elseif (-not (_ValueMatches $data[$key] $Settings[$key]))
        {
            $result.Error = "wrong existing value for '$key'; edit by hand"
            return $result
        }
    }

    if ($edits.Count -eq 0)
    {
        $result.Success = $true
        return $result
    }

    $eol = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $rawLines = [regex]::Split($Text, "\r?\n")
    $list = [System.Collections.Generic.List[string]]::new([string[]]$rawLines)
    if ($list.Count -gt 0 -and $list[-1] -eq '') { $list.RemoveAt($list.Count - 1) }

    foreach ($edit in $edits)
    {
        $opener = -1
        $closer = -1
        $indent = ''

        if (-not $edit.Parent)
        {
            for ($i = 0; $i -lt $list.Count; $i++)
            {
                if ($list[$i] -match '^\s*\{\s*(//.*)?$') { $opener = $i; break }
            }
            for ($i = $list.Count - 1; $i -ge 0; $i--)
            {
                if ($list[$i] -match '^\s*\}') { $closer = $i; break }
            }
        }
        else
        {
            $pat = '^(\s*)"' + [regex]::Escape($edit.Parent) + '"\s*:\s*\{\s*(//.*)?$'
            for ($i = 0; $i -lt $list.Count; $i++)
            {
                if ($list[$i] -match $pat) { $opener = $i; $indent = $Matches[1]; break }
            }
            if ($opener -lt 0) { $result.Error = 'unsupported formatting; edit by hand'; return $result }

            $closePat = '^' + [regex]::Escape($indent) + '\}'
            for ($i = $opener + 1; $i -lt $list.Count; $i++)
            {
                if ($list[$i] -match $closePat) { $closer = $i; break }
            }
        }

        if ($opener -lt 0 -or $closer -le $opener)
        {
            $result.Error = 'unsupported formatting; edit by hand'
            return $result
        }

        $inBlock = $false
        $last = $opener
        for ($i = 0; $i -lt $closer; $i++)
        {
            $hasCode = _LineHasJsonCode $list[$i] ([ref]$inBlock)
            if ($i -gt $opener -and $hasCode) { $last = $i }
        }

        if ($last -eq $opener)
        {
            $entryIndent = "$indent  "
        }
        else
        {
            $list[$last] = _EnsureTrailingComma $list[$last]
            $entryIndent = if ($list[$last] -match '^(\s*)') { $Matches[1] } else { "$indent  " }
        }

        $newLines = _FormatJsoncEntry -Key $edit.Key -Value $edit.Value -Indent $entryIndent
        $insertAt = $last + 1
        for ($j = 0; $j -lt $newLines.Count; $j++)
        {
            $list.Insert($insertAt + $j, $newLines[$j])
        }
    }

    $newText = ($list -join $eol) + $eol
    $verified = $newText | ConvertFrom-Json -AsHashtable
    foreach ($key in $Settings.Keys)
    {
        if (-not (_ValueMatches $verified[$key] $Settings[$key]))
        {
            $result.Error = 'failed to validate merged JSONC; edit by hand'
            return $result
        }
    }

    _BackupMergeFile $Path
    [System.IO.File]::WriteAllText($Path, $newText)
    $result.Success = $true
    $result.Changed = $true
    return $result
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
                if (_HasJsonComments $text)
                {
                    return (_SetJsoncSettings -Path $Path -Text $text -Settings $Settings)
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

function _GetT3ThemeTarget
{
    $themeId = 'ovx-theme-8791bd992bea'
    $source = Join-Path $ConfigPath "data\t3code\themes\$themeId.json"
    $destination = Join-Path $HOME ".t3\userdata\themes\$themeId.json"
    $statePath = Join-Path $env:LOCALAPPDATA 'windows-config-files\ps-cache\t3-theme-state.json'
    return [pscustomobject]@{
        Id = $themeId
        Source = $source
        Destination = $destination
        Backup = "$destination.ai-bak"
        State = $statePath
    }
}

function _GetT3ThemeCommand
{
    return Get-Command t3 -ErrorAction SilentlyContinue
}

function _GetT3EnvironmentTheme($Command)
{
    $output = @(& $Command.Source theme show 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "t3 theme show failed: $($output -join ' ')" }

    $line = $output | Where-Object { $_ -match '^Environment theme:' } | Select-Object -First 1
    if (-not $line) { throw 'Could not read the current T3 Code environment theme.' }
    if ($line -match '^Environment theme: not set\.') { return '' }
    if ($line -match '^Environment theme: "(?<id>[^"]+)"\.') { return $Matches.id }
    throw "Unrecognized t3 theme show output: $line"
}

function Set-T3Theme
{
    $result = [pscustomobject]@{ Name = 'T3 Code Nord theme'; Path = $null; Success = $false; Changed = $false; Error = $null }
    $target = _GetT3ThemeTarget
    $result.Path = $target.Destination

    try
    {
        if (-not (Test-Path -LiteralPath $target.Source)) { throw "Theme file not found: $($target.Source)" }
        $theme = Get-Content -LiteralPath $target.Source -Raw | ConvertFrom-Json
        if ($theme.id -ne $target.Id -or $theme.name -ne 'Nord' -or $theme.appearance -ne 'dark')
        { throw 'The bundled Nord theme file does not match its expected id, name, or appearance.' }

        $command = _GetT3ThemeCommand
        if ($command)
        {
            $state = $null
            if (Test-Path -LiteralPath $target.State)
            {
                $state = Get-Content -LiteralPath $target.State -Raw | ConvertFrom-Json
            }
            else
            {
                $previousTheme = _GetT3EnvironmentTheme $command
                $state = [pscustomobject]@{
                    ManagedTheme = $target.Id
                    PreviousTheme = $previousTheme
                    EnvironmentManaged = $true
                }
            }

            if (Test-Path -LiteralPath $target.Destination)
            {
                if (-not (Test-Path -LiteralPath $target.Backup))
                { Copy-Item -LiteralPath $target.Destination -Destination $target.Backup }
            }

            $output = @(& $command.Source theme set $target.Source 2>&1)
            if ($LASTEXITCODE -ne 0) { throw "t3 theme set failed: $($output -join ' ')" }

            if (-not (Test-Path -LiteralPath $target.State))
            {
                $null = New-Item -ItemType Directory -Path (Split-Path $target.State) -Force
                $state | ConvertTo-Json -Compress | Set-Content -LiteralPath $target.State -Encoding UTF8
            }
            elseif (-not $state.EnvironmentManaged)
            {
                $state.EnvironmentManaged = $true
                $state | ConvertTo-Json -Compress | Set-Content -LiteralPath $target.State -Encoding UTF8
            }
            $result.Success = $true
            $result.Changed = $true
            return $result
        }

        $null = New-Item -ItemType Directory -Path (Split-Path $target.Destination) -Force
        if ((Test-Path -LiteralPath $target.Destination) -and -not (Test-Path -LiteralPath $target.Backup))
        { Copy-Item -LiteralPath $target.Destination -Destination $target.Backup }
        $needsCopy = -not (Test-Path -LiteralPath $target.Destination)
        if (-not $needsCopy)
        {
            $needsCopy = (Get-FileHash -LiteralPath $target.Destination -Algorithm SHA256).Hash -ne
                (Get-FileHash -LiteralPath $target.Source -Algorithm SHA256).Hash
        }
        if ($needsCopy)
        {
            Copy-Item -LiteralPath $target.Source -Destination $target.Destination
            $result.Changed = $true
        }
        if (-not (Test-Path -LiteralPath $target.State))
        {
            $null = New-Item -ItemType Directory -Path (Split-Path $target.State) -Force
            [pscustomobject]@{ ManagedTheme = $target.Id; PreviousTheme = ''; EnvironmentManaged = $false } |
                ConvertTo-Json -Compress | Set-Content -LiteralPath $target.State -Encoding UTF8
        }
        $result.Error = 'T3 Code CLI is not installed; the theme was published but could not be set as the environment default.'
        return $result
    }
    catch
    {
        $result.Error = $_.Exception.Message
        return $result
    }
}

function Restore-T3Theme
{
    $result = [pscustomobject]@{ Name = 'T3 Code Nord theme'; Path = $null; Restored = $false; Error = $null }
    $target = _GetT3ThemeTarget
    $result.Path = $target.Destination
    $state = $null
    if (Test-Path -LiteralPath $target.State)
    {
        try { $state = Get-Content -LiteralPath $target.State -Raw | ConvertFrom-Json }
        catch { $result.Error = "Could not read theme state backup: $($_.Exception.Message)"; return $result }
    }

    $mayRemoveTheme = $false
    $command = _GetT3ThemeCommand
    if ($state -and -not $state.EnvironmentManaged)
    {
        $mayRemoveTheme = $true
    }
    elseif ($state -and $command)
    {
        try
        {
            $currentTheme = _GetT3EnvironmentTheme $command
            if ($currentTheme -ne $state.ManagedTheme)
            {
                $mayRemoveTheme = $false
            }
            else
            {
                if ($state.PreviousTheme)
                {
                    $output = @(& $command.Source theme set $state.PreviousTheme 2>&1)
                    if ($LASTEXITCODE -ne 0) { throw "Could not restore previous theme '$($state.PreviousTheme)': $($output -join ' ')" }
                }
                else
                {
                    $output = @(& $command.Source theme clear 2>&1)
                    if ($LASTEXITCODE -ne 0) { throw "t3 theme clear failed: $($output -join ' ')" }
                }
                $mayRemoveTheme = -not ($state.PreviousTheme -eq $state.ManagedTheme)
                $result.Restored = $true
            }
        }
        catch { $result.Error = $_.Exception.Message; return $result }
    }
    elseif ($state -and $state.EnvironmentManaged -and -not $command)
    {
        $result.Error = 'T3 Code CLI is unavailable; could not restore its environment theme.'
        return $result
    }

    if (Test-Path -LiteralPath $target.Destination)
    {
        $managedHash = (Get-FileHash -LiteralPath $target.Source -Algorithm SHA256).Hash
        $destinationHash = (Get-FileHash -LiteralPath $target.Destination -Algorithm SHA256).Hash
        if ($destinationHash -eq $managedHash)
        {
            if (Test-Path -LiteralPath $target.Backup)
            {
                Move-Item -LiteralPath $target.Backup -Destination $target.Destination -Force
                $result.Restored = $true
            }
            elseif ($mayRemoveTheme)
            {
                Remove-Item -LiteralPath $target.Destination -Force
                $result.Restored = $true
            }
        }
    }
    if ($state -and $result.Error -eq $null) { Remove-Item -LiteralPath $target.State -Force -ErrorAction SilentlyContinue }
    return $result
}
