# SplitRouter

Route specific Windows apps (Discord, OBS, browsers, etc.) through your phone's USB tethering or any secondary network adapter while keeping everything else on Wi-Fi or LAN.

![SplitRouter Dashboard](assets/dashboard.png)

## How It Works

- **Headless `sing-box` + Wintun `gvisor` TUN:** Intercepts traffic with `auto_route`, `dns` + `hijack-dns`, and `find_process: true` (Portmaster-safe, no Electron or Node.js).
- **Active Internet Probe:** Checks `PhoneUSB` with a TCP socket bound strictly to the phone adapter's local IPv4 address (`1.1.1.1:443`, 1500 ms timeout) and requires 2 consecutive failed probes before failing back to `wifi-out`.
- **Metered Data Caps:** Tracks `phone-out` bytes in `usage.json` (resetting daily at midnight and monthly on the 1st) and falls back to `wifi-out` if `DailyCapMB` or `MonthlyCapMB` is hit.
- **Native System Tray (`SplitRouterTray.exe`):** Lightweight C# WinForms tray icon (`Green` = PhoneUSB, `Blue` = Wi-Fi, `Amber` = phone connected with no internet or cap hit) with live rate, daily/monthly MB usage, and mode switching.
- **Safe Windows Undo (`windows-undo.json`):** Backs up `WcmSvc\fMinimizeConnections`, adapter IPv4 metrics, and IPv6 bindings before modifying them so `uninstall.ps1` restores your exact prior state.

## Uses

- **Keep Discord voice clear while gaming or downloading:** Send `Discord.exe` over 4G/5G USB tethering so Steam/Battle.net downloads or Wi-Fi packet loss don't lag your call.
- **Zero-drop plug & unplug:** Plug in your phone and only the selected apps switch to `phone-out`. Unplug it and they fall back to `wifi-out` without touching other open connections.
- **Stream on a separate connection:** Route `obs64.exe` over a second adapter (USB-to-Ethernet, iPhone USB, or mobile hotspot) while your game stays on your main connection.

## Install (Windows 10/11)

1. Clone the repository:
   ```powershell
   git clone https://github.com/Ananas0dev/split-router.git "$env:USERPROFILE\split-router"
   ```
2. Place `sing-box.exe` in the folder (from [official sing-box releases](https://github.com/SagerNet/sing-box/releases)), or let `install.ps1` prompt you to fetch pinned `v1.13.16` with SHA-256 verification:
   ```powershell
   powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\split-router\install.ps1"
   ```

`install.ps1` compiles `tray\SplitRouterTray.cs` using built-in `csc.exe`, backs up Windows state to `windows-undo.json`, sets `fMinimizeConnections = 0`, registers the `DiscordAutoRouter` and `SplitRouterTray` logon tasks, and opens `http://127.0.0.1:9091/`.

## Configuration (`settings.json`)

| Key | Default | Description |
| --- | --- | --- |
| `primaryInterface` | `"Wi-Fi"` | Default fallback adapter (`wifi-out`) |
| `primaryMetric` | `10` | IPv4 metric for primary adapter |
| `DailyCapMB` / `MonthlyCapMB` | `0` | Metered cap in MB (`0` = unlimited) |
| `probeHost` / `probePort` / `probeTimeoutMs` | `1.1.1.1` / `443` / `1500` | Bound TCP reachability probe target |
| `drivers` | `[{ id: "phone-out", ... }]` | List of secondary/phone driver profiles |
| `apps` | `[{ name: "Discord.exe", mode: "auto" }]` | Per-app routing rules |

## Uninstall & Restore

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1 -Restore
```

## License

SplitRouter scripts, tray utility, and web UI are licensed under the **MIT License** (see `LICENSE`).  
`sing-box` is an external dependency licensed under **GPL-3.0** by SagerNet and is not bundled in this repository.
