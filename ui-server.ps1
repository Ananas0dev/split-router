$ErrorActionPreference = "Stop"

$BaseDir    = $PSScriptRoot
$SingBoxExe = Join-Path $BaseDir "sing-box.exe"
$UiHtmlPath = Join-Path (Join-Path $BaseDir "ui") "index.html"

. (Join-Path $BaseDir "config-gen.ps1")

function Read-LogTail {
    param([string]$FilePath, [int]$Tail = 150)
    if (-not (Test-Path $FilePath)) { return @() }
    $fs = $null
    $sr = $null
    try {
        $fs = New-Object System.IO.FileStream($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
        $lines = New-Object System.Collections.Generic.List[string]
        while (-not $sr.EndOfStream) {
            $lines.Add($sr.ReadLine())
        }
        if ($lines.Count -le $Tail) { return $lines.ToArray() }
        return $lines.GetRange($lines.Count - $Tail, $Tail).ToArray()
    } catch {
        return @("[error reading log: $($_.Exception.Message)]")
    } finally {
        if ($sr) { $sr.Dispose() }
        if ($fs) { $fs.Dispose() }
    }
}

function Send-Response {
    param(
        $Context,
        [int]$StatusCode = 200,
        [string]$ContentType = "application/json; charset=utf-8",
        [string]$Body = "{}"
    )
    $res = $Context.Response
    $res.StatusCode = $StatusCode
    $res.ContentType = $ContentType
    $res.Headers.Add("Cache-Control", "no-store")
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $res.ContentLength64 = $bytes.Length
    $res.OutputStream.Write($bytes, 0, $bytes.Length)
    $res.OutputStream.Close()
}

function Read-JsonBody {
    param($Request)
    $reader = New-Object System.IO.StreamReader($Request.InputStream, $Request.ContentEncoding)
    $raw = $reader.ReadToEnd()
    $reader.Close()
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return ($raw | ConvertFrom-Json)
}

function Restart-SingBox {
    param($Settings)
    $cfgPath = Update-SingBoxConfig -BaseDir $BaseDir
    Get-Process -Name "sing-box" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 400
    if (Test-Path $SingBoxExe) {
        Start-Process -FilePath $SingBoxExe -ArgumentList "run -c `"$cfgPath`"" -WorkingDirectory $BaseDir -WindowStyle Hidden
        Write-RouterLog "Reloaded sing-box.exe with updated configuration" "INFO" $BaseDir
    }
}

$settings = Get-RouterSettings -BaseDir $BaseDir
$uiPort = if ($settings.uiPort) { [int]$settings.uiPort } else { 9091 }

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$uiPort/")
$listener.Start()
Write-RouterLog "Web UI server listening on http://127.0.0.1:$uiPort/" "INFO" $BaseDir

try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext()
        $req = $ctx.Request
        $path = $req.Url.AbsolutePath.TrimEnd('/')
        if ($path -eq "") { $path = "/" }
        $method = $req.HttpMethod

        try {
            $settings = Get-RouterSettings -BaseDir $BaseDir
            $apiBase = "http://127.0.0.1:$($settings.apiPort)"

            if ($method -eq "GET" -and $path -eq "/") {
                if (Test-Path $UiHtmlPath) {
                    $html = Get-Content -Raw -Path $UiHtmlPath -Encoding UTF8
                    Send-Response $ctx 200 "text/html; charset=utf-8" $html
                } else {
                    Send-Response $ctx 404 "text/plain; charset=utf-8" "ui/index.html not found"
                }
                continue
            }

            if ($method -eq "GET" -and $path -eq "/assets/logo.svg") {
                $svgPath = Join-Path (Join-Path $BaseDir "assets") "logo.svg"
                if (Test-Path $svgPath) {
                    $svg = Get-Content -Raw -Path $svgPath -Encoding UTF8
                    Send-Response $ctx 200 "image/svg+xml; charset=utf-8" $svg
                } else {
                    Send-Response $ctx 404 "text/plain" "Not found"
                }
                continue
            }

            if ($method -eq "GET" -and $path -eq "/assets/approute.ico") {
                $icoPath = Join-Path (Join-Path $BaseDir "assets") "approute.ico"
                if (Test-Path $icoPath) {
                    $bytes = [System.IO.File]::ReadAllBytes($icoPath)
                    $res = $ctx.Response
                    $res.StatusCode = 200
                    $res.ContentType = "image/x-icon"
                    $res.Headers.Add("Cache-Control", "no-store")
                    $res.ContentLength64 = $bytes.Length
                    $res.OutputStream.Write($bytes, 0, $bytes.Length)
                    $res.OutputStream.Close()
                } else {
                    Send-Response $ctx 404 "text/plain" "Not found"
                }
                continue
            }

            if ($method -eq "GET" -and $path -eq "/api/status") {
                $sb = Get-Process -Name "sing-box" -ErrorAction SilentlyContinue | Select-Object -First 1
                $routeNow = "unknown"
                try {
                    $proxy = Invoke-RestMethod -Method Get -Uri "$apiBase/proxies/discord-route" -TimeoutSec 2
                    $routeNow = $proxy.now
                } catch {}
                $secAdapter = Get-NetAdapter -Name $settings.secondaryInterface -ErrorAction SilentlyContinue | Select-Object -First 1
                $priAdapter = Get-NetAdapter -Name $settings.primaryInterface -ErrorAction SilentlyContinue | Select-Object -First 1
                $usagePath = Join-Path $BaseDir "usage.json"
                $usageObj = $script:lastUsageObj
                if (Test-Path $usagePath) {
                    try {
                        $parsed = Get-Content -Raw -Path $usagePath | ConvertFrom-Json
                        if ($parsed) {
                            $usageObj = $parsed
                            $script:lastUsageObj = $parsed
                        }
                    } catch {}
                }

                $drvStatuses = [ordered]@{}
                $allNics = @(Get-NetAdapter -ErrorAction SilentlyContinue)
                foreach ($d in @($settings.drivers)) {
                    $nicMatch = $allNics | Where-Object { $_.Name -eq $d.interfaceName } | Select-Object -First 1
                    $drvStatuses[[string]$d.id] = if ($nicMatch) { [string]$nicMatch.Status } else { "Disconnected" }
                }

                $payload = [ordered]@{
                    singBoxPid       = if ($sb) { $sb.Id } else { $null }
                    currentRoute     = $routeNow
                    primaryStatus    = if ($priAdapter) { [string]$priAdapter.Status } else { "Missing" }
                    secondaryStatus  = if ($secAdapter) { [string]$secAdapter.Status } else { "Disconnected" }
                    driverStatuses   = $drvStatuses
                    usage            = $usageObj
                    settings         = $settings
                } | ConvertTo-Json -Depth 8
                Send-Response $ctx 200 "application/json; charset=utf-8" $payload
                continue
            }

            if ($method -eq "GET" -and $path -eq "/api/connections") {
                try {
                    $raw = (Invoke-WebRequest -UseBasicParsing -Uri "$apiBase/connections" -TimeoutSec 2).Content
                    Send-Response $ctx 200 "application/json; charset=utf-8" $raw
                } catch {
                    Send-Response $ctx 200 "application/json; charset=utf-8" '{"connections":[],"downloadTotal":0,"uploadTotal":0}'
                }
                continue
            }

            if ($method -eq "DELETE" -and $path -like "/api/connections/*") {
                $id = $path.Substring("/api/connections/".Length)
                try {
                    Invoke-RestMethod -Method Delete -Uri "$apiBase/connections/$id" -TimeoutSec 2 | Out-Null
                    Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true}'
                } catch {
                    Send-Response $ctx 500 "application/json; charset=utf-8" (@{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json)
                }
                continue
            }

            if ($method -eq "GET" -and $path -eq "/api/adapters") {
                $metrics = @{}
                Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object {
                    $metrics[$_.ifIndex] = $_.InterfaceMetric
                }
                $adapters = Get-NetAdapter -ErrorAction SilentlyContinue | ForEach-Object {
                    [ordered]@{
                        name        = $_.Name
                        description = $_.InterfaceDescription
                        status      = [string]$_.Status
                        ifIndex     = $_.ifIndex
                        metric      = $metrics[$_.ifIndex]
                    }
                }
                Send-Response $ctx 200 "application/json; charset=utf-8" (@($adapters) | ConvertTo-Json -Depth 4)
                continue
            }

            if ($method -eq "GET" -and $path -eq "/api/processes") {
                $procs = Get-Process -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty ProcessName -Unique |
                    Sort-Object |
                    ForEach-Object { "$_.exe" }
                Send-Response $ctx 200 "application/json; charset=utf-8" (@($procs) | ConvertTo-Json)
                continue
            }

            if ($method -eq "GET" -and $path -eq "/api/logs") {
                $routerLogPath = Join-Path (Join-Path $BaseDir "logs") "router.log"
                $sbLogPath = Join-Path (Join-Path $BaseDir "logs") "sing-box.log"
                $routerLines = @(Read-LogTail -FilePath $routerLogPath -Tail 150)
                $sbLines = @(Read-LogTail -FilePath $sbLogPath -Tail 150)
                $payload = [ordered]@{
                    router  = $routerLines
                    singBox = $sbLines
                } | ConvertTo-Json -Depth 4
                Send-Response $ctx 200 "application/json; charset=utf-8" $payload
                continue
            }

            if ($method -eq "POST" -and $path -eq "/api/apps") {
                $body = Read-JsonBody $req
                $settings.apps = @($body.apps)
                Save-RouterSettings -Settings $settings -BaseDir $BaseDir
                Restart-SingBox -Settings $settings
                Write-RouterLog "Updated routed applications ($($settings.apps.Count) entries)" "INFO" $BaseDir
                Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true}'
                continue
            }

            if ($method -eq "POST" -and $path -eq "/api/caps") {
                $body = Read-JsonBody $req
                $settings.dataCaps = @($body.dataCaps)
                Save-RouterSettings -Settings $settings -BaseDir $BaseDir
                Write-RouterLog "Updated metered data limits ($($settings.dataCaps.Count) rules)" "INFO" $BaseDir
                Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true}'
                continue
            }

            if ($method -eq "POST" -and $path -eq "/api/plan") {
                $body = Read-JsonBody $req
                $settings.planBudget = [PSCustomObject]@{
                    enabled            = [bool]$body.enabled
                    driver             = [string]$body.driver
                    totalPlanGB        = [double]$body.totalPlanGB
                    planDays           = [int]$body.planDays
                    currentDay         = [int]$body.currentDay
                    remainingGB        = [double]$body.remainingGB
                    softBufferPct      = [double]$body.softBufferPct
                    hardDailyLimitGB   = [double]$body.hardDailyLimitGB
                    hardWeeklyLimitGB  = [double]$body.hardWeeklyLimitGB
                    hardMonthlyLimitGB = [double]$body.hardMonthlyLimitGB
                    onHardLimit        = [string]$body.onHardLimit
                    lastSyncDate       = (Get-Date -Format "yyyy-MM-dd")
                }
                Save-RouterSettings -Settings $settings -BaseDir $BaseDir
                Write-RouterLog "Updated ISP Plan Budget: $($body.remainingGB)GB left, Day $($body.currentDay)/$($body.planDays) on $($body.driver)" "INFO" $BaseDir
                Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true}'
                continue
            }

            if ($method -eq "POST" -and $path -eq "/api/drivers") {
                $body = Read-JsonBody $req
                if ($body.primaryInterface) { $settings.primaryInterface = [string]$body.primaryInterface }
                if ($body.primaryMetric)    { $settings.primaryMetric    = [int]$body.primaryMetric }
                if ($null -ne $body.drivers) {
                    $settings.drivers = @($body.drivers)
                    $first = $settings.drivers | Where-Object { $_.enabled } | Select-Object -First 1
                    if ($first) {
                        $settings.secondaryInterface = [string]$first.interfaceName
                        $settings.secondaryMetric    = [int]$first.metric
                        $settings.driverPattern      = [string]$first.driverPattern
                    }
                }
                Save-RouterSettings -Settings $settings -BaseDir $BaseDir
                Restart-SingBox -Settings $settings
                Write-RouterLog "Updated primary ($($settings.primaryInterface)) & $($settings.drivers.Count) driver profile(s)" "INFO" $BaseDir
                Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true}'
                continue
            }

            if ($method -eq "POST" -and $path -eq "/api/engine") {
                $body = Read-JsonBody $req
                $act = [string]$body.action
                if ($act -eq "stop") {
                    Get-Process -Name "sing-box" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
                    Write-RouterLog "sing-box.exe stopped from Web UI" "WARN" $BaseDir
                    Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true,"action":"stop"}'
                } elseif ($act -eq "start") {
                    $cfgPath = Update-SingBoxConfig -BaseDir $BaseDir
                    if (-not (Get-Process -Name "sing-box" -ErrorAction SilentlyContinue)) {
                        Start-Process -FilePath $SingBoxExe -ArgumentList "run -c `"$cfgPath`"" -WorkingDirectory $BaseDir -WindowStyle Hidden
                    }
                    $watcherRunning = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*watcher.ps1*' }
                    if (-not $watcherRunning) {
                        $wPath = Join-Path $BaseDir "watcher.ps1"
                        Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$wPath`"" -WorkingDirectory $BaseDir -WindowStyle Hidden
                    }
                    Write-RouterLog "Engine started from Web UI" "INFO" $BaseDir
                    Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true,"action":"start"}'
                } elseif ($act -eq "restart") {
                    Restart-SingBox -Settings $settings
                    Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true,"action":"restart"}'
                } else {
                    Send-Response $ctx 400 "application/json; charset=utf-8" '{"ok":false,"error":"Invalid action"}'
                }
                continue
            }

            if ($method -eq "POST" -and $path -eq "/api/route") {
                $body = Read-JsonBody $req
                if ($null -ne $body.autoSwitch) {
                    $settings.autoSwitch = [bool]$body.autoSwitch
                    Save-RouterSettings -Settings $settings -BaseDir $BaseDir
                    Write-RouterLog "Auto-plug detection set to '$($settings.autoSwitch)' from UI" "INFO" $BaseDir
                    if (-not $body.manualRoute) {
                        Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true}'
                        continue
                    }
                }
                $mode = [string]$body.manualRoute
                $validTags = @("auto", "wifi-out") + @($settings.drivers | Where-Object { $_.enabled } | ForEach-Object { [string]$_.id })
                if ($validTags -contains $mode) {
                    $settings.manualRoute = $mode
                    Save-RouterSettings -Settings $settings -BaseDir $BaseDir
                    if ($mode -ne "auto") {
                        try {
                            Invoke-RestMethod -Method Put -Uri "$apiBase/proxies/discord-route" -ContentType "application/json" -Body "{`"name`":`"$mode`"}" -TimeoutSec 2 | Out-Null
                        } catch {}
                    }
                    Write-RouterLog "Route mode set to '$mode' from UI" "INFO" $BaseDir
                    Send-Response $ctx 200 "application/json; charset=utf-8" '{"ok":true}'
                } else {
                    Send-Response $ctx 400 "application/json; charset=utf-8" '{"ok":false,"error":"Invalid manualRoute"}'
                }
                continue
            }

            Send-Response $ctx 404 "application/json; charset=utf-8" '{"error":"Not found"}'
        } catch {
            Send-Response $ctx 500 "application/json; charset=utf-8" (@{ error = $_.Exception.Message } | ConvertTo-Json)
        }
    }
} finally {
    $listener.Stop()
}
