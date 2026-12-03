#Requires -Version 5.1
param(
    [switch]$DownloadSingBox,
    [switch]$SkipPolicy
)
$ErrorActionPreference = "Stop"

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Requesting Administrator privileges..." -ForegroundColor Yellow
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    if ($DownloadSingBox) { $argList += " -DownloadSingBox" }
    Start-Process powershell.exe -ArgumentList $argList -Verb RunAs
    exit
}

$BaseDir = $PSScriptRoot
$SingBoxExe = Join-Path $BaseDir "sing-box.exe"
$WatcherPath = Join-Path $BaseDir "watcher.ps1"
$TrayCs = Join-Path (Join-Path $BaseDir "tray") "SplitRouterTray.cs"
$TrayExe = Join-Path $BaseDir "SplitRouterTray.exe"
$TaskName = "DiscordAutoRouter"
$TrayTaskName = "SplitRouterTray"

. (Join-Path $BaseDir "config-gen.ps1")

# Pinned sing-box release and verified SHA-256 of sing-box.exe (v1.13.16 windows-amd64)
$PinnedVersion = "v1.13.16"
$PinnedUrl = "https://github.com/SagerNet/sing-box/releases/download/v1.13.16/sing-box-1.13.16-windows-amd64.zip"
$ExpectedExeSha256 = "BA6BB0C067F546A58B1D572E91CBBD082068CF52AED4FB58008678D19F1DBEB2"

Write-Host "=== SplitRouter Installer ===" -ForegroundColor Cyan

# 1. Check for sing-box.exe (never download silently without explicit consent + SHA-256 verification)
if (-not (Test-Path $SingBoxExe)) {
    $wingetCmd = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $DownloadSingBox) {
        Write-Host ""
        Write-Host "sing-box.exe was not found in $BaseDir." -ForegroundColor Yellow
        Write-Host "For your security, this installer does not download binaries automatically."
        Write-Host "Options:"
        Write-Host "  1) Download sing-box yourself from https://github.com/SagerNet/sing-box/releases and place sing-box.exe here."
        if ($wingetCmd) {
            Write-Host "  2) Install via winget: winget install SagerNet.SingBox"
        }
        Write-Host "  3) Download pinned $PinnedVersion now and verify SHA-256 ($ExpectedExeSha256)."
        $choice = Read-Host "Download pinned $PinnedVersion with SHA-256 verification now? [y/N]"
        if ($choice -notmatch '^(y|yes)$') {
            Write-Host "Aborted. Place sing-box.exe in $BaseDir and re-run install.ps1." -ForegroundColor Yellow
            exit 1
        }
    }

    $zipPath = Join-Path $env:TEMP "sing-box-$PinnedVersion-windows-amd64.zip"
    $extractDir = Join-Path $env:TEMP "sing-box-extract"
    try {
        Write-Host "Downloading pinned sing-box $PinnedVersion..." -ForegroundColor Yellow
        Invoke-WebRequest -Uri $PinnedUrl -OutFile $zipPath
        if (Test-Path $extractDir) { Remove-Item $extractDir -Recurse -Force }
        Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force

        $found = Get-ChildItem -Path $extractDir -Filter "sing-box.exe" -Recurse | Select-Object -First 1
        if (-not $found) { throw "sing-box.exe not found inside archive." }

        $actualHash = (Get-FileHash -Path $found.FullName -Algorithm SHA256).Hash
        if ($actualHash -ne $ExpectedExeSha256) {
            throw "SHA-256 mismatch! Expected $ExpectedExeSha256, got $actualHash. Aborting for safety."
        }

        Copy-Item $found.FullName -Destination $SingBoxExe -Force
        Write-Host "Verified SHA-256 and installed sing-box.exe ($PinnedVersion)." -ForegroundColor Green
    } finally {
        Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
        Remove-Item $extractDir -Recurse -Force -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "sing-box.exe already present." -ForegroundColor Green
}

# 2. Compile native C# System Tray utility (SplitRouterTray.exe)
if (Test-Path $TrayCs) {
    $csc = Join-Path $env:windir "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    $icoPath = Join-Path (Join-Path $BaseDir "assets") "approute.ico"
    if (Test-Path $csc) {
        $icoArg = if (Test-Path $icoPath) { "/win32icon:`"$icoPath`"" } else { "" }
        & $csc /nologo /target:winexe /optimize $icoArg /out:"$TrayExe" /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.Web.Extensions.dll "$TrayCs"
        Write-Host "Compiled SplitRouterTray.exe." -ForegroundColor Green
    }
}

# 3. Backup WcmSvc policy to windows-undo.json before setting fMinimizeConnections = 0 (optional)
if (-not $SkipPolicy) {
    $polChoice = Read-Host "Prevent Windows from auto-disconnecting Wi-Fi when USB tethering connects (sets WcmSvc fMinimizeConnections=0, backed up for uninstall)? [Y/n]"
    if ($polChoice -eq "" -or $polChoice -match '^(y|yes)$') {
        Backup-WcmPolicy -BaseDir $BaseDir
        New-Item -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy" -Force | Out-Null
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy" -Name "fMinimizeConnections" -Type DWord -Value 0
        Write-Host "Configured Windows WcmSvc fMinimizeConnections = 0 (backed up to windows-undo.json)." -ForegroundColor Green
    } else {
        Write-Host "Skipped WcmSvc policy change." -ForegroundColor Yellow
    }
}

# 4. Register and start DiscordAutoRouter (elevated watcher + sing-box)
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$WatcherPath`"" -WorkingDirectory $BaseDir
$trigger = New-ScheduledTaskTrigger -AtLogOn
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Days 0) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)

Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings | Out-Null

Get-Process -Name "sing-box" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $TaskName

# 5. Register and start SplitRouterTray (user-session tray icon)
if (Test-Path $TrayExe) {
    $trayAction = New-ScheduledTaskAction -Execute $TrayExe -WorkingDirectory $BaseDir
    $trayPrincipal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
    Unregister-ScheduledTask -TaskName $TrayTaskName -Confirm:$false -ErrorAction SilentlyContinue
    Register-ScheduledTask -TaskName $TrayTaskName -Action $trayAction -Trigger $trigger -Principal $trayPrincipal -Settings $settings | Out-Null
    Get-Process -Name "SplitRouterTray" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-ScheduledTask -TaskName $TrayTaskName
}

Start-Sleep -Seconds 3

# 6. Create Desktop shortcut to Web UI
$shortcutPath = Join-Path ([Environment]::GetFolderPath("Desktop")) "SplitRouter Dashboard.url"
@"
[InternetShortcut]
URL=http://127.0.0.1:9091/
"@ | Set-Content -Path $shortcutPath -Encoding ASCII

Write-Host "SplitRouter is running! Opening http://127.0.0.1:9091/" -ForegroundColor Green
Start-Process "http://127.0.0.1:9091/"
