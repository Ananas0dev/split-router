# <img src="assets/logo.svg" width="32" align="absmiddle" alt="AppRoute logo" /> AppRoute

Route specific Windows apps (Discord, OBS, etc.) over phone USB tethering or a second network adapter while keeping everything else on Wi-Fi or LAN.

![AppRoute Dashboard](assets/dashboard.png)

## Features

- Uses `sing-box` (`gvisor` TUN) with DNS hijacking — no Electron or Node.js.
- Checks real internet reachability on the phone adapter (`1.1.1.1:443` TCP probe) and waits for 2 failed checks before switching back to Wi-Fi.
- Tracks phone data usage in `usage.json` with optional `DailyCapMB` / `MonthlyCapMB` limits.
- Saves Windows network/policy changes to `windows-undo.json` so `uninstall.ps1` can restore them.
- Includes a Web UI (`http://127.0.0.1:9091/`) and a native Windows tray icon (`SplitRouterTray.exe`).

## Install (Windows 10/11)

```powershell
git clone https://github.com/Ananas0dev/split-router.git "$env:USERPROFILE\split-router"
powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\split-router\install.ps1"
```

Put `sing-box.exe` from [sing-box releases](https://github.com/SagerNet/sing-box/releases) in the folder, or let `install.ps1` prompt to download pinned `v1.13.16` with SHA-256 verification.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1 -Restore
```

## License

MIT (`LICENSE`). `sing-box` is GPL-3.0 by SagerNet and is downloaded separately.
