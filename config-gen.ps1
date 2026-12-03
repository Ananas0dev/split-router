function Get-RouterSettings {
    param([string]$BaseDir = $PSScriptRoot)
    $settingsPath = Join-Path $BaseDir "settings.json"
    if (Test-Path $settingsPath) {
        return (Get-Content -Raw -Path $settingsPath | ConvertFrom-Json)
    }
    return [PSCustomObject]@{
        primaryInterface   = "Wi-Fi"
        primaryMetric      = 10
        secondaryInterface = "PhoneUSB"
        secondaryMetric    = 100
        driverPattern      = "Remote NDIS|Samsung.*USB|Android"
        autoSwitch         = $true
        manualRoute        = "auto"
        uiPort             = 9091
        apiPort            = 9090
        apps               = @(
            [PSCustomObject]@{ name = "Discord.exe"; mode = "auto"; enabled = $true }
        )
    }
}

function Save-RouterSettings {
    param(
        [Parameter(Mandatory)]$Settings,
        [string]$BaseDir = $PSScriptRoot
    )
    $settingsPath = Join-Path $BaseDir "settings.json"
    $json = $Settings | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($settingsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Write-RouterLog {
    param(
        [string]$Message,
        [string]$Level = "INFO",
        [string]$BaseDir = $PSScriptRoot
    )
    $logDir = Join-Path $BaseDir "logs"
    if (-not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    $logPath = Join-Path $logDir "router.log"
    if ((Test-Path $logPath) -and ((Get-Item $logPath).Length -gt 204800)) {
        $tail = Get-Content -Path $logPath -Tail 400
        $tail | Set-Content -Path $logPath -Encoding UTF8
    }
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Add-Content -Path $logPath -Value "[$ts] [$Level] $Message" -Encoding UTF8
}

function Update-SingBoxConfig {
    param([string]$BaseDir = $PSScriptRoot)
    $s = Get-RouterSettings -BaseDir $BaseDir
    $logFile = (Join-Path (Join-Path $BaseDir "logs") "sing-box.log") -replace '\\', '/'
    $logDir = Join-Path $BaseDir "logs"
    if (-not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }

    $autoApps = @()
    $phoneApps = @()
    $wifiApps = @()

    foreach ($app in $s.apps) {
        if (-not $app.enabled) { continue }
        $name = [string]$app.name
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        switch ($app.mode) {
            "phone-out" { $phoneApps += $name }
            "wifi-out"  { $wifiApps  += $name }
            default     { $autoApps  += $name }
        }
    }

    $rules = @(
        [ordered]@{ protocol = "dns"; action = "hijack-dns" }
        [ordered]@{ ip_is_private = $true; outbound = "wifi-out" }
    )
    if ($autoApps.Count -gt 0) {
        $rules += [ordered]@{ process_name = $autoApps; outbound = "discord-route" }
    }
    if ($phoneApps.Count -gt 0) {
        $rules += [ordered]@{ process_name = $phoneApps; outbound = "phone-out" }
    }
    if ($wifiApps.Count -gt 0) {
        $rules += [ordered]@{ process_name = $wifiApps; outbound = "wifi-out" }
    }

    $cfg = [ordered]@{
        log = [ordered]@{
            level  = "warn"
            output = $logFile
        }
        experimental = [ordered]@{
            clash_api = [ordered]@{
                external_controller = "127.0.0.1:$($s.apiPort)"
            }
        }
        dns = [ordered]@{
            servers = @(
                [ordered]@{
                    type   = "udp"
                    tag    = "wifi-dns"
                    server = "1.1.1.1"
                    detour = "wifi-out"
                }
            )
            final = "wifi-dns"
        }
        inbounds = @(
            [ordered]@{
                type         = "tun"
                tag          = "tun-in"
                address      = @("172.19.0.1/30")
                auto_route   = $true
                strict_route = $false
                stack        = "gvisor"
            }
        )
        outbounds = @(
            [ordered]@{
                type           = "direct"
                tag            = "wifi-out"
                bind_interface = $s.primaryInterface
            }
            [ordered]@{
                type           = "direct"
                tag            = "phone-out"
                bind_interface = $s.secondaryInterface
            }
            [ordered]@{
                type                      = "selector"
                tag                       = "discord-route"
                outbounds                 = @("wifi-out", "phone-out")
                default                   = "wifi-out"
                interrupt_exist_connections = $true
            }
        )
        route = [ordered]@{
            find_process = $true
            rules        = $rules
            final        = "wifi-out"
        }
    }

    $configPath = Join-Path $BaseDir "discord-usb.json"
    $json = $cfg | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($configPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    return $configPath
}
