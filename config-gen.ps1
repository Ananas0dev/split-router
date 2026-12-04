function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content
    )
    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllText($tmp, $Content, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -Path $tmp -Destination $Path -Force
}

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
            DailyCapMB         = 0
            MonthlyCapMB       = 0
            probeHost          = "1.1.1.1"
            probePort          = 443
            probeTimeoutMs     = 1500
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
    if ($null -eq $s.DailyCapMB)     { $s | Add-Member -NotePropertyName "DailyCapMB"     -NotePropertyValue 0        -Force }
    if ($null -eq $s.MonthlyCapMB)   { $s | Add-Member -NotePropertyName "MonthlyCapMB"   -NotePropertyValue 0        -Force }
    if ($null -eq $s.dataCaps)       { $s | Add-Member -NotePropertyName "dataCaps"       -NotePropertyValue @()      -Force }
    if ($null -eq $s.planBudget) {
        $s | Add-Member -NotePropertyName "planBudget" -NotePropertyValue ([PSCustomObject]@{
            enabled            = $false
            driver             = "phone-out"
            totalPlanGB        = 100
            planDays           = 30
            currentDay         = 1
            remainingGB        = 100
            softBufferPct      = 15
            hardDailyLimitGB   = 0
            hardWeeklyLimitGB  = 0
            hardMonthlyLimitGB = 0
            onHardLimit        = "fallback"
            lastSyncDate       = (Get-Date -Format "yyyy-MM-dd")
        }) -Force
    }
    if (-not $s.probeHost)           { $s | Add-Member -NotePropertyName "probeHost"      -NotePropertyValue "1.1.1.1" -Force }
    if (-not $s.probePort)           { $s | Add-Member -NotePropertyName "probePort"      -NotePropertyValue 443      -Force }
    if (-not $s.probeTimeoutMs)      { $s | Add-Member -NotePropertyName "probeTimeoutMs" -NotePropertyValue 1500     -Force }
    return $s
}

