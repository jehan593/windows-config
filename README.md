# Windows Config

My personal Windows setup — install everything, reset everything.

> **FYI:** This project is fully vibe coded for my personal use and taste. It's shared publicly in case it's useful to you. Feel free to fork it and adapt it to your needs.

## What's in here

- **`setup.bat`** — installs packages, symlinks dotfiles, applies registry tweaks, sets up fonts/themes
- **`reset.bat`** — undoes everything setup did
- **CLI tools** (installed into your PowerShell profile):
  - `wgm` — WireGuard tunnel manager
  - `wpm` — Wireproxy SOCKS5 tunnel manager
  - [`gitget`](tools/gitget.md) — track GitHub repos and install their Windows releases
  - `twk` — Windows tweaks via fzf (preview + confirm; `twk -r` resets resettable ones)
    - Select 10 to repair a missing or broken Codex CLI symlink after a WinGet update.
  - `timer` — full-screen countdown timer
- **Dotfiles** — Starship, Neovim, mpv.net, Windows Terminal, PowerShell profile
- **Registry tweaks** — declared in `registry/registry.json`, applied/reverted automatically

## Requirements

- Windows 10/11
- [winget](https://learn.microsoft.com/windows/package-manager/winget/)
- PowerShell 7 (auto-installed by `setup.bat` if missing)

## Usage

```bat
git clone https://github.com/jehan593/windows-config.git
cd windows-config
setup.bat
```

Undo with `reset.bat`.

Both scripts self-elevate and mutate real machine state — review before running.
