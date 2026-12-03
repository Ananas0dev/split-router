#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Requesting Administrator privileges..." -ForegroundColor Yellow
    Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    exit
}

$BaseDir = $PSScriptRoot
$SingBoxExe = Join-Path $BaseDir "sing-box.exe"
$WatcherPath = Join-Path $BaseDir "watcher.ps1"
$TaskName = "DiscordAutoRouter"

Write-Host "=== SplitRouter Installer ===" -ForegroundColor Cyan

# 1. Download sing-box.exe if missing
if (-not (Test-Path $SingBoxExe)) {
    Write-Host "Downloading latest sing-box (windows-amd64)..." -ForegroundColor Yellow
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/SagerNet/sing-box/releases/latest" -Headers @{ "User-Agent" = "SplitRouter-Installer" }
    $asset = $release.assets | Where-Object { $_.name -match "windows-amd64\.zip$" } | Select-Object -First 1
    if (-not $asset) { throw "Could not find windows-amd64.zip in latest sing-box release." }

    $zipPath = Join-Path $env:TEMP $asset.name
    $extractDir = Join-Path $env:TEMP "sing-box-extract"
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath
    if (Test-Path $extractDir) { Remove-Item $extractDir -Recurse -Force }
    Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force
    $found = Get-ChildItem -Path $extractDir -Filter "sing-box.exe" -Recurse | Select-Object -First 1
    if (-not $found) { throw "sing-box.exe not found inside archive." }
    Copy-Item $found.FullName -Destination $SingBoxExe -Force
    Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
    Remove-Item $extractDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "Installed sing-box.exe ($($release.tag_name))" -ForegroundColor Green
} else {
    Write-Host "sing-box.exe already present." -ForegroundColor Green
}

# 2. Prevent Windows from disconnecting Wi-Fi when USB tethering / Ethernet connects
New-Item -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy" -Force | Out-Null
Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy" -Name "fMinimizeConnections" -Type DWord -Value 0
Write-Host "Configured Windows WcmSvc fMinimizeConnections = 0 (keeps Wi-Fi active)." -ForegroundColor Green

# 3. Register and start the Scheduled Task
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$WatcherPath`"" -WorkingDirectory $BaseDir
$trigger = New-ScheduledTaskTrigger -AtLogOn
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Days 0) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)

Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings | Out-Null

Get-Process -Name "sing-box" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 3

# 4. Create Desktop shortcut to Web UI
$shortcutPath = Join-Path ([Environment]::GetFolderPath("Desktop")) "SplitRouter Dashboard.url"
@"
[InternetShortcut]
URL=http://127.0.0.1:9091/
"@ | Set-Content -Path $shortcutPath -Encoding ASCII

Write-Host "SplitRouter is running! Opening http://127.0.0.1:9091/" -ForegroundColor Green
Start-Process "http://127.0.0.1:9091/"
