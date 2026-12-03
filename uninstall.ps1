#Requires -Version 5.1
param(
    [switch]$Restore = $true
)

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    exit
}

$BaseDir = $PSScriptRoot
. (Join-Path $BaseDir "config-gen.ps1")

foreach ($t in @("DiscordAutoRouter", "SplitRouterTray")) {
    Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
}

Get-Process -Name "SplitRouterTray" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-Process -Name "sing-box" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

if ($Restore) {
    Restore-WindowsState -BaseDir $BaseDir
}

Write-Host "Stopped and removed SplitRouter tasks and restored Windows state." -ForegroundColor Green
