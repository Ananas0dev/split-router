# <img src="assets/logo.svg" width="32" align="absmiddle" alt="AppRoute logo" /> AppRoute

Route specific Windows apps (Discord, OBS, games, browsers) through any secondary network adapter (Ethernet, USB-to-LAN, hotspot, VPN adapter, or phone tethering) while keeping everything else on your main connection.

![AppRoute Dashboard](assets/dashboard.png)

## What it does

- Uses `sing-box` (`gvisor` TUN) with DNS hijacking — no Electron or Node.js.
- Supports multiple split networks in priority order (`#1, #2...`) with toggleable **Auto-Switch** or manual switching.
- Checks real internet reachability (`1.1.1.1:443`) on each split adapter before routing to it.
- Tracks per-app and per-network usage (`Today`, `7 Days`, `Month`, `Year`, `All Time`) with metered data caps.
- Includes a Web UI (`http://127.0.0.1:9091/`) and a native Windows tray icon (`SplitRouterTray.exe`) with Windows notifications.

## Install (Windows 10/11)

1. Download `AppRoute-win-x64.zip` from [Releases](https://github.com/Ananas0dev/split-router/releases) and unzip it.
2. Put `sing-box.exe` from [sing-box releases](https://github.com/SagerNet/sing-box/releases) in the folder (or let the installer prompt to download pinned `v1.13.16` with SHA-256 check).
3. Double-click **`Install.bat`**.

## Uninstall

Double-click **`Uninstall.bat`** to remove the startup tasks and restore your original Windows adapter metrics and policies from `windows-undo.json`.

## License

MIT (`LICENSE`). `sing-box` is GPL-3.0 by SagerNet and is downloaded separately.
