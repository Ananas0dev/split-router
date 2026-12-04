$ErrorActionPreference = "SilentlyContinue"

$createdNew = $false
$script:watcherMutex = New-Object System.Threading.Mutex($true, "Local\AppRouteWatcherSingleInstance", [ref]$createdNew)
if (-not $createdNew) { exit 0 }

$BaseDir    = $PSScriptRoot
$SingBoxExe = Join-Path $BaseDir "sing-box.exe"
$ConfigPath = Join-Path $BaseDir "discord-usb.json"
$UiScript   = Join-Path $BaseDir "ui-server.ps1"
$UsagePath  = Join-Path $BaseDir "usage.json"

. (Join-Path $BaseDir "config-gen.ps1")

function Ensure-SingBox {
    param($Settings)
    if (-not (Get-Process -Name "sing-box" -ErrorAction SilentlyContinue)) {
        Update-SingBoxConfig -BaseDir $BaseDir | Out-Null
        if (Test-Path $SingBoxExe) {
            Write-RouterLog "Starting sing-box.exe with $ConfigPath" "INFO" $BaseDir
            Start-Process -FilePath $SingBoxExe -ArgumentList "run -c `"$ConfigPath`"" -WorkingDirectory $BaseDir -WindowStyle Hidden
            # Ping Guard Advisor (for auto, auto:*, and prefer-main apps when 2+ routes have latency readings)
    $adviceList = @()
    $latProps = if ($usage.latencies) { $usage.latencies.PSObject.Properties } else { @() }
    if ($latProps.Count -ge 2) {
        $bestLat = ($latProps | Sort-Object Value | Select-Object -First 1)
        foreach ($app in $settings.apps) {
            if (-not $app.enabled -or [int]$app.pingThresholdMs -le 0) { continue }
            $m = if ($app.mode) { [string]$app.mode } else { "auto" }
            if ($m -ne "auto" -and $m -ne "prefer-main" -and $m -notlike "auto:*") { continue }

            $curOut = switch -Wildcard ($m) {
                "auto"        { if ($currentState) { $currentState } else { "wifi-out" } }
                "prefer-main" { $preferMainState }
                "auto:*"      { $dId = $m.Substring(5); if ($perDriverState[$dId]) { $perDriverState[$dId] } else { "wifi-out" } }
            }
            $curLatProp = $latProps | Where-Object { $_.Name -eq $curOut } | Select-Object -First 1
            if ($curLatProp -and $bestLat -and ($curLatProp.Value -gt [int]$app.pingThresholdMs) -and ($bestLat.Name -ne $curOut) -and (($curLatProp.Value - $bestLat.Value) -ge 20)) {
                if ($app.pingAction -eq "auto-switch") {
                    try {
                        if ($m -eq "prefer-main") {
                            Set-AutoRoute -SelectorTag "prefer-main-route" -TargetOutbound $bestLat.Name -MatchMode "prefer-main" -Settings $settings
                            $preferMainState = $bestLat.Name
                        } elseif ($m -eq "auto") {
                            Set-AutoRoute -SelectorTag "discord-route" -TargetOutbound $bestLat.Name -MatchMode "auto" -Settings $settings
                            $currentState = $bestLat.Name
                        }
                        Write-RouterLog "Ping Guard auto-switched $($app.name) -> $($bestLat.Name) ($($curLatProp.Value)ms > $($app.pingThresholdMs)ms; best=$($bestLat.Value)ms)" "WARN" $BaseDir
                    } catch {}
                } else {
                    $adviceList += [PSCustomObject]@{
                        app         = [string]$app.name
                        currentOut  = $curOut
                        currentMs   = [int]$curLatProp.Value
                        bestOut     = [string]$bestLat.Name
                        bestMs      = [int]$bestLat.Value
                        thresholdMs = [int]$app.pingThresholdMs
                    }
                }
            } elseif ($m -eq "prefer-main" -and $preferMainState -ne "wifi-out") {
                # Return prefer-main apps back to Main Internet when Wi-Fi ping recovers below threshold
                $wifiLat = $latProps | Where-Object { $_.Name -eq "wifi-out" } | Select-Object -First 1
                if ($wifiLat -and $wifiLat.Value -le ([int]$app.pingThresholdMs - 15)) {
                    try {
                        Set-AutoRoute -SelectorTag "prefer-main-route" -TargetOutbound "wifi-out" -MatchMode "prefer-main" -Settings $settings
                        $preferMainState = "wifi-out"
                        Write-RouterLog "Wi-Fi ping recovered ($($wifiLat.Value)ms); returned $($app.name) -> wifi-out" "INFO" $BaseDir
                    } catch {}
                }
            }
        }
    }
    $usage.pingAdvice = $adviceList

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

function Get-ProxyDelayMs {
    param(
        [string]$OutboundId,
        [int]$ApiPort = 9090,
        [int]$TimeoutMs = 2000
    )
    if ([string]::IsNullOrWhiteSpace($OutboundId)) { return $null }
    try {
        $url = "http://127.0.0.1:$ApiPort/proxies/$OutboundId/delay?timeout=$TimeoutMs&url=http://cp.cloudflare.com/generate_204"
        $res = Invoke-RestMethod -Method Get -Uri $url -TimeoutSec ([Math]::Ceiling($TimeoutMs / 1000.0) + 1)
        if ($res -and $res.delay -gt 0) { return [int]$res.delay }
    } catch {}
    return $null
}

function Test-InterfaceInternet {
    param(
        [string]$OutboundId,
        [int]$ApiPort = 9090,
        [int]$InterfaceIndex,
        [string]$ProbeHost = "1.1.1.1",
        [int]$ProbePort = 443,
        [int]$TimeoutMs = 1500
    )
    # Prefer sing-box's Clash API delay test so tun0 does not hijack the probe onto Wi-Fi
    if (-not [string]::IsNullOrWhiteSpace($OutboundId)) {
        $d = Get-ProxyDelayMs -OutboundId $OutboundId -ApiPort $ApiPort -TimeoutMs $TimeoutMs
        return ($null -ne $d)
    }

    $ipObj = Get-NetIPAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -and $_.IPAddress -notlike "169.254.*" } |
        Select-Object -First 1
    if (-not $ipObj) { return $false }

    $client = $null
    try {
        $localEp = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($ipObj.IPAddress), 0)
        $client = New-Object System.Net.Sockets.TcpClient($localEp)
        $ar = $client.BeginConnect($ProbeHost, $ProbePort, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if (-not $ok) { return $false }
        $client.EndConnect($ar)
        return $client.Connected
    } catch {
        return $false
    } finally {
        if ($client) { $client.Dispose() }
    }
}

function Test-DriverAdapter {
    param($Driver, $Settings)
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

    if (-not $nic) {
        return @{ connected = $false; probeOk = $false }
    }

    Backup-AdapterState -Adapter $nic -BaseDir $BaseDir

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

    $hasGw = [bool](Get-NetRoute -InterfaceIndex $nic.ifIndex -DestinationPrefix "0.0.0.0/0")
    if (-not $hasGw) {
        return @{ connected = $true; probeOk = $false }
    }

    $probeOk = Test-InterfaceInternet -OutboundId ([string]$Driver.id) -ApiPort ([int]$Settings.apiPort) -InterfaceIndex $nic.ifIndex -ProbeHost $Settings.probeHost -ProbePort ([int]$Settings.probePort) -TimeoutMs ([int]$Settings.probeTimeoutMs)
    return @{ connected = $true; probeOk = $probeOk }
}

function Load-UsageState {
    if (Test-Path $UsagePath) {
        try {
            $u = Get-Content -Raw -Path $UsagePath | ConvertFrom-Json
            if (-not $u.byDriver)    { $u | Add-Member -NotePropertyName "byDriver"    -NotePropertyValue ([PSCustomObject]@{}) -Force }
            if (-not $u.byAppDriver) { $u | Add-Member -NotePropertyName "byAppDriver" -NotePropertyValue ([PSCustomObject]@{}) -Force }
            if (-not $u.history) {
                $hist = [PSCustomObject]@{}
                $priorMonthBytes = [int64]$u.monthlyBytes - [int64]$u.dailyBytes
                if ($priorMonthBytes -gt 0) {
                    $yest = (Get-Date).AddDays(-1).ToString("yyyy-MM-dd")
                    $yBucket = [PSCustomObject]@{ "Discord.exe|phone-out" = $priorMonthBytes }
                    $hist | Add-Member -NotePropertyName $yest -NotePropertyValue $yBucket -Force
                }
                if ($u.date -and $u.byAppDriver -and $u.byAppDriver.PSObject.Properties.Count -gt 0) {
                    $dayBucket = [PSCustomObject]@{}
                    foreach ($p in $u.byAppDriver.PSObject.Properties) {
                        $dayBucket | Add-Member -NotePropertyName $p.Name -NotePropertyValue ([int64]$p.Value) -Force
                    }
                    $hist | Add-Member -NotePropertyName ([string]$u.date) -NotePropertyValue $dayBucket -Force
                }
                $u | Add-Member -NotePropertyName "history" -NotePropertyValue $hist -Force
            }
            if (-not $u.allTime) {
                $at = [PSCustomObject]@{}
                $priorMonthBytes = [int64]$u.monthlyBytes - [int64]$u.dailyBytes
                if ($priorMonthBytes -gt 0) {
                    $at | Add-Member -NotePropertyName "Discord.exe|phone-out" -NotePropertyValue $priorMonthBytes -Force
                }
                if ($u.byAppDriver) {
                    foreach ($p in $u.byAppDriver.PSObject.Properties) {
                        Add-CounterValue -Container $at -Key $p.Name -Delta ([int64]$p.Value)
                    }
                }
                $u | Add-Member -NotePropertyName "allTime" -NotePropertyValue $at -Force
            }
            if (-not $u.ratesByDriver) { $u | Add-Member -NotePropertyName "ratesByDriver" -NotePropertyValue ([PSCustomObject]@{}) -Force }
            if (-not $u.capAlerts)     { $u | Add-Member -NotePropertyName "capAlerts"     -NotePropertyValue @() -Force }
            if (-not $u.planStatus)    { $u | Add-Member -NotePropertyName "planStatus"    -NotePropertyValue $null -Force }
            if (-not $u.latencies)     { $u | Add-Member -NotePropertyName "latencies"     -NotePropertyValue ([PSCustomObject]@{}) -Force }
            if (-not $u.pingAdvice)    { $u | Add-Member -NotePropertyName "pingAdvice"    -NotePropertyValue @() -Force }
            return $u
        } catch {}
    }
    return [PSCustomObject]@{
        date            = (Get-Date -Format "yyyy-MM-dd")
        month           = (Get-Date -Format "yyyy-MM")
        dailyBytes      = [int64]0
        monthlyBytes    = [int64]0
        rateBytesPerSec = [int64]0
        activeRoute     = "wifi-out"
        probeOk         = $false
        phoneConnected  = $false
        capReached      = $false
        byDriver        = [PSCustomObject]@{}
        byAppDriver     = [PSCustomObject]@{}
        history         = [PSCustomObject]@{}
        allTime         = [PSCustomObject]@{}
        ratesByDriver   = [PSCustomObject]@{}
        capAlerts       = @()
        planStatus      = $null
        latencies       = [PSCustomObject]@{}
        pingAdvice      = @()
    }
}

$script:connBytesMap = @{}
$script:connDownUpMap = @{}
$script:lastUsageSave = Get-Date
$script:lastPlanSync = Get-Date
$script:lastActiveCapsSig = ""

function Add-CounterValue {
    param($Container, [string]$Key, [int64]$Delta)
    if ($Delta -le 0 -or [string]::IsNullOrWhiteSpace($Key)) { return }
    $props = $Container.PSObject.Properties.Name
    if ($props -contains $Key) {
        $Container.$Key = [int64]$Container.$Key + $Delta
    } else {
        $Container | Add-Member -NotePropertyName $Key -NotePropertyValue $Delta -Force
    }
}

function Get-PeriodBytes {
    param($Usage, [string]$Period, [string]$MatchApp = "", [string]$MatchDriver = "")
    $sum = [int64]0
    if ($Period -eq "all") {
        foreach ($p in $Usage.allTime.PSObject.Properties) {
            $parts = $p.Name -split '\|', 2
            $a = $parts[0]; $d = if ($parts.Count -gt 1) { $parts[1] } else { "wifi-out" }
            if ($MatchApp -and $a -ine $MatchApp) { continue }
            if ($MatchDriver -and $d -ine $MatchDriver) { continue }
            $sum += [int64]$p.Value
        }
        return $sum
    }
    $now = Get-Date
    $todayStr = $now.ToString("yyyy-MM-dd")
    $monthPrefix = $now.ToString("yyyy-MM")
    $yearPrefix = $now.ToString("yyyy-")
    $weekMin = $now.AddDays(-6).ToString("yyyy-MM-dd")

    foreach ($dayProp in $Usage.history.PSObject.Properties) {
        $dKey = $dayProp.Name
        $matchDate = switch ($Period) {
            "day"   { $dKey -eq $todayStr }
            "week"  { $dKey -ge $weekMin -and $dKey -le $todayStr }
            "month" { $dKey.StartsWith($monthPrefix) }
            "year"  { $dKey.StartsWith($yearPrefix) }
            default { $dKey -eq $todayStr }
        }
        if (-not $matchDate -or -not $dayProp.Value) { continue }
        foreach ($p in $dayProp.Value.PSObject.Properties) {
            $parts = $p.Name -split '\|', 2
            $a = $parts[0]; $d = if ($parts.Count -gt 1) { $parts[1] } else { "wifi-out" }
            if ($MatchApp -and $a -ine $MatchApp) { continue }
            if ($MatchDriver -and $d -ine $MatchDriver) { continue }
            $sum += [int64]$p.Value
        }
    }
    return $sum
}

function Update-UsageTracking {
    param(
        $Usage,
        $Settings,
        [string]$ActiveRoute,
        [bool]$PhoneConnected,
        [bool]$ProbeOk
    )
    $today = Get-Date -Format "yyyy-MM-dd"
    $thisMonth = Get-Date -Format "yyyy-MM"
    if ($Usage.date -ne $today) {
        $Usage.date = $today
        $Usage.dailyBytes = [int64]0
        $Usage.byDriver = [PSCustomObject]@{}
        $Usage.byAppDriver = [PSCustomObject]@{}
        # Prune history older than 370 days while keeping allTime intact
        $cutoff = (Get-Date).AddDays(-370).ToString("yyyy-MM-dd")
        foreach ($oldKey in @($Usage.history.PSObject.Properties.Name)) {
            if ($oldKey -lt $cutoff) { $Usage.history.PSObject.Properties.Remove($oldKey) }
        }
    }
    if ($Usage.month -ne $thisMonth) {
        $Usage.month = $thisMonth
        $Usage.monthlyBytes = [int64]0
    }
    if (-not ($Usage.history.PSObject.Properties.Name -contains $today)) {
        $Usage.history | Add-Member -NotePropertyName $today -NotePropertyValue ([PSCustomObject]@{}) -Force
    }
    $todayBucket = $Usage.history.$today

    $apiBase = "http://127.0.0.1:$($Settings.apiPort)"
    $deltaSecondary = [int64]0
    $deltaAny = [int64]0
    $seenIds = @{}
    $drvDown = @{}
    $drvUp = @{}

    try {
        $resp = Invoke-RestMethod -Method Get -Uri "$apiBase/connections" -TimeoutSec 2
        foreach ($c in $resp.connections) {
            $id = [string]$c.id
            $chains = @($c.chains)
            $outbound = ($chains | Where-Object { $_ -and $_ -ne "discord-route" -and $_ -notlike "auto-*" } | Select-Object -First 1)
            if (-not $outbound) { $outbound = "wifi-out" }

            $proc = [string]$c.metadata.process
            $path = [string]$c.metadata.processPath
            $appName = if ($proc) { $proc } elseif ($path) { Split-Path $path -Leaf } else { "(system)" }

            $seenIds[$id] = $true
            $curDown = [int64]$c.download
            $curUp   = [int64]$c.upload
            $total   = $curDown + $curUp
            $prev    = if ($script:connBytesMap.ContainsKey($id)) { [int64]$script:connBytesMap[$id] } else { [int64]0 }
            $delta   = if ($total -gt $prev) { $total - $prev } else { [int64]0 }
            $script:connBytesMap[$id] = $total

            if ($script:connDownUpMap.ContainsKey($id)) {
                $prevDU = $script:connDownUpMap[$id]
                $dDown = if ($curDown -gt $prevDU[0]) { $curDown - $prevDU[0] } else { [int64]0 }
                $dUp   = if ($curUp -gt $prevDU[1])   { $curUp - $prevDU[1] }   else { [int64]0 }
            } else {
                $dDown = [int64]0; $dUp = [int64]0
            }
            $script:connDownUpMap[$id] = @($curDown, $curUp)
            $drvDown[$outbound] = ([int64]$drvDown[$outbound]) + $dDown
            $drvUp[$outbound]   = ([int64]$drvUp[$outbound]) + $dUp

            if ($delta -gt 0) {
                $deltaAny += $delta
                $pairKey = "$appName|$outbound"
                Add-CounterValue -Container $Usage.byDriver -Key $outbound -Delta $delta
                Add-CounterValue -Container $Usage.byAppDriver -Key $pairKey -Delta $delta
                Add-CounterValue -Container $todayBucket -Key $pairKey -Delta $delta
                Add-CounterValue -Container $Usage.allTime -Key $pairKey -Delta $delta
                if ($outbound -ne "wifi-out") {
                    $deltaSecondary += $delta
                }
            }
        }
        foreach ($k in @($script:connBytesMap.Keys)) {
            if (-not $seenIds.ContainsKey($k)) {
                $script:connBytesMap.Remove($k)
                $script:connDownUpMap.Remove($k)
            }
        }
    } catch {}

    $ratesObj = [PSCustomObject]@{}
    $allDrvKeys = @("wifi-out") + @($Settings.drivers | ForEach-Object { [string]$_.id }) + @($drvDown.Keys) | Select-Object -Unique
    foreach ($dk in $allDrvKeys) {
        if ([string]::IsNullOrWhiteSpace($dk)) { continue }
        $ratesObj | Add-Member -NotePropertyName $dk -NotePropertyValue ([PSCustomObject]@{
            downBps = [int64](([int64]$drvDown[$dk]) / 2)
            upBps   = [int64](([int64]$drvUp[$dk]) / 2)
        }) -Force
    }
    $Usage.ratesByDriver = $ratesObj

    $Usage.dailyBytes = [int64]$Usage.dailyBytes + $deltaSecondary
    $Usage.monthlyBytes = [int64]$Usage.monthlyBytes + $deltaSecondary
    $Usage.rateBytesPerSec = [int64]($deltaSecondary / 2)
    $Usage.activeRoute = $ActiveRoute
    $Usage.phoneConnected = $PhoneConnected
    $Usage.probeOk = $ProbeOk

    $dailyCapBytes = if ($Settings.DailyCapMB -gt 0) { [int64]$Settings.DailyCapMB * 1MB } else { 0 }
    $monthlyCapBytes = if ($Settings.MonthlyCapMB -gt 0) { [int64]$Settings.MonthlyCapMB * 1MB } else { 0 }
    $capHit = (($dailyCapBytes -gt 0) -and ($Usage.dailyBytes -ge $dailyCapBytes)) -or
              (($monthlyCapBytes -gt 0) -and ($Usage.monthlyBytes -ge $monthlyCapBytes))

    # Evaluate granular dataCaps (driver overall, app overall, or app on driver)
    $cappedDrvs = @{}
    $blockedApps = @()
    $fallbackApps = @()
    $alerts = @()
    foreach ($cap in @($Settings.dataCaps)) {
        if (-not $cap.enabled -or [double]$cap.limitMB -le 0) { continue }
        $scope = [string]$cap.scope
        $cApp = if ($scope -in @("app", "app-driver")) { [string]$cap.app } else { "" }
        $cDrv = if ($scope -in @("driver", "app-driver")) { [string]$cap.driver } else { "" }
        $period = if ($cap.period) { [string]$cap.period } else { "day" }
        $used = Get-PeriodBytes -Usage $Usage -Period $period -MatchApp $cApp -MatchDriver $cDrv
        $limitBytes = [int64]([double]$cap.limitMB * 1MB)
        if ($used -ge $limitBytes) {
            $alerts += [PSCustomObject]@{
                id      = [string]$cap.id
                scope   = $scope
                app     = $cApp
                driver  = $cDrv
                period  = $period
                onLimit = [string]$cap.onLimit
                used    = $used
                limit   = $limitBytes
            }
            if ($cap.onLimit -eq "block" -and $cApp) {
                $blockedApps += $cApp
            } elseif ($cap.onLimit -eq "fallback") {
                if ($scope -eq "driver" -and $cDrv) {
                    $cappedDrvs[$cDrv] = $true
                    if ($cDrv -eq "phone-out") { $capHit = $true }
                } elseif ($cApp) {
                    $fallbackApps += $cApp
                }
            }
        }
    }
    $Usage.capReached = $capHit
    $Usage.capAlerts = $alerts

    # Evaluate ISP Plan Budget (Daily / Weekly / Monthly division + soft buffer + hard limit)
    $pb = $Settings.planBudget
    if ($pb -and $pb.enabled) {
        $pDrv = [string]$pb.driver
        $drvDelta = [int64]$drvDown[$pDrv] + [int64]$drvUp[$pDrv]
        $needSettingsSave = $false

        if ($pb.lastSyncDate -and $pb.lastSyncDate -ne $today) {
            try {
                $daysElapsed = [Math]::Max(1, ([DateTime]::ParseExact($today, "yyyy-MM-dd", $null) - [DateTime]::ParseExact([string]$pb.lastSyncDate, "yyyy-MM-dd", $null)).Days)
                $pb.currentDay = [Math]::Min([int]$pb.planDays, [int]$pb.currentDay + $daysElapsed)
                $pb.lastSyncDate = $today
                $needSettingsSave = $true
            } catch {}
        }

        if ($drvDelta -gt 0) {
            $pb.remainingGB = [Math]::Max(0, [Math]::Round(([double]$pb.remainingGB - ($drvDelta / 1GB)), 6))
            if (((Get-Date) - $script:lastPlanSync).TotalSeconds -ge 30) {
                $needSettingsSave = $true
            }
        }
        if ($needSettingsSave) {
            Save-RouterSettings -Settings $Settings -BaseDir $BaseDir
            $script:lastPlanSync = Get-Date
        }

        $daysLeft = [Math]::Max(1, [int]$pb.planDays - [int]$pb.currentDay + 1)
        $usedToday = Get-PeriodBytes -Usage $Usage -Period "day" -MatchDriver $pDrv
        $usedWeek  = Get-PeriodBytes -Usage $Usage -Period "week" -MatchDriver $pDrv
        $usedMonth = Get-PeriodBytes -Usage $Usage -Period "month" -MatchDriver $pDrv

        $remBytes = [double]$pb.remainingGB * 1GB
        $startOfDayBytes = $remBytes + $usedToday
        $dailyShare = $startOfDayBytes / $daysLeft
        $weeklyShare = $dailyShare * [Math]::Min(7, $daysLeft)
        $softMult = 1.0 + ([double]$pb.softBufferPct / 100.0)

        $dailySoft  = [int64]($dailyShare * $softMult)
        $weeklySoft = [int64]($weeklyShare * $softMult)
        $dailyHard  = if ([double]$pb.hardDailyLimitGB -gt 0)   { [int64]([double]$pb.hardDailyLimitGB * 1GB) }   else { $dailySoft }
        $weeklyHard = if ([double]$pb.hardWeeklyLimitGB -gt 0)  { [int64]([double]$pb.hardWeeklyLimitGB * 1GB) }  else { $weeklySoft }
        $monthHard  = if ([double]$pb.hardMonthlyLimitGB -gt 0) { [int64]([double]$pb.hardMonthlyLimitGB * 1GB) } else { [int64]0 }

        $hardHit = ($remBytes -le 0) -or
                   ($dailyHard -gt 0 -and $usedToday -ge $dailyHard) -or
                   ($weeklyHard -gt 0 -and $usedWeek -ge $weeklyHard) -or
                   ($monthHard -gt 0 -and $usedMonth -ge $monthHard)
        $softHit = ($usedToday -ge $dailyShare) -or ($usedWeek -ge $weeklyShare)
        $pace = if ($hardHit) { "hard" } elseif ($softHit) { "soft" } else { "ok" }

        if ($hardHit) {
            if ($pb.onHardLimit -eq "fallback") {
                $cappedDrvs[$pDrv] = $true
                if ($pDrv -eq "phone-out") { $Usage.capReached = $true }
            }
            $alerts += [PSCustomObject]@{
                id      = "plan-hard"
                scope   = "driver"
                app     = ""
                driver  = $pDrv
                period  = "plan"
                onLimit = [string]$pb.onHardLimit
                used    = $usedToday
                limit   = $dailyHard
            }
            $Usage.capAlerts = $alerts
        }

        $Usage.planStatus = [PSCustomObject]@{
            enabled          = $true
            driver           = $pDrv
            currentDay       = [int]$pb.currentDay
            planDays         = [int]$pb.planDays
            daysLeft         = $daysLeft
            remainingBytes   = [int64]$remBytes
            usedTodayBytes   = [int64]$usedToday
            usedWeekBytes    = [int64]$usedWeek
            usedMonthBytes   = [int64]$usedMonth
            dailyShareBytes  = [int64]$dailyShare
            weeklyShareBytes = [int64]$weeklyShare
            dailyHardBytes   = [int64]$dailyHard
            weeklyHardBytes  = [int64]$weeklyHard
            monthHardBytes   = [int64]$monthHard
            pace             = $pace
        }
    } else {
        $Usage.planStatus = $null
    }

    $script:cappedDriversMap = $cappedDrvs

    $sig = "B:" + (($blockedApps | Sort-Object -Unique) -join ",") + "|F:" + (($fallbackApps | Sort-Object -Unique) -join ",")
    if ($sig -ne $script:lastActiveCapsSig) {
        $script:lastActiveCapsSig = $sig
        $acPath = Join-Path $BaseDir "active-caps.json"
        Write-Utf8NoBom -Path $acPath -Content (@{
            blockedApps  = @($blockedApps | Select-Object -Unique)
            fallbackApps = @($fallbackApps | Select-Object -Unique)
        } | ConvertTo-Json -Depth 3)
        $cfgPath = Update-SingBoxConfig -BaseDir $BaseDir
        Get-Process -Name "sing-box" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 350
        if (Test-Path $SingBoxExe) {
            Start-Process -FilePath $SingBoxExe -ArgumentList "run -c `"$cfgPath`"" -WorkingDirectory $BaseDir -WindowStyle Hidden
            Write-RouterLog "Applied metered data limit rule change ($sig)" "WARN" $BaseDir
        }
    }

    $now = Get-Date
    if ($deltaAny -gt 0 -or (($now - $script:lastUsageSave).TotalSeconds -ge 6)) {
        Write-Utf8NoBom -Path $UsagePath -Content ($Usage | ConvertTo-Json -Depth 6)
        $script:lastUsageSave = $now
    }
    return $Usage
}

