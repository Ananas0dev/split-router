@echo off
setlocal
set BASE_DIR=%~dp0
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$p=9091; if (-not (Get-NetTCPConnection -LocalPort $p -State Listen -ErrorAction SilentlyContinue)) { Start-Process powershell.exe -ArgumentList '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"%BASE_DIR%ui-server.ps1\"' -WorkingDirectory '%BASE_DIR%' -WindowStyle Hidden; Start-Sleep -Seconds 1 }; Start-Process 'http://127.0.0.1:9091/'"
