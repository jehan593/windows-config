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
  - `cup` — check for updates, including Microsoft Store apps and the Martian Mono font
  - `upp` — choose WinGet upgrades. `upp -all` uses the `winget` source and includes unknown versions when running the batch.
  - `upall` — run GitGet, WinGet, Store, Betterfox, font and repository updates. Independent steps continue after failures, with a summary at the end.
  - `upf` — update Betterfox in registered Firefox profiles. Each replacement keeps the previous `user.js` beside it as `user.js.windows-config.bak`. Put lasting changes in `data/firefox/overrides.txt`.
  - `twk` — select optional tweaks with Tab, then press Enter to preview and confirm. Use `twk -r` to reset selected tweaks.
    - Menu numbers follow list order and match in both menus. Status reflects local configuration when the menu opens. Partial means only some settings match. The telemetry entry lists mismatched tasks, services and registry values. Action is a one-time operation.
    - Select **Repair Codex CLI command (WinGet)** to repair a missing or broken Codex CLI symlink after a WinGet update.
  - `timer` — full-screen countdown timer
- **Dotfiles** — Starship, Neovim, mpv.net, Windows Terminal, PowerShell profile
- **Setup preferences** — `registry/registry.json` is applied by setup and reverted by reset. Setup turns off **Apps → Advanced app settings → Share across devices** for your account. Nearby sharing stays unchanged. Reset returns app sharing to **My devices only**.
- **Optional tweaks** — entries in `tools/twk/managed.json` are independent of setup and reset. Use `twk -r` before removing the tools if you want to undo them. Most resets use the listed defaults even if you edited the settings manually.
  - **Reduce Windows suggestions and promoted apps** saves your original preferences on first apply. Reset restores only values that still match the tweak.
- Some optional tweaks are based on [WinUtil](https://github.com/ChrisTitusTech/winutil/blob/aae45786e58737aa1eb8d6694d20100178a07895/config/tweaks.json). They preserve saved folder views and installed apps. The Offline Files, sharing, maps and storage tweak disables Internet Connection Sharing, which can break mobile hotspot. Service startup changes take full effect after a restart.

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

Launch `setup.bat` normally so WinGet can install per-user packages before elevation. The elevated window summarizes both stages and lists failures, skips, warnings and required restarts. A package marked **Present** was detected locally. Use `cup` to check for updates. You can rerun setup after resolving failures.

Setup disables Antigravity CLI self-updates, GitHub CLI telemetry and GitHub CLI update reminders for your Windows account. Reset removes these three environment variables. Sign out and back in to refresh the environment after either operation. Use `upall` to update tracked apps.

To turn off [Antigravity CLI telemetry](https://antigravity.google/docs/settings/?tab=cli), run `agy`, enter `/config` and set **Enable Telemetry** to **Off**. Google stores this preference with your account. Business accounts already have it turned off.

Zed installs the Nord extension on launch for the **Nord Dark** theme. Setup respects an explicit `"nord": false` under `auto_install_extensions`.

Setup preserves unrelated Windows Terminal defaults and keeps the first `settings.json.bak` when changing existing settings. Files with comments that require a Terminal edit are left for manual editing. Reset clears Terminal defaults and does not restore that backup.

Undo with `reset.bat`. Reset only unlinks dotfiles that point to their expected files in this checkout. Setup skips conflicting links and existing `.bak` files.

Reset and tunnel removal save verified copies under `Documents\windows-config-backup` in separate timestamped folders. Keep these private. They can contain WireGuard keys and WARP account credentials. If backup or service removal fails, the affected tunnel data stays in place.

Both scripts self-elevate and mutate real machine state — review before running.