function Set-AutoRoute {
    param(
        [string]$SelectorTag = "discord-route",
        [string]$TargetOutbound,
        [string]$MatchMode = "auto",
        $Settings
    )
    $apiBase = "http://127.0.0.1:$($Settings.apiPort)"
    $body = "{`"name`":`"$TargetOutbound`"}"
    Invoke-RestMethod -Method Put -Uri "$apiBase/proxies/$SelectorTag" -ContentType "application/json" -Body $body | Out-Null

    $autoNames = @()
    foreach ($app in $Settings.apps) {
        if (-not $app.enabled) { continue }
        $m = if ($app.mode) { [string]$app.mode } else { "auto" }
        if ($m -eq $MatchMode) {
            $autoNames += $app.name
        }
    }

    $closed = 0
    if ($autoNames.Count -gt 0) {
        $conns = Invoke-RestMethod -Method Get -Uri "$apiBase/connections"
        foreach ($c in $conns.connections) {
            $proc = [string]$c.metadata.process
            $path = [string]$c.metadata.processPath
            $leaf = if ($path) { Split-Path $path -Leaf } else { "" }
            if (($autoNames -contains $proc) -or ($autoNames -contains $leaf)) {
                Invoke-RestMethod -Method Delete -Uri "$apiBase/connections/$($c.id)" | Out-Null
                $closed++
            }
        }
    }
    Write-RouterLog "Switched $SelectorTag -> $TargetOutbound (reset $closed active socket(s))" "INFO" $BaseDir
}

