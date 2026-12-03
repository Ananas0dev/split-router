function Get-RouterSettings {
    param([string]$BaseDir = $PSScriptRoot)
    $settingsPath = Join-Path $BaseDir "settings.json"
    if (Test-Path $settingsPath) {
        $s = Get-Content -Raw -Path $settingsPath | ConvertFrom-Json
    } else {
        $s = [PSCustomObject]@{
            primaryInterface   = "Wi-Fi"
            primaryMetric      = 10
            secondaryInterface = "PhoneUSB"
            secondaryMetric    = 100
            driverPattern      = "Remote NDIS|Samsung.*USB|Android"
            autoSwitch         = $true
            manualRoute        = "auto"
            uiPort             = 9091
            apiPort            = 9090
            drivers            = @()
            apps               = @(
                [PSCustomObject]@{ name = "Discord.exe"; mode = "auto"; enabled = $true }
            )
        }
    }
    if (-not $s.drivers -or $s.drivers.Count -eq 0) {
        $secName = if ($s.secondaryInterface) { $s.secondaryInterface } else { "PhoneUSB" }
        $secMetric = if ($s.secondaryMetric) { [int]$s.secondaryMetric } else { 100 }
        $pat = if ($s.driverPattern) { $s.driverPattern } else { "Remote NDIS|Samsung.*USB|Android" }
        $s | Add-Member -NotePropertyName "drivers" -NotePropertyValue @(
            [PSCustomObject]@{
                id            = "phone-out"
                label         = "Phone USB"
                interfaceName = $secName
                metric        = $secMetric
                driverPattern = $pat
                disableIpv6   = $true
                autoDetect    = $true
                enabled       = $true
            }
        ) -Force
    }
    return $s
}

function Save-RouterSettings {
    param(
        [Parameter(Mandatory)]$Settings,
        [string]$BaseDir = $PSScriptRoot
    )
    $settingsPath = Join-Path $BaseDir "settings.json"
    $json = $Settings | ConvertTo-Json -Depth 8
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
    $logDir = Join-Path $BaseDir "logs"
    if (-not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    $logFile = (Join-Path $logDir "sing-box.log") -replace '\\', '/'

    $enabledDrivers = @($s.drivers | Where-Object { $_.enabled -and $_.interfaceName })
    $driverTags = @($enabledDrivers | ForEach-Object { [string]$_.id })

    $autoApps = @()
    $appsByTarget = @{}

    foreach ($app in $s.apps) {
        if (-not $app.enabled) { continue }
        $name = [string]$app.name
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $mode = [string]$app.mode
        if (-not $mode -or $mode -eq "auto") {
            $autoApps += $name
        } elseif ($mode -eq "wifi-out" -or ($driverTags -contains $mode)) {
            if (-not $appsByTarget.ContainsKey($mode)) { $appsByTarget[$mode] = @() }
            $appsByTarget[$mode] += $name
        } else {
            $autoApps += $name
        }
    }

    $rules = @(
        [ordered]@{ protocol = "dns"; action = "hijack-dns" }
        [ordered]@{ ip_is_private = $true; outbound = "wifi-out" }
    )
    if ($autoApps.Count -gt 0) {
        $rules += [ordered]@{ process_name = $autoApps; outbound = "discord-route" }
    }
    foreach ($target in $appsByTarget.Keys) {
        $rules += [ordered]@{ process_name = @($appsByTarget[$target]); outbound = $target }
    }

    $outbounds = @(
        [ordered]@{
            type           = "direct"
            tag            = "wifi-out"
            bind_interface = $s.primaryInterface
        }
    )
    $selectorOutbounds = @("wifi-out")
    foreach ($drv in $enabledDrivers) {
        $tag = [string]$drv.id
        $outbounds += [ordered]@{
            type           = "direct"
            tag            = $tag
            bind_interface = [string]$drv.interfaceName
        }
        $selectorOutbounds += $tag
    }
    $outbounds += [ordered]@{
        type                        = "selector"
        tag                         = "discord-route"
        outbounds                   = $selectorOutbounds
        default                     = "wifi-out"
        interrupt_exist_connections = $true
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
        outbounds = $outbounds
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
