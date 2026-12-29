# Windows Config

My personal Windows configuration with setup and selective reset.

> **FYI:** This project is fully vibe coded for my personal use and taste. It's shared publicly in case it's useful to you. Feel free to fork it and adapt it to your needs.

## What's in here

- **`setup.bat`** — installs packages, symlinks dotfiles, applies registry tweaks, sets up fonts/themes
- **`reset.bat`** — restores tracked settings and removes managed links and selected tools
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
    - **Use UTC for the hardware clock** asks for separate confirmation. Press Enter to skip it and keep the other selections. Choose Yes only when the hardware clock uses UTC, or the time can shift after reboot.
    - The OpenCode context menu requires `opencode` on PATH. You can still remove the menu after uninstalling OpenCode.
    - Select **Repair Codex CLI command (WinGet)** to repair a missing or broken Codex CLI symlink after a WinGet update.
  - `timer` — full-screen countdown timer
- **Dotfiles** — Starship, Neovim, mpv.net, Windows Terminal, PowerShell profile
- **Setup preferences** — `registry/registry.json` is applied by setup and reverted by reset. Setup turns off **Apps → Advanced app settings → Share across devices** for your account. Nearby sharing stays unchanged. Reset restores the previous sharing preferences.
- **Optional tweaks** — entries in `tools/twk/managed.json` are independent of setup and reset. Use `twk -r` before removing the tools if you want to undo them. Managed registry values and service startup modes are saved before the first change. Reset keeps later edits and skips settings without a saved original.
  - Applying a tweak again keeps the first saved value. Reset only restarts DiagTrack if the tweak stopped it.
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

Setup disables Antigravity CLI self-updates, GitHub CLI telemetry and GitHub CLI update reminders for your Windows account. Reset restores their previous values and removes only variables setup added. Sign out and back in to refresh the environment after either operation. Use `upall` to update tracked apps.

To turn off [Antigravity CLI telemetry](https://antigravity.google/docs/settings/?tab=cli), run `agy`, enter `/config` and set **Enable Telemetry** to **Off**. Google stores this preference with your account. Business accounts already have it turned off.

Zed installs the Nord extension on launch for the **Nord Dark** theme. Setup respects an explicit `"nord": false` under `auto_install_extensions`.

Setup preserves unrelated Windows Terminal defaults and keeps the first `settings.json.bak` when changing existing settings. Files with comments that require a Terminal edit are left for manual editing. Setup saves separate `.windows-config.restore` files beside Terminal settings and the Nord fragment. Reset restores unchanged files exactly and merges managed settings around later edits. Older `.bak` files are left alone.

Run `reset.bat` to undo tracked setup changes. Setup and `twk` keep separate registry records under `SOFTWARE\windows-config\Restore` in HKCU and HKLM. Existing installs cannot recover preferences changed before recording began. Reset does not reinstall removed Windows capabilities or restore wallpaper, account pictures or taskbar pins. Reset only unlinks dotfiles that point to their expected files in this checkout. Setup skips conflicting links and existing `.bak` files.

Reset compares each application’s `.ai-bak` with the changes setup would make. It restores an unchanged setup result exactly. For edited JSON it restores only managed values that still match setup. For edited TOML and commented JSON, it leaves both files in place for manual review. The T3 theme restore preserves unrelated settings.

Reset offers to remove a clone only after checking its origin, working tree, stashes, worktrees and local commits. This uses local Git tracking refs without contacting the remote. It checks again after confirmation. Reset only removes the 18 managed Martian Mono font names with matching registrations.

Independent cleanup steps continue after failures. The reset window lists failed steps at the end and exits with code 1. Declined prompts and files kept to protect edits are skips.

Reset and tunnel removal save verified copies under `Documents\windows-config-backup` in separate timestamped folders. Keep these private. They can contain WireGuard keys and WARP account credentials. If backup or service removal fails, the affected tunnel data stays in place.

Both scripts self-elevate and mutate real machine state — review before running.
