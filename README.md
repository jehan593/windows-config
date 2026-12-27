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
  - `twk` — select optional tweaks with Tab, then press Enter to preview and confirm. Use `twk -r` to reset selected tweaks.
    - Status reflects local configuration when the menu opens. Partial means only some settings match. Action is a one-time operation.
    - Select 04 to repair a missing or broken Codex CLI symlink after a WinGet update.
  - `timer` — full-screen countdown timer
- **Dotfiles** — Starship, Neovim, mpv.net, Windows Terminal, PowerShell profile
- **Setup preferences** — `registry/registry.json` is applied by setup and reverted by reset.
- **Optional tweaks** — entries 14–50 in `tools/twk/managed.json` are independent of setup and reset. Use `twk -r` before removing the tools if you want to undo them. Reset uses the listed defaults even if you edited the settings manually.
- Entries 36–50 are based on [WinUtil](https://github.com/ChrisTitusTech/winutil/blob/aae45786e58737aa1eb8d6694d20100178a07895/config/tweaks.json). They preserve saved folder views and installed apps. Entry 42 disables Internet Connection Sharing, which can break mobile hotspot. Service startup changes take full effect after a restart.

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
