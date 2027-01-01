param([string]$Duration)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

# ==============================================================================
# TIMER
# ==============================================================================
$ConfigPath = $env:WINDOWS_CONFIG_PATH
. "$ConfigPath\helpers\keep-awake.ps1"

# ==============================================================================
# BIG DIGITS  (5 rows tall)
# ==============================================================================

$script:Digits = @{
    '0' = @(
        ' ██████ '
        '██    ██'
        '██    ██'
        '██    ██'
        ' ██████ '
    )
    '1' = @(
        '   ██   '
        ' ████   '
        '   ██   '
        '   ██   '
        ' ██████ '
    )
    '2' = @(
        ' ██████ '
        '      ██'
        ' ██████ '
        '██      '
        ' ██████ '
    )
    '3' = @(
        ' ██████ '
        '      ██'
        '  █████ '
        '      ██'
        ' ██████ '
    )
    '4' = @(
        '██    ██'
        '██    ██'
        ' ███████'
        '      ██'
        '      ██'
    )
    '5' = @(
        ' ██████ '
        '██      '
        ' ██████ '
        '      ██'
        ' ██████ '
    )
    '6' = @(
        ' ██████ '
        '██      '
        '███████ '
        '██    ██'
        ' ██████ '
    )
    '7' = @(
        ' ██████ '
        '      ██'
        '     ██ '
        '    ██  '
        '   ██   '
    )
    '8' = @(
        ' ██████ '
        '██    ██'
        ' ██████ '
        '██    ██'
        ' ██████ '
    )
    '9' = @(
        ' ██████ '
        '██    ██'
        ' ███████'
        '      ██'
        ' ██████ '
    )
    ':' = @(
        '        '
        '   ██   '
        '        '
        '   ██   '
        '        '
    )
    ' ' = @(
        '        '
        '        '
        '        '
        '        '
        '        '
    )
}

$script:Nord = @{
    dim    = "`e[38;2;76;86;106m"   # nord3
    red    = "`e[38;2;191;97;106m"  # nord11
    orange = "`e[38;2;208;135;112m" # nord12
    yellow = "`e[38;2;235;203;139m" # nord13
    green  = "`e[38;2;163;190;140m" # nord14
    blue   = "`e[38;2;129;161;193m" # nord9
}

function _BigTextRows
{
    param([string]$Text)
    $rows = @('','','','','')
    foreach ($ch in $Text.ToCharArray())
    {
        $glyph = if ($script:Digits.ContainsKey([string]$ch)) { $script:Digits[[string]$ch] } else { $script:Digits[' '] }
        for ($r = 0; $r -lt 5; $r++)
        { $rows[$r] += $glyph[$r] + ' ' }
    }
    return $rows
}

# ==============================================================================
# HELPERS
# ==============================================================================

function _ParseDuration
{
    param([string]$Raw)
    if (-not $Raw -or $Raw -notmatch '^\d') { return -1 }

    $total = 0
    $found = $false

    foreach ($part in [regex]::Matches($Raw, '(\d+(?:\.\d+)?)([hms])'))
    {
        $num  = [double]$part.Groups[1].Value
        $unit = $part.Groups[2].Value
        switch ($unit)
        {
            'h' { $total += [math]::Round($num * 3600) }
            'm' { $total += [math]::Round($num * 60)   }
            's' { $total += [math]::Round($num)         }
        }
        $found = $true
    }

    if (-not $found) { return -1 }
    return $total
}

function _FormatDuration
{
    param([int]$Seconds)
    $h = [int][math]::Floor($Seconds / 3600)
    $m = [int][math]::Floor(($Seconds % 3600) / 60)
    $s = [int]($Seconds % 60)
    if ($h -gt 0) { return "{0}:{1:D2}:{2:D2}" -f $h, $m, $s }
    return "{0:D2}:{1:D2}" -f $m, $s
}

function _ProgressBar
{
    param([int]$Remaining, [int]$Total, [int]$Width)
    $filled = if ($Total -gt 0) { [math]::Round(($Total - $Remaining) / $Total * $Width) } else { $Width }
    $empty  = $Width - $filled
    return ("█" * $filled) + ("░" * $empty)
}

