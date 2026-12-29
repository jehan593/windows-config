# Only temporary settings and fonts. Mock the network and all registry access.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\helpers\config-merge.ps1"
. "$PSScriptRoot\..\helpers\font-install.ps1"
$script:passed = 0
function Assert($condition, $message) {
    if (!$condition) { throw $message }
    $script:passed++
}
function AssertThrows($action, $message) {
    $caught = $false
    try { & $action | Out-Null } catch { $caught = $true }
    Assert $caught $message
}

$root = [IO.Directory]::CreateTempSubdirectory('config-tests-').FullName
$oldLocal = $env:LOCALAPPDATA
$oldWindows = $env:WINDIR
try {
    $file = Join-Path $root 'prefs.json'
    $original = '{"nested":{"keep":42},"other":"value"}'
    [IO.File]::WriteAllText($file, $original)
    $wanted = @{ nested = @{ enabled = $false } }
    $result = Set-JsonSettings $file $wanted
    Assert ($result.Success -and $result.Changed) "JSON merge failed $($result.Error)"
    $data = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    Assert ($data.nested.keep -eq 42 -and $data.other -eq 'value' -and $data.nested.enabled -eq $false) 'JSON merge lost siblings'
    Assert (!(Set-JsonSettings $file $wanted).Changed) 'JSON changed on second pass'
    Assert ([IO.File]::ReadAllText("$file.ai-bak") -ceq $original) 'Incorrect JSON backup'

    $typed = Join-Path $root 'typed.json'
    [IO.File]::WriteAllText($typed, '{"enabled":"false","name":"nord","nested":{"size":"13","flag":0,"keep":42}}')
    $expected = @{ enabled=$false; name='Nord'; nested=@{ size=13.0; flag=$false } }
    $result = Set-JsonSettings $typed $expected
    Assert ($result.Success -and $result.Changed) 'Wrong JSON types or case reported current'
    $data = Get-Content -LiteralPath $typed -Raw | ConvertFrom-Json
    Assert ([object]::Equals($data.enabled, $false) -and $data.name -ceq 'Nord') 'String boolean or case mismatch survived merge'
    Assert ($data.nested.size -is [double] -and $data.nested.size -eq 13 -and [object]::Equals($data.nested.flag, $false) -and $data.nested.keep -eq 42) 'Nested type repair lost values'
    Assert (!(_ValueMatches $true 'true') -and !(_ValueMatches 1 $true) -and !(_ValueMatches @('Nord') 'Nord')) 'Coerced unlike JSON types'
    Assert (!(_ValueMatches @{theme=@{name='nord'}} @{theme=@{name='Nord'}})) 'Nested case mismatch ignored'
    Assert ((_ValueMatches ([long]13) 13.0) -and (_ValueMatches 13.0 13) -and !(_ValueMatches 13.5 13)) 'Incorrect JSON number comparison'

    $zed = (Get-MergeTargets | Where-Object Name -eq 'Zed').Settings
    $zedFile = Join-Path $root 'zed.json'
    $result = Set-JsonSettings $zedFile $zed
    $data = Get-Content -LiteralPath $zedFile -Raw | ConvertFrom-Json
    Assert ($result.Success -and [object]::Equals($data.auto_install_extensions.nord, $true) -and $data.theme.dark -ceq 'Nord Dark') 'Fresh Zed setup missed Nord'
    foreach ($comment in '', '// keep this') {
        $content = @('{', '  "auto_install_extensions": {', '    "nord": false,', '    "other": true', '  }', '}') -join "`n"
        [IO.File]::WriteAllText($zedFile, "$comment`n$content")
        $result = Set-JsonSettings $zedFile $zed
        $data = Get-Content -LiteralPath $zedFile -Raw | ConvertFrom-Json
        Assert ($result.Success -and $result.Changed -and $data.theme.dark -ceq 'Nord Dark') "Zed opt-out blocked other settings $($result.Error)"
        Assert ([object]::Equals($data.auto_install_extensions.nord, $false) -and $data.auto_install_extensions.other) 'Zed extension preferences overwritten'
        $result = Set-JsonSettings $zedFile $zed
        Assert ($result.Success -and !$result.Changed -and $zed.auto_install_extensions.nord) 'Zed opt-out changed defaults or caused redundant writes'
    }

    $file = Join-Path $root 'prefs.jsonc'
    [IO.File]::WriteAllLines($file, @('{','  // keep this','  "nested": {','    "keep": 42 // inline','  }','}'))
    $result = Set-JsonSettings $file $wanted
    Assert ($result.Success -and $result.Changed) "JSONC merge failed $($result.Error)"
    $text = [IO.File]::ReadAllText($file)
    Assert ($text -match '// keep this' -and $text -match '// inline' -and ($text | ConvertFrom-Json).nested.keep -eq 42) 'JSONC lost comments or sibling'
    $result = Set-JsonSettings $file $wanted
    Assert ($result.Success -and !$result.Changed) 'JSONC changed on second pass'
    foreach ($wrong in '"false"', '0', '[false]') {
        $content = "{`n  // keep this`n  `"nested`": { `"enabled`": $wrong }`n}"
        [IO.File]::WriteAllText($file, $content)
        $result = Set-JsonSettings $file $wanted
        Assert (!$result.Success -and $result.Error -like '*nested.enabled*' -and [IO.File]::ReadAllText($file) -ceq $content) 'JSONC type conflict silently accepted or overwritten'
    }

    & {
        function Copy-Item {
            [CmdletBinding()] param($LiteralPath,$Destination)
            Write-Error 'simulated backup failure'
        }
        # Match setup's default preference. Copy-Item must opt into Stop.
        $ErrorActionPreference = 'Continue'
        $file = Join-Path $root 'blocked.json'
        [IO.File]::WriteAllText($file, $original)
        $result = Set-JsonSettings $file $wanted
        Assert (!$result.Success -and $result.Error -like '*backup failure*' -and [IO.File]::ReadAllText($file) -ceq $original) 'JSON write despite backup failure'
        AssertThrows { Set-TerminalSettings $file } 'Terminal ignored backup failure'
        Assert ([IO.File]::ReadAllText($file) -ceq $original) 'Terminal wrote despite backup failure'
        $toml = Join-Path $root 'blocked.toml'
        [IO.File]::WriteAllText($toml, '[tui]')
        $result = Set-TomlSettings $toml @{'tui.theme'='"nord"'}
        Assert (!$result.Success -and [IO.File]::ReadAllText($toml) -ceq '[tui]') 'TOML write despite backup failure'
    }

    $terminal = Join-Path $root 'terminal.json'
    $original = '{"profiles":{"defaults":{"historySize":5000,"font":{"weight":"bold"}},"list":[{"name":"mine"},{"source":"Windows.Terminal.Azure"}]},"disabledProfileSources":["custom"],"copyOnSelect":true}'
    [IO.File]::WriteAllText($terminal, $original)
    Assert ((Set-TerminalSettings $terminal) -eq 'Succeeded') 'Terminal update failed'
    $data = Get-Content -LiteralPath $terminal -Raw | ConvertFrom-Json
    $defaults = $data.profiles.defaults
    Assert ($defaults.historySize -eq 5000 -and $defaults.font.weight -eq 'bold' -and $data.copyOnSelect) 'Terminal dropped unrelated defaults'
    Assert ($defaults.font.size -eq 9 -and $defaults.font.face -eq 'MartianMono Nerd Font Mono' -and $defaults.colorScheme -eq 'Nord') 'Missing Terminal preferences'
    Assert ($data.profiles.list.Count -eq 1 -and $data.profiles.list[0].name -eq 'mine') 'Terminal profile removal too broad'
    Assert (($data.disabledProfileSources -join ',') -eq 'custom,Windows.Terminal.Azure') 'Lost disabled profile sources'
    [IO.File]::SetLastWriteTimeUtc($terminal,[datetime]'2020-01-01Z')
    Assert ((Set-TerminalSettings $terminal) -eq 'Current' -and [IO.File]::GetLastWriteTimeUtc($terminal).Year -eq 2020) 'Terminal rerun rewrote the file'
    [IO.File]::WriteAllText($terminal, '{"copyOnSelect":true}')
    Assert ((Set-TerminalSettings $terminal) -eq 'Succeeded') 'Missing profiles not initialized'
    Assert ([IO.File]::ReadAllText("$terminal.bak") -ceq $original) 'Terminal backup overwritten'
    foreach ($invalid in '{"profiles":[]}', '{"profiles":{"list":{}}}', '{broken', '{/* keep */"copyOnSelect":true}') {
        [IO.File]::WriteAllText($terminal, $invalid)
        AssertThrows { Set-TerminalSettings $terminal } 'Unsupported Terminal input not rejected'
        Assert ([IO.File]::ReadAllText($terminal) -ceq $invalid) 'Unsupported Terminal input changed'
    }
    $fresh = Join-Path $root 'fresh\settings.json'
    Assert ((Set-TerminalSettings $fresh) -eq 'Succeeded' -and (Set-TerminalSettings $fresh) -eq 'Current') 'Fresh Terminal setup not repeatable'
    Assert (!(Test-Path "$fresh.bak")) 'Unnecessary Terminal backup'

    $toml = Join-Path $root 'config.toml'
    $settings = (Get-MergeTargets | Where-Object Format -eq 'toml').Settings
    [IO.File]::WriteAllLines($toml, @('model = "keep"', '[tui] # colors', 'theme = "old" # keep this too', 'other = true', '[projects."C:\\My Project"]', 'trust_level = "trusted"'))
    $result = Set-TomlSettings $toml $settings
    Assert ($result.Success -and $result.Changed) "TOML update failed $($result.Error)"
    $lines = Get-Content -LiteralPath $toml
    Assert (($lines -match '^\[tui\]').Count -eq 1 -and '[tui] # colors' -in $lines -and 'theme = "nord" # keep this too' -in $lines) 'Commented table duplicated or comment lost'
    Assert ('model = "keep"' -in $lines -and 'other = true' -in $lines -and 'trust_level = "trusted"' -in $lines) 'Lost unrelated TOML keys'
    $result = Set-TomlSettings $toml $settings
    Assert ($result.Success -and !$result.Changed) "TOML rerun failed $($result.Error)"
    foreach ($bad in @("[tui]`n[tui] # duplicate", 'tui = { theme = "old" }', 'tui.theme = "old"', 'tui.other = 1', '[tui.theme.other]', '["tui"]', '[[tui]]', "[tui]`ntheme = 1`ntheme = 2", 'a = """multiline')) {
        [IO.File]::WriteAllText($toml, $bad)
        $result = Set-TomlSettings $toml $settings
        Assert (!$result.Success -and [IO.File]::ReadAllText($toml) -ceq $bad) "Ambiguous TOML modified $bad"
    }

    & {
        $env:LOCALAPPDATA = $root
        $env:WINDIR = $root
        $fontDir = [IO.Directory]::CreateDirectory((Join-Path $root 'Fonts')).FullName
        $marker = Join-Path $root 'windows-config-files\martianmono.version'
        $files = @(Get-MartianMonoFiles)
        $registrations = @{}
        $script:downloads = 0
        $release = 'v1'
        function Invoke-RestMethod { @{tag_name=$release} }
        function Invoke-WebRequest { $script:downloads++ }
        function Expand-Archive($Path,$DestinationPath) {
            $null = [IO.Directory]::CreateDirectory($DestinationPath)
            foreach ($file in $files) {
                if ($file -ne $missing) { [IO.File]::WriteAllText((Join-Path $DestinationPath $file), $release) }
            }
        }
        function Get-ItemProperty { $registrations }
        function Get-ItemPropertyValue($Name) { $registrations[$Name] }
        function New-ItemProperty($Name,$Value) {
            if ($registrationFailed) { throw 'registration failed' }
            $registrations[$Name] = $Value
        }
        $result = Install-MartianMonoFont -Update
        Assert ($result.Success -and $result.Installed.Count -eq 18 -and $registrations.Count -eq 18) "Initial font install failed $($result.Error)"
        Assert ((Install-MartianMonoFont -Update).UpToDate -and $script:downloads -eq 1) 'Repeat install downloaded fonts'
        [IO.File]::Delete((Join-Path $fontDir $files[0]))
        Assert (!(Install-MartianMonoFont -CheckOnly).UpToDate -and $script:downloads -eq 1) 'Partial font installation reported current'
        $repair = Install-MartianMonoFont -Update
        Assert ($repair.Installed.Count -eq 1 -and !$repair.Updated.Count) 'Repair should only copy the missing file'
        $release = 'v2'
        $missing = $files[-1]
        Assert (!(Install-MartianMonoFont -Update).Success -and [IO.File]::ReadAllText($marker) -eq 'v1') 'Incomplete archive advanced version'
        $missing = $null
        Assert (!(Install-MartianMonoFont).Success -and [IO.File]::ReadAllText($marker) -eq 'v1') 'Skipped existing files advanced version'
        & {
            function Copy-Item { throw [IO.IOException]::new('in use') }
            function Move-Item { throw [IO.IOException]::new('in use') }
            $result = Install-MartianMonoFont -Update
            Assert (!$result.Success -and $result.SkippedInUse.Count -and [IO.File]::ReadAllText($marker) -eq 'v1') 'In-use files advanced version'
        }
        $registrations.Clear()
        $registrationFailed = $true
        Assert (!(Install-MartianMonoFont -Update).Success -and [IO.File]::ReadAllText($marker) -eq 'v1') 'Failed registration advanced version'
        $registrationFailed = $false
        $result = Install-MartianMonoFont -Update
        Assert ($result.Success -and $result.Updated.Count -eq 17 -and [IO.File]::ReadAllText($marker) -eq 'v2') 'Retry should only update the remaining files and record v2'
        Assert ([IO.File]::ReadAllText((Join-Path $fontDir $files[0])) -eq 'v2' -and (Install-MartianMonoFont -CheckOnly).UpToDate) 'Fonts still stale after upgrade'
        $registrations.Clear()
        Assert (!(Install-MartianMonoFont -CheckOnly).UpToDate) 'Missing font registrations reported current'
    }
    Write-Host "Passed $script:passed configuration assertions."
}
finally {
    $env:LOCALAPPDATA = $oldLocal
    $env:WINDIR = $oldWindows
    if ((Split-Path $root -Parent) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        (Split-Path $root -Leaf) -like 'config-tests-*') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
