$ErrorActionPreference = "SilentlyContinue"

$BaseDir    = $PSScriptRoot
$SingBoxExe = Join-Path $BaseDir "sing-box.exe"
$ConfigPath = Join-Path $BaseDir "discord-usb.json"
$UiScript   = Join-Path $BaseDir "ui-server.ps1"

. (Join-Path $BaseDir "config-gen.ps1")

function Ensure-SingBox {
    param($Settings)
    if (-not (Get-Process -Name "sing-box" -ErrorAction SilentlyContinue)) {
        Update-SingBoxConfig -BaseDir $BaseDir | Out-Null
        if (Test-Path $SingBoxExe) {
            Write-RouterLog "Starting sing-box.exe with $ConfigPath" "INFO" $BaseDir
            Start-Process -FilePath $SingBoxExe -ArgumentList "run -c `"$ConfigPath`"" -WorkingDirectory $BaseDir -WindowStyle Hidden
            Start-Sleep -Seconds 2
        } else {
            Write-RouterLog "sing-box.exe not found at $SingBoxExe" "ERROR" $BaseDir
        }
    }
}

function Ensure-UiServer {
    param($Settings)
    $port = if ($Settings.uiPort) { [int]$Settings.uiPort } else { 9091 }
    $listening = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
    if (-not $listening -and (Test-Path $UiScript)) {
        Write-RouterLog "Starting Web UI server on http://127.0.0.1:$port" "INFO" $BaseDir
        Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$UiScript`"" -WorkingDirectory $BaseDir -WindowStyle Hidden
    }
}

function Test-DriverAdapter {
    param($Driver)
    $targetName = [string]$Driver.interfaceName
    $pattern    = [string]$Driver.driverPattern
    $metric     = if ($Driver.metric) { [int]$Driver.metric } else { 100 }

    $nic = $null
    if (-not [string]::IsNullOrWhiteSpace($pattern)) {
        $nic = Get-NetAdapter | Where-Object {
            $_.Status -eq "Up" -and
            $_.InterfaceDescription -match $pattern
        } | Select-Object -First 1

        if ($nic -and $nic.Name -ne $targetName) {
            $conflict = Get-NetAdapter -Name $targetName -ErrorAction SilentlyContinue
            if ($conflict -and $conflict.ifIndex -ne $nic.ifIndex -and $conflict.InterfaceDescription -notmatch $pattern) {
                $fallbackName = if (Get-NetAdapter -Name "Ethernet" -ErrorAction SilentlyContinue) { "Ethernet-Onboard" } else { "Ethernet" }
                Write-RouterLog "Renaming conflicting adapter '$($conflict.Name)' ($($conflict.InterfaceDescription)) to '$fallbackName'" "WARN" $BaseDir
                Rename-NetAdapter -Name $conflict.Name -NewName $fallbackName
            }
            Write-RouterLog "Renaming detected adapter '$($nic.Name)' ($($nic.InterfaceDescription)) to '$targetName'" "INFO" $BaseDir
            Rename-NetAdapter -Name $nic.Name -NewName $targetName
            $nic = Get-NetAdapter -Name $targetName -ErrorAction SilentlyContinue
        }
    } else {
        $nic = Get-NetAdapter -Name $targetName -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" } | Select-Object -First 1
    }

    if (-not $nic) { return $false }

    $ipIf = Get-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4
    if ($ipIf -and $ipIf.InterfaceMetric -ne $metric) {
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -InterfaceMetric $metric
    }
    if ($Driver.disableIpv6) {
        $v6 = Get-NetAdapterBinding -Name $nic.Name -ComponentID ms_tcpip6
        if ($v6 -and $v6.Enabled) {
            Disable-NetAdapterBinding -Name $nic.Name -ComponentID ms_tcpip6
        }
    }

    return [bool](Get-NetRoute -InterfaceIndex $nic.ifIndex -DestinationPrefix "0.0.0.0/0")
}

function Get-ActiveDriverOutbound {
    param($Settings)
    foreach ($drv in $Settings.drivers) {
        if (-not $drv.enabled -or -not $drv.autoDetect) { continue }
        if (Test-DriverAdapter -Driver $drv) {
            return [string]$drv.id
        }
    }
    return "wifi-out"
}

function Set-AutoRoute {
    param(
        [string]$TargetOutbound,
        $Settings
    )
    $apiBase = "http://127.0.0.1:$($Settings.apiPort)"
    $body = "{`"name`":`"$TargetOutbound`"}"
    Invoke-RestMethod -Method Put -Uri "$apiBase/proxies/discord-route" -ContentType "application/json" -Body $body | Out-Null

    $autoNames = @()
    foreach ($app in $Settings.apps) {
        if ($app.enabled -and ($app.mode -eq "auto" -or -not $app.mode)) {
            $autoNames += $app.name
        }
    }

    $conns = Invoke-RestMethod -Method Get -Uri "$apiBase/connections"
    $closed = 0
    foreach ($c in $conns.connections) {
        $proc = [string]$c.metadata.process
        $path = [string]$c.metadata.processPath
        $leaf = if ($path) { Split-Path $path -Leaf } else { "" }
        if (($autoNames -contains $proc) -or ($autoNames -contains $leaf)) {
            Invoke-RestMethod -Method Delete -Uri "$apiBase/connections/$($c.id)" | Out-Null
            $closed++
        }
    }
    Write-RouterLog "Switched discord-route -> $TargetOutbound (reset $closed active socket(s))" "INFO" $BaseDir
}

$settings = Get-RouterSettings -BaseDir $BaseDir
$priMetric = if ($settings.primaryMetric) { [int]$settings.primaryMetric } else { 10 }
Set-NetIPInterface -InterfaceAlias $settings.primaryInterface -AddressFamily IPv4 -InterfaceMetric $priMetric

Write-RouterLog "SplitRouter watcher started in $BaseDir" "INFO" $BaseDir
Ensure-SingBox -Settings $settings
Ensure-UiServer -Settings $settings

$currentState = ""

while ($true) {
    $settings = Get-RouterSettings -BaseDir $BaseDir
    Ensure-SingBox -Settings $settings

    $priMetric = if ($settings.primaryMetric) { [int]$settings.primaryMetric } else { 10 }
    $priIf = Get-NetIPInterface -InterfaceAlias $settings.primaryInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue
    if ($priIf -and $priIf.InterfaceMetric -ne $priMetric) {
        Set-NetIPInterface -InterfaceAlias $settings.primaryInterface -AddressFamily IPv4 -InterfaceMetric $priMetric
    }

    $validTags = @("wifi-out") + @($settings.drivers | Where-Object { $_.enabled } | ForEach-Object { [string]$_.id })
    $manual = [string]$settings.manualRoute
    if ($manual -and $manual -ne "auto" -and ($validTags -contains $manual)) {
        $desired = $manual
    } else {
        $desired = Get-ActiveDriverOutbound -Settings $settings
    }

    if ($desired -ne $currentState) {
        try {
            Set-AutoRoute -TargetOutbound $desired -Settings $settings
            $currentState = $desired
        } catch {
            # API still starting up; retry on next tick
        }
    }
    Start-Sleep -Seconds 2
}