function Save-RouterSettings {
    param(
        [Parameter(Mandatory)]$Settings,
        [string]$BaseDir = $PSScriptRoot
    )
    $settingsPath = Join-Path $BaseDir "settings.json"
    Write-Utf8NoBom -Path $settingsPath -Content ($Settings | ConvertTo-Json -Depth 8)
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

function Get-UndoState {
    param([string]$BaseDir = $PSScriptRoot)
    $undoPath = Join-Path $BaseDir "windows-undo.json"
    if (Test-Path $undoPath) {
        return (Get-Content -Raw -Path $undoPath | ConvertFrom-Json)
    }
    return [PSCustomObject]@{
        wcmPolicy = $null
        adapters  = @{}
    }
}

function Save-UndoState {
    param($Undo, [string]$BaseDir = $PSScriptRoot)
    $undoPath = Join-Path $BaseDir "windows-undo.json"
    Write-Utf8NoBom -Path $undoPath -Content ($Undo | ConvertTo-Json -Depth 6)
}

function Backup-WcmPolicy {
    param([string]$BaseDir = $PSScriptRoot)
    $undo = Get-UndoState -BaseDir $BaseDir
    if ($null -ne $undo.wcmPolicy) { return }
    $regPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy"
    $existed = $false
    $prevVal = $null
    if (Test-Path $regPath) {
        $prop = Get-ItemProperty -Path $regPath -Name "fMinimizeConnections" -ErrorAction SilentlyContinue
        if ($null -ne $prop) {
            $existed = $true
            $prevVal = [int]$prop.fMinimizeConnections
        }
    }
    $undo.wcmPolicy = [PSCustomObject]@{
        existed = $existed
        value   = $prevVal
    }
    Save-UndoState -Undo $undo -BaseDir $BaseDir
}

function Backup-AdapterState {
    param(
        [Parameter(Mandatory)]$Adapter,
        [string]$BaseDir = $PSScriptRoot
    )
    $undo = Get-UndoState -BaseDir $BaseDir
    $key = [string]$Adapter.InterfaceDescription
    if ([string]::IsNullOrWhiteSpace($key)) { $key = [string]$Adapter.Name }
    $existingProps = $undo.adapters.PSObject.Properties.Name
    if ($existingProps -contains $key) { return }

    $ipIf = Get-NetIPInterface -InterfaceIndex $Adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $v6 = Get-NetAdapterBinding -Name $Adapter.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
    $entry = [PSCustomObject]@{
        name        = [string]$Adapter.Name
        description = $key
        metric      = if ($ipIf) { [int]$ipIf.InterfaceMetric } else { $null }
        ipv6Enabled = if ($v6) { [bool]$v6.Enabled } else { $null }
    }
    $undo.adapters | Add-Member -NotePropertyName $key -NotePropertyValue $entry -Force
    Save-UndoState -Undo $undo -BaseDir $BaseDir
}

function Restore-WindowsState {
    param([string]$BaseDir = $PSScriptRoot)
    $undoPath = Join-Path $BaseDir "windows-undo.json"
    if (-not (Test-Path $undoPath)) {
        Write-Host "No windows-undo.json found; nothing to restore." -ForegroundColor Yellow
        return
    }
    $undo = Get-UndoState -BaseDir $BaseDir
    $regPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy"

    if ($null -ne $undo.wcmPolicy) {
        if ($undo.wcmPolicy.existed) {
            New-Item -Path $regPath -Force | Out-Null
            Set-ItemProperty -Path $regPath -Name "fMinimizeConnections" -Type DWord -Value ([int]$undo.wcmPolicy.value)
        } elseif (Test-Path $regPath) {
            Remove-ItemProperty -Path $regPath -Name "fMinimizeConnections" -ErrorAction SilentlyContinue
        }
        Write-Host "Restored WcmSvc fMinimizeConnections policy." -ForegroundColor Green
    }

    if ($undo.adapters) {
        foreach ($prop in $undo.adapters.PSObject.Properties) {
            $entry = $prop.Value
            $nic = Get-NetAdapter | Where-Object { $_.InterfaceDescription -eq $entry.description } | Select-Object -First 1
            if (-not $nic) {
                $nic = Get-NetAdapter -Name $entry.name -ErrorAction SilentlyContinue | Select-Object -First 1
            }
            if ($nic) {
                if ($null -ne $entry.metric) {
                    Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -InterfaceMetric ([int]$entry.metric) -ErrorAction SilentlyContinue
                }
                if ($null -ne $entry.ipv6Enabled) {
                    if ($entry.ipv6Enabled) {
                        Enable-NetAdapterBinding -Name $nic.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
                    } else {
                        Disable-NetAdapterBinding -Name $nic.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
                    }
                }
                Write-Host "Restored adapter '$($nic.Name)' ($($entry.description))." -ForegroundColor Green
            }
        }
    }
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
    $preferMainApps = @()
    $appsByTarget = @{}
    $autoTargetApps = @{}

    foreach ($app in $s.apps) {
        if (-not $app.enabled) { continue }
        $name = [string]$app.name
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $mode = [string]$app.mode
        if (-not $mode -or $mode -eq "auto") {
            $autoApps += $name
        } elseif ($mode -eq "prefer-main") {
            $preferMainApps += $name
        } elseif ($mode -like "auto:*") {
            $drvId = $mode.Substring(5)
            if ($driverTags -contains $drvId) {
                if (-not $autoTargetApps.ContainsKey($drvId)) { $autoTargetApps[$drvId] = @() }
                $autoTargetApps[$drvId] += $name
            } else {
                $autoApps += $name
            }
        } elseif ($mode -eq "wifi-out" -or ($driverTags -contains $mode)) {
            if (-not $appsByTarget.ContainsKey($mode)) { $appsByTarget[$mode] = @() }
            $appsByTarget[$mode] += $name
        } else {
            $autoApps += $name
        }
    }

    $activeCapsPath = Join-Path $BaseDir "active-caps.json"
    $blockedApps = @()
    $fallbackApps = @()
    if (Test-Path $activeCapsPath) {
        try {
            $ac = Get-Content -Raw -Path $activeCapsPath | ConvertFrom-Json
            if ($ac.blockedApps)  { $blockedApps  = @($ac.blockedApps | ForEach-Object { [string]$_ }) }
            if ($ac.fallbackApps) { $fallbackApps = @($ac.fallbackApps | ForEach-Object { [string]$_ }) }
        } catch {}
    }

    $rules = @(
        [ordered]@{ protocol = "dns"; action = "hijack-dns" }
        [ordered]@{ ip_is_private = $true; outbound = "wifi-out" }
    )
    if ($blockedApps.Count -gt 0) {
        $rules += [ordered]@{ process_name = $blockedApps; action = "reject" }
    }
    if ($fallbackApps.Count -gt 0) {
        $rules += [ordered]@{ process_name = $fallbackApps; outbound = "wifi-out" }
    }
    if ($autoApps.Count -gt 0) {
        $rules += [ordered]@{ process_name = $autoApps; outbound = "discord-route" }
    }
    if ($preferMainApps.Count -gt 0) {
        $rules += [ordered]@{ process_name = $preferMainApps; outbound = "prefer-main-route" }
    }
    foreach ($drvId in $autoTargetApps.Keys) {
        $rules += [ordered]@{ process_name = @($autoTargetApps[$drvId]); outbound = "auto-$drvId" }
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
    if ($preferMainApps.Count -gt 0) {
        $outbounds += [ordered]@{
            type                        = "selector"
            tag                         = "prefer-main-route"
            outbounds                   = $selectorOutbounds
            default                     = "wifi-out"
            interrupt_exist_connections = $true
        }
    }
    foreach ($drvId in $autoTargetApps.Keys) {
        $outbounds += [ordered]@{
            type                        = "selector"
            tag                         = "auto-$drvId"
            outbounds                   = @("wifi-out", $drvId)
            default                     = "wifi-out"
            interrupt_exist_connections = $true
        }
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
    Write-Utf8NoBom -Path $configPath -Content ($cfg | ConvertTo-Json -Depth 10)
    return $configPath
}
