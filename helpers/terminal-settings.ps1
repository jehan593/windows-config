# Keep the first pre-setup file separately from any legacy or user-owned .bak.
# Unchanged files can be restored byte for byte, including their original encoding.
function Get-TerminalSnapshot([string]$Path) {
    $bytes = Read-ConfigFile "$Path.windows-config.restore"
    if ($null -eq $bytes) { return }
    $state = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if ($state.version -ne 1 -or $state.applied -notmatch '^[a-f0-9]{64}$' -or !$state.Contains('original')) {
        throw "Invalid Terminal restore data for $Path"
    }
    if ($null -ne $state.original) { $state.original = [Convert]::FromBase64String($state.original) }
    return $state
}

function Install-TerminalFile([string]$Path, [byte[]]$Bytes, [switch]$Settings) {
    $existing = Read-ConfigFile $Path
    if ([Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($existing, $Bytes)) { return 'Current' }
    $null = [IO.Directory]::CreateDirectory((Split-Path $Path))
    $saved = Get-TerminalSnapshot $Path
    # A fragment may change upstream. For settings, keep the first hash so
    # edits between setup runs always go through the selective merge.
    if (!$saved -or !$Settings) {
        $original = $existing
        if ($saved) { $original = $saved.original }
        $state = @{
            version = 1
            original = if ($null -ne $original) { [Convert]::ToBase64String($original) }
            applied = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes))
        }
        Write-ConfigFile "$Path.windows-config.restore" ([Text.Encoding]::UTF8.GetBytes(($state | ConvertTo-Json))) -New:(!$saved)
    }
    Write-ConfigFile $Path $Bytes
    return 'Succeeded'
}

function Get-TerminalPreferences {
    [ordered]@{
        defaultProfile = '{574e775e-4f2a-5b96-ac1e-a2962a402336}'
        profiles = [ordered]@{ defaults = [ordered]@{
            colorScheme = 'Nord'
            cursorShape = 'filledBox'
            font = [ordered]@{ face = 'MartianMono Nerd Font Mono'; size = 9 }
        }}
    }
}

function Set-TerminalSettings([string]$Path) {
    $bytes = Read-ConfigFile $Path
    $settings = ConvertFrom-ConfigJson $bytes
    $before = ConvertTo-Json -InputObject $settings -Depth 100 -WarningAction Stop
    # Reject unfamiliar layouts rather than replacing profiles or font details.
    $parent = $settings
    foreach ($key in 'profiles','defaults','font') {
        if (!$parent.Contains($key)) { $parent[$key] = [ordered]@{} }
        if ($parent[$key] -isnot [System.Collections.IDictionary]) { throw "Unsupported Terminal '$key' layout" }
        $parent = $parent[$key]
    }
    $settings = _MergeValue $settings (Get-TerminalPreferences)
    $azure = 'Windows.Terminal.Azure'
    if ($null -ne $settings.disabledProfileSources -and $settings.disabledProfileSources -isnot [array]) {
        throw 'Expected a list of disabled Terminal profile sources'
    }
    if ($azure -notin $settings.disabledProfileSources) {
        $settings.disabledProfileSources = @($settings.disabledProfileSources | Where-Object { $_ }) + $azure
    }
    if ($null -ne $settings.profiles.list -and $settings.profiles.list -isnot [array]) {
        throw 'Expected a Terminal profile list'
    }
    $settings.profiles.list = @($settings.profiles.list | Where-Object { $_ -and $_.source -ne $azure })
    $after = ConvertTo-Json -InputObject $settings -Depth 100 -WarningAction Stop
    if ($before -ceq $after) { return 'Current' }
    if ($null -ne $bytes -and (_HasJsonComments ([IO.File]::ReadAllText($Path)))) {
        throw 'Terminal settings contain comments. Edit by hand to preserve them.'
    }
    if (!(Get-TerminalSnapshot $Path)) { _BackupMergeFile $Path '.bak' }
    Install-TerminalFile $Path ([Text.Encoding]::UTF8.GetBytes($after + [Environment]::NewLine)) -Settings
}

function Restore-TerminalFile([string]$Path, [switch]$Settings) {
    $state = Get-TerminalSnapshot $Path
    if (!$state) { return 'Skipped' }
    $bytes = Read-ConfigFile $Path
    $status = 'Edited'
    if ($null -ne $bytes -and [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -eq $state.applied) {
        if ($null -eq $state.original) { [IO.File]::Delete($Path) }
        else { Write-ConfigFile $Path $state.original }
        $status = 'Restored'
    } elseif ($Settings -and $null -ne $bytes) {
        if (_HasJsonComments ([IO.File]::ReadAllText($Path))) { throw 'Terminal contains comments. Kept the file and its restore data.' }
        $live = ConvertFrom-ConfigJson $bytes
        $prior = ConvertFrom-ConfigJson $state.original
        $before = ConvertTo-Json -InputObject $live -Depth 100 -WarningAction Stop
        $azure = 'Windows.Terminal.Azure'
        if ($live.disabledProfileSources -is [array] -and $azure -in $live.disabledProfileSources -and
            $azure -notin $prior.disabledProfileSources) {
            $live.disabledProfileSources = @($live.disabledProfileSources -ne $azure)
            if (!$live.disabledProfileSources.Count -and !$prior.Contains('disabledProfileSources')) { $live.Remove('disabledProfileSources') }
        }
        if ($live.profiles.list -is [array]) {
            $list = [Collections.Generic.List[object]]::new()
            $list.AddRange([object[]]$live.profiles.list)
            for ($i = 0; $i -lt $prior.profiles.list.Count; $i++) {
                $entry = $prior.profiles.list[$i]
                if ($entry.source -ne $azure -or ($entry.guid -and $entry.guid -in $list.guid)) { continue }
                if (!$entry.guid -and $azure -in $list.source) { continue }
                $list.Insert([Math]::Min($i, $list.Count), $entry)
            }
            $live.profiles.list = $list.ToArray()
            if (!$list.Count -and $null -eq $prior.profiles.list) { $live.profiles.Remove('list') }
        }
        Restore-ManagedJsonValues $live $prior (Get-TerminalPreferences)
        $after = ConvertTo-Json -InputObject $live -Depth 100 -WarningAction Stop
        if ($after -cne $before) {
            Write-ConfigFile $Path ([Text.Encoding]::UTF8.GetBytes($after + [Environment]::NewLine))
            $status = 'Merged'
        }
    }
    [IO.File]::Delete("$Path.windows-config.restore")
    return $status
}
