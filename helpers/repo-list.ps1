# ==============================================================================
# REPO LIST — cloned into ~ by setup, removed by reset, upgraded by uprep.
# Format: "url|dest" (dest relative to $HOME, ~/ expands to $HOME\)
# ==============================================================================
function Get-RepoList
{
    $entries = @(
        "https://github.com/jehan593/my-wallpapers|~/Pictures"
        "https://github.com/jehan593/notesnook-clipper|~/browser-extensions"
        "https://github.com/jehan593/chrome-newtab-dashboard|~/browser-extensions"
        "https://github.com/jehan593/webtime-tracker|~/browser-extensions"
        "https://github.com/jehan593/refocus|~/browser-extensions"
        "https://github.com/jehan593/link-cleaner|~/browser-extensions"
        "https://github.com/jehan593/extension-manager|~/browser-extensions"
    )
    for ($i = 0; $i -lt $entries.Count; $i++) {
        $url, $folder = $entries[$i] -split '\|', 2
        $dest = Join-Path $HOME ($folder -replace '^~/', '')
        $name = [IO.Path]::GetFileNameWithoutExtension($url)
        $path = Join-Path $dest $name
        [pscustomobject]@{
            Index       = $i
            Url         = $url
            Name        = $name
            Path        = $path
            Dest        = $dest
            DisplayPath = $path -replace [regex]::Escape($HOME), '~'
        }
    }
}
