# SplitRouter

Route specific Windows apps (Discord, OBS, browsers, etc.) through your phone's USB tethering or a second network adapter while keeping everything else on Wi-Fi or LAN.

![SplitRouter Dashboard](assets/dashboard.png)

## Why / Use Cases

- **Keep Discord voice clear while gaming or downloading:** Send `Discord.exe` over 4G/5G USB tethering so Steam/Battle.net downloads or Wi-Fi packet loss don't lag your call.
- **Zero-drop plug & unplug:** Plug in your phone and only the selected apps switch to `phone-out`. Unplug it and they fall back to `wifi-out` without touching other open connections.
- **Stream on a separate connection:** Route `obs64.exe` over a second adapter (USB-to-Ethernet, mobile hotspot, or iPhone USB) while your game stays on your main connection.
- **Bypass ISP/Wi-Fi restrictions per app:** Keep work, games, or browsers on Wi-Fi and push only blocked or latency-sensitive apps through mobile data.

## Install (Windows 10/11)

1. Clone the repository:
   ```powershell
   git clone https://github.com/Ananas0dev/split-router.git "$env:USERPROFILE\split-router"
   ```
2. Place `sing-box.exe` in the folder (from [official sing-box releases](https://github.com/SagerNet/sing-box/releases)), or let `install.ps1` prompt you to fetch pinned `v1.13.16` with SHA-256 verification:
   ```powershell
   powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\split-router\install.ps1"
   ```

`install.ps1` will:
1. Check for `sing-box.exe` (never downloads silently; optional download is pinned to `v1.13.16` and verified against its SHA-256 hash).
2. Set `fMinimizeConnections = 0` so Windows doesn't disconnect Wi-Fi when you plug in USB tethering.
3. Register the `DiscordAutoRouter` startup task and open the dashboard at `http://127.0.0.1:9091/`.

## Dashboard (`http://127.0.0.1:9091/`)

- **Connections:** See every active app socket, its destination, outbound (`phone-out` or `wifi-out`), bandwidth, and kill individual connections.
- **Applications:** Add or remove `.exe` apps and set each to `Auto-Switch`, `Always Secondary`, or `Always Primary`.
- **Drivers & Adapters:** Pick your primary/secondary adapters, set IPv4 metrics, and choose a driver detection regex (Android/Samsung RNDIS, Apple iPhone USB, USB-to-Ethernet, or custom).
- **Logs:** View `logs/router.log` and `logs/sing-box.log`.

Open the dashboard anytime with `Start-UI.bat` or the Desktop shortcut.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```