function _WriteAt
{
    param([int]$X, [int]$Y, [string]$Text)
    $bufH = [Console]::BufferHeight
    $bufW = [Console]::BufferWidth
    
    # Clamp to buffer bounds in case the layout shifts.
    $safeY = [math]::Max(0, [math]::Min($Y, $bufH - 1))
    $safeX = [math]::Max(0, [math]::Min($X, $bufW - 1))
    [Console]::SetCursorPosition($safeX, $safeY)
    [Console]::Write($Text)
}

function _WriteCentered($Width, $Row, $Text, $Color) {
    $left = [math]::Max(0, [math]::Floor(($Width - $Text.Length) / 2))
    $right = [math]::Max(0, $Width - $left - $Text.Length)
    _WriteAt 0 $Row (" " * $left + "$Color$Text`e[0m" + " " * $right)
}

function _DrawTimer($Remaining, $Total, $Width, $Row, $Paused) {
    $color = if ($Paused) { $script:Nord.yellow }
             elseif ($Remaining -le 10) { $script:Nord.red }
             elseif ($Remaining -le 60) { $script:Nord.orange }
             else { $script:Nord.green }
    $barColor = if (!$Paused -and $Remaining -gt 60) { $script:Nord.blue } else { $color }

    foreach ($line in _BigTextRows (_FormatDuration $Remaining)) {
        _WriteCentered $Width $Row $line $color
        $Row++
    }
    $bar = _ProgressBar $Remaining $Total ([math]::Max(20, $Width - 8))
    _WriteCentered $Width ($Row + 2) "  $bar  " $barColor
    $label = if ($Paused) { 'Paused' } else { "$([math]::Round(($Total - $Remaining) / $Total * 100))%" }
    _WriteCentered $Width ($Row + 4) $label $script:Nord.dim
}

# ==============================================================================
# MAIN
# ==============================================================================

if (-not $Duration)
{
    Write-Host ""
    Write-Host "Usage: timer <duration>" -ForegroundColor Yellow
    Write-Host "Examples for duration:  30s   5m   1h   1h30m   1.5h   2.5m" 
    exit
}

$totalSecs = _ParseDuration $Duration
if ($totalSecs -le 0)
{
    Write-Host "Invalid duration '$Duration'. Examples: 30s, 5m, 1h, 1.5h" -ForegroundColor Red
    return
}

[Console]::Write("`e[?1049h")
[Console]::CursorVisible = $false

_EnableKeepAwake

$remaining = $totalSecs
$paused    = $false
$lastSize = $null
$ticks = 0
$redraw = $true

try {
    while ($remaining -ge 0) {
        $size = $Host.UI.RawUI.WindowSize
        if ($size -ne $lastSize) {
            $row = [int][math]::Floor($size.Height / 2) - 2
            [Console]::Write("`e[2J")
            _WriteCentered $size.Width ($row - 2) "Timer: $Duration" $script:Nord.dim
            _WriteCentered $size.Width ($row + 11) "Space/p to pause  .  Ctrl+C to cancel" $script:Nord.dim
            $lastSize = $size
            $redraw = $true
        }
        if ($redraw) {
            _DrawTimer $remaining $totalSecs $size.Width $row $paused
            $redraw = $false
        }
        if (!$remaining) { break }

        if ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -in [ConsoleKey]::Spacebar, [ConsoleKey]::P) {
                $paused = !$paused
                $redraw = $true
            }
        }
        Start-Sleep -Milliseconds 100
        if (!$paused) { $ticks++ }
        if ($ticks -eq 10) {
            $ticks = 0
            $remaining--
            $redraw = $true
        }
    }

    [Console]::Write("`e[2J")
    $w    = $Host.UI.RawUI.WindowSize.Width
    $h    = $Host.UI.RawUI.WindowSize.Height
    $mid  = [int][math]::Floor($h / 2)

    _WriteCentered $w ($mid - 1) "Timer complete!" $script:Nord.green
    _WriteCentered $w ($mid + 1) (_FormatDuration $totalSecs) $script:Nord.dim

    [Console]::Beep(880,  200); Start-Sleep -Milliseconds 100
    [Console]::Beep(880,  200); Start-Sleep -Milliseconds 100
    [Console]::Beep(1100, 400)

    Start-Sleep -Seconds 2
}
finally
{
    [Console]::CursorVisible = $true
    [Console]::Write("`e[?1049l")
    _DisableKeepAwake
}
