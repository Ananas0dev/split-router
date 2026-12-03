# SplitRouter

Per-application split routing for Windows powered by **sing-box** + a zero-dependency PowerShell Web Dashboard.

Route specific apps (like `Discord.exe`, `obs64.exe`, etc.) over your **phone USB tethering** (or any secondary network driver) automatically when plugged in, while keeping **Wi-Fi / primary LAN** active and untouched for everything else.

## Features

- **Auto Phone Detection:** Watches for Android/Samsung USB RNDIS (`Remote NDIS|Samsung.*USB|Android`) or custom driver regexes, resolves adapter name conflicts automatically, sets low-priority IPv4 metric (`100`) on the phone adapter, disables IPv6 on it, and keeps Wi-Fi at metric `10`.
- **Zero-Drop Switching:** Flips the `discord-route` selector between `phone-out` and `wifi-out` and resets only the affected app sockets—games, browsers, and downloads stay on Wi-Fi without dropping.
- **Web Dashboard (`http://127.0.0.1:9091`):**
  - **Connections:** Live view of every active socket, its destination, rule, outbound (`phone-out` vs `wifi-out`), bandwidth, and a 1-click **Kill** button.
  - **Applications:** Add/remove `.exe` apps (with running-process autocomplete) and choose `Auto-Switch`, `Always Secondary`, or `Always Primary`.
  - **Drivers & Adapters:** Inspect all Windows network adapters, change primary/secondary adapter names & metrics, and pick driver detection presets (Android/Samsung USB, Apple iPhone USB, USB-to-Ethernet, or custom regex).
  - **Logs:** Live tail of `logs/router.log` and `logs/sing-box.log`.

## Fast Install (Windows 10/11)

1. Clone the repository:
   ```powershell
   git clone https://github.com/Ananas0dev/split-router.git C:\Tools\split-router
   cd C:\Tools\split-router
   ```
2. Run the installer (downloads `sing-box.exe`, configures Windows `fMinimizeConnections = 0` so Wi-Fi stays connected, registers the `DiscordAutoRouter` startup task, and opens the dashboard):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   ```

Or one-line PowerShell install:
```powershell
git clone https://github.com/Ananas0dev/split-router.git "$env:USERPROFILE\split-router"; powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\split-router\install.ps1"
```

## Dashboard & Uninstall

- **Open Dashboard:** Double-click `Start-UI.bat` or open `http://127.0.0.1:9091/` (also added to your Desktop).
- **Uninstall:** Run `powershell -ExecutionPolicy Bypass -File .\uninstall.ps1`.
