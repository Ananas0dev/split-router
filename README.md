# <img src="assets/logo.svg" width="32" align="absmiddle" alt="AppRoute logo" /> AppRoute

Send specific Windows apps (Discord, OBS, etc.) through phone USB tethering or a second adapter while keeping everything else on Wi-Fi or LAN.

![AppRoute Dashboard](assets/dashboard.png)

## What it does

- Routes chosen `.exe` apps over a second network using `sing-box` (`gvisor` TUN) with no Electron or Node.js.
- Auto-switches when you plug in your phone (optional — toggle **Auto-Plug** off anytime for manual control).
- Checks real internet on the phone (`1.1.1.1:443`) before switching so dead tethering won't break your call.
- Tracks per-app and per-network data usage (`Today`, `7 Days`, `Month`, `Year`, `All Time`) with optional data caps.
- Includes a Web UI (`http://127.0.0.1:9091/`) and a Windows tray icon (`SplitRouterTray.exe`).

## Install (Windows 10/11)

1. Download `AppRoute-win-x64.zip` from [Releases](https://github.com/Ananas0dev/split-router/releases) and unzip it.
2. Put `sing-box.exe` from [sing-box releases](https://github.com/SagerNet/sing-box/releases) in the folder (or let the installer prompt to download pinned `v1.13.16` with SHA-256 check).
3. Double-click **`Install.bat`**.

## Uninstall

Double-click **`Uninstall.bat`** to remove the startup tasks and restore your original Windows adapter metrics and policies from `windows-undo.json`.

## License

MIT (`LICENSE`). `sing-box` is GPL-3.0 by SagerNet and is downloaded separately.
