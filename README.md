# <img src="assets/logo.svg" width="32" align="absmiddle" alt="AppRoute logo" /> AppRoute

Route specific Windows apps (Discord, OBS, browsers, etc.) over phone USB tethering or a second network adapter while keeping everything else on Wi-Fi or LAN.

![AppRoute Dashboard](assets/dashboard.png)

## Features

- Uses `sing-box` (`gvisor` TUN) with DNS hijacking — no Electron or Node.js.
- **Toggleable Auto-Plug Detection:** Switch automatically when your phone connects, or turn **Auto-Plug: OFF** in the UI/tray to switch manually anytime.
- **Reachability Probe:** Checks `1.1.1.1:443` via a TCP socket bound to `PhoneUSB` and waits for 2 consecutive failures before falling back to Wi-Fi.
- **Data Caps:** Tracks secondary adapter bytes in `usage.json` with optional `DailyCapMB` / `MonthlyCapMB` limits.
- **Tray Icon (`SplitRouterTray.exe`):**
  - **Green:** Selected apps routing via PhoneUSB
  - **Blue:** Routing via Primary (Wi-Fi/LAN)
  - **Amber:** Phone connected with no internet or data cap reached

## Install (Windows 10/11)

### Option 1: Release ZIP (Recommended — no Git needed)
1. Download `AppRoute-win-x64.zip` from [Releases](https://github.com/Ananas0dev/split-router/releases) and extract it (for example to `C:\Tools\AppRoute`).
2. Put `sing-box.exe` from [sing-box releases](https://github.com/SagerNet/sing-box/releases) in the folder (or let the installer prompt to fetch pinned `v1.13.16` with SHA-256 verification).
3. Double-click **`Install.bat`**.

### Option 2: From Source
```powershell
git clone https://github.com/Ananas0dev/split-router.git "$env:USERPROFILE\AppRoute"
```
Then double-click **`Install.bat`** inside the folder.

## What `Install.bat` Changes (and Reverts)

- Registers `DiscordAutoRouter` (watcher + `sing-box.exe`) and `SplitRouterTray` scheduled tasks at logon.
- Optionally sets `WcmSvc\fMinimizeConnections = 0` (with prompt) and adjusts adapter IPv4 metrics / IPv6 on `PhoneUSB`, saving prior values to `windows-undo.json`.
- Double-click **`Uninstall.bat`** anytime to stop/remove the tasks and restore your original Windows settings from `windows-undo.json`.

## License

MIT (`LICENSE`). `sing-box` is GPL-3.0 by SagerNet and is downloaded separately.
