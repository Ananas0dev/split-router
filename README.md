# <img src="assets/logo.svg" width="32" align="absmiddle" alt="AppRoute logo" /> AppRoute

Route specific Windows apps (Discord, OBS, games, browsers) through any secondary network adapter (Ethernet, USB-to-LAN, hotspot, VPN adapter, or phone tethering) while keeping everything else on your main connection.

![AppRoute Connections](assets/dashboard.png)

## What it does

- **Per-app split routing:** Uses `sing-box` (`gvisor` TUN) with DNS hijacking and no Electron or Node.js overhead.
- **Multi-network priority & failover:** Add multiple secondary adapters in `#1, #2` priority order, with toggleable **Auto-Switch** or manual pinning.
- **Per-app fallback or strict lock:** Choose whether an app falls back to your main internet or blocks traffic when its target adapter disconnects.
- **Live reachability & Ping Guard:** Verifies real internet (`1.1.1.1:443`) on each adapter before switching, and warns or switches when latency spikes above your threshold.
- **Usage charts & metered limits:** Tracks per-app and per-network usage (`Today`, `7 Days`, `Month`, `Year`, `All Time`) with optional daily/weekly/monthly data caps (per network, per app, or per app on a specific network).
- **Web UI & native tray:** Manage everything at `http://127.0.0.1:9091/` (Dark/Light mode) or from the `SplitRouterTray.exe` system tray icon with Windows notifications.
- **Clean uninstall:** Backs up Windows adapter metrics, IPv6 bindings, and policies to `windows-undo.json` and restores them on uninstall.

![AppRoute Usage & Limits](assets/usage.png)

## Install (Windows 10/11)

1. Download `AppRoute-win-x64.zip` from [Releases](https://github.com/Ananas0dev/split-router/releases) and unzip it.
2. Put `sing-box.exe` from [sing-box releases](https://github.com/SagerNet/sing-box/releases) in the folder (or let the installer prompt to download pinned `v1.13.16` with SHA-256 check).
3. Double-click **`Install.bat`**.

## Uninstall

Double-click **`Uninstall.bat`** to remove the startup tasks and restore your original Windows adapter metrics and policies from `windows-undo.json`.

## License

MIT (`LICENSE`). `sing-box` is GPL-3.0 by SagerNet and is downloaded separately.