$settings = Get-RouterSettings -BaseDir $BaseDir
$priNic = Get-NetAdapter -Name $settings.primaryInterface -ErrorAction SilentlyContinue | Select-Object -First 1
if ($priNic) { Backup-AdapterState -Adapter $priNic -BaseDir $BaseDir }
$priMetric = if ($settings.primaryMetric) { [int]$settings.primaryMetric } else { 10 }
Set-NetIPInterface -InterfaceAlias $settings.primaryInterface -AddressFamily IPv4 -InterfaceMetric $priMetric

Write-RouterLog "SplitRouter watcher started in $BaseDir" "INFO" $BaseDir
Ensure-SingBox -Settings $settings
Ensure-UiServer -Settings $settings

$usage = Load-UsageState
$currentState = ""
$preferMainState = "wifi-out"
$probeFailCount = 0
$perDriverState = @{}
$lastLatencyCheck = [DateTime]::MinValue

while ($true) {
    $settings = Get-RouterSettings -BaseDir $BaseDir
    Ensure-SingBox -Settings $settings
    Ensure-UiServer -Settings $settings

    # Measure outbound latencies every ~6 seconds for Ping Guard & Advisor
    $nowTs = Get-Date
    if (($nowTs - $lastLatencyCheck).TotalSeconds -ge 6 -and (Get-Process -Name "sing-box" -ErrorAction SilentlyContinue)) {
        $latMap = [PSCustomObject]@{}
        $wDelay = Get-ProxyDelayMs -OutboundId "wifi-out" -ApiPort ([int]$settings.apiPort) -TimeoutMs 1800
        if ($null -ne $wDelay) { $latMap | Add-Member -NotePropertyName "wifi-out" -NotePropertyValue $wDelay -Force }
        foreach ($drv in $settings.drivers) {
            if (-not $drv.enabled) { continue }
            $dDelay = Get-ProxyDelayMs -OutboundId ([string]$drv.id) -ApiPort ([int]$settings.apiPort) -TimeoutMs 1800
            if ($null -ne $dDelay) { $latMap | Add-Member -NotePropertyName ([string]$drv.id) -NotePropertyValue $dDelay -Force }
        }
        $usage.latencies = $latMap
        $lastLatencyCheck = $nowTs
    }

    $priMetric = if ($settings.primaryMetric) { [int]$settings.primaryMetric } else { 10 }
    $priIf = Get-NetIPInterface -InterfaceAlias $settings.primaryInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue
    if ($priIf -and $priIf.InterfaceMetric -ne $priMetric) {
        Set-NetIPInterface -InterfaceAlias $settings.primaryInterface -AddressFamily IPv4 -InterfaceMetric $priMetric
    }

    $anyConnected = $false
    $anyProbeOk = $false
    $bestOutbound = "wifi-out"
    $driverProbeMap = @{}

    foreach ($drv in $settings.drivers) {
        if (-not $drv.enabled) { continue }
        $res = Test-DriverAdapter -Driver $drv -Settings $settings
        $drvIdStr = [string]$drv.id
        $isDrvCapped = $script:cappedDriversMap -and $script:cappedDriversMap[$drvIdStr]
        $driverProbeMap[$drvIdStr] = ([bool]$res.probeOk -and -not $isDrvCapped)
        if (-not $drv.autoDetect -or $isDrvCapped) { continue }
        if ($res.connected) { $anyConnected = $true }
        if ($res.probeOk -and -not $anyProbeOk) {
            $anyProbeOk = $true
            $bestOutbound = $drvIdStr
        }
    }

    $usage = Update-UsageTracking -Usage $usage -Settings $settings -ActiveRoute $(if ($currentState) { $currentState } else { "wifi-out" }) -PhoneConnected $anyConnected -ProbeOk $anyProbeOk

    $validTags = @("wifi-out") + @($settings.drivers | Where-Object { $_.enabled } | ForEach-Object { [string]$_.id })
    $manual = [string]$settings.manualRoute
    $autoEnabled = if ($null -eq $settings.autoSwitch) { $true } else { [bool]$settings.autoSwitch }

    if (-not $autoEnabled) {
        # Auto-plug detection disabled: hold user's manual selection without probing or switching
        $desired = if ($manual -and $manual -ne "auto" -and ($validTags -contains $manual)) { $manual } elseif ($currentState) { $currentState } else { "wifi-out" }
        $probeFailCount = 0
    } elseif ($manual -and $manual -ne "auto" -and ($validTags -contains $manual)) {
        $desired = $manual
        $probeFailCount = 0
    } elseif ($usage.capReached) {
        if ($currentState -ne "wifi-out") {
            Write-RouterLog "Data cap reached (daily=$([math]::Round($usage.dailyBytes/1MB,1))MB, monthly=$([math]::Round($usage.monthlyBytes/1MB,1))MB). Falling back to wifi-out." "WARN" $BaseDir
        }
        $desired = "wifi-out"
        $probeFailCount = 0
    } elseif ($anyProbeOk) {
        $probeFailCount = 0
        $desired = $bestOutbound
    } else {
        if ($currentState -and $currentState -ne "wifi-out" -and $anyConnected) {
            $probeFailCount++
            if ($probeFailCount -lt 2) {
                Write-RouterLog "Reachability probe failed ($probeFailCount/2) on $currentState; holding route for 1 more tick" "WARN" $BaseDir
                $desired = $currentState
            } else {
                Write-RouterLog "Reachability probe failed 2 consecutive times; failing back to wifi-out" "WARN" $BaseDir
                $desired = "wifi-out"
            }
        } else {
            $probeFailCount = 0
            $desired = "wifi-out"
        }
    }

    if ($desired -ne $currentState) {
        try {
            Set-AutoRoute -SelectorTag "discord-route" -TargetOutbound $desired -MatchMode "auto" -Settings $settings
            $currentState = $desired
            $usage.activeRoute = $currentState
            Write-Utf8NoBom -Path $UsagePath -Content ($usage | ConvertTo-Json -Depth 4)
        } catch {
            # API still starting up; retry on next tick
        }
    }

    # Update per-app dedicated auto-<driverId> selectors if autoSwitch is enabled
    if ($autoEnabled) {
        $usedAutoTargets = @($settings.apps | Where-Object { $_.enabled -and $_.mode -like "auto:*" } | ForEach-Object { $_.mode.Substring(5) } | Select-Object -Unique)
        foreach ($drvId in $usedAutoTargets) {
            $drvDesired = if (-not $usage.capReached -and $driverProbeMap[$drvId]) { $drvId } else { "wifi-out" }
            if ($perDriverState[$drvId] -ne $drvDesired) {
                try {
                    Set-AutoRoute -SelectorTag "auto-$drvId" -TargetOutbound $drvDesired -MatchMode "auto:$drvId" -Settings $settings
                    $perDriverState[$drvId] = $drvDesired
                } catch {}
            }
        }
    }
    # Ping Guard Advisor (for auto, auto:*, and prefer-main apps when 2+ routes have latency readings)
    $adviceList = @()
    $latProps = if ($usage.latencies) { $usage.latencies.PSObject.Properties } else { @() }
    if ($latProps.Count -ge 2) {
        $bestLat = ($latProps | Sort-Object Value | Select-Object -First 1)
        foreach ($app in $settings.apps) {
            if (-not $app.enabled -or [int]$app.pingThresholdMs -le 0) { continue }
            $m = if ($app.mode) { [string]$app.mode } else { "auto" }
            if ($m -ne "auto" -and $m -ne "prefer-main" -and $m -notlike "auto:*") { continue }

            $curOut = switch -Wildcard ($m) {
                "auto"        { if ($currentState) { $currentState } else { "wifi-out" } }
                "prefer-main" { $preferMainState }
                "auto:*"      { $dId = $m.Substring(5); if ($perDriverState[$dId]) { $perDriverState[$dId] } else { "wifi-out" } }
            }
            $curLatProp = $latProps | Where-Object { $_.Name -eq $curOut } | Select-Object -First 1
            if ($curLatProp -and $bestLat -and ($curLatProp.Value -gt [int]$app.pingThresholdMs) -and ($bestLat.Name -ne $curOut) -and (($curLatProp.Value - $bestLat.Value) -ge 20)) {
                if ($app.pingAction -eq "auto-switch") {
                    try {
                        if ($m -eq "prefer-main") {
                            Set-AutoRoute -SelectorTag "prefer-main-route" -TargetOutbound $bestLat.Name -MatchMode "prefer-main" -Settings $settings
                            $preferMainState = $bestLat.Name
                        } elseif ($m -eq "auto") {
                            Set-AutoRoute -SelectorTag "discord-route" -TargetOutbound $bestLat.Name -MatchMode "auto" -Settings $settings
                            $currentState = $bestLat.Name
                        }
                        Write-RouterLog "Ping Guard auto-switched $($app.name) -> $($bestLat.Name) ($($curLatProp.Value)ms > $($app.pingThresholdMs)ms; best=$($bestLat.Value)ms)" "WARN" $BaseDir
                    } catch {}
                } else {
                    $adviceList += [PSCustomObject]@{
                        app         = [string]$app.name
                        currentOut  = $curOut
                        currentMs   = [int]$curLatProp.Value
                        bestOut     = [string]$bestLat.Name
                        bestMs      = [int]$bestLat.Value
                        thresholdMs = [int]$app.pingThresholdMs
                    }
                }
            } elseif ($m -eq "prefer-main" -and $preferMainState -ne "wifi-out") {
                # Return prefer-main apps back to Main Internet when Wi-Fi ping recovers below threshold
                $wifiLat = $latProps | Where-Object { $_.Name -eq "wifi-out" } | Select-Object -First 1
                if ($wifiLat -and $wifiLat.Value -le ([int]$app.pingThresholdMs - 15)) {
                    try {
                        Set-AutoRoute -SelectorTag "prefer-main-route" -TargetOutbound "wifi-out" -MatchMode "prefer-main" -Settings $settings
                        $preferMainState = "wifi-out"
                        Write-RouterLog "Wi-Fi ping recovered ($($wifiLat.Value)ms); returned $($app.name) -> wifi-out" "INFO" $BaseDir
                    } catch {}
                }
            }
        }
    }
    $usage.pingAdvice = $adviceList

    Start-Sleep -Seconds 2
}
