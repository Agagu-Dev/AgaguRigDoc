# 硬體溫度記錄器：由工作排程器每分鐘以 SYSTEM 身分執行一次，寫一行 CSV 後就結束。
# 記錄檔：%USERPROFILE%\RigDoc\logs\temps-YYYY-MM.csv（每月一個檔）
$ErrorActionPreference = 'SilentlyContinue'
$dir  = Join-Path $PSScriptRoot 'logs'
if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir | Out-Null }
$file = Join-Path $dir ("temps-{0:yyyy-MM}.csv" -f (Get-Date))

# SSD 溫度（需管理員 / SYSTEM）
$ssd = Get-PhysicalDisk | Select-Object -First 1 | Get-StorageReliabilityCounter

# CPU 負載、可用記憶體
$cpu = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
$freeMB = [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB)

# 電源狀態
$bs = Get-CimInstance -Namespace root/wmi BatteryStatus | Select-Object -First 1
$bf = Get-CimInstance -Namespace root/wmi BatteryFullChargedCapacity | Select-Object -First 1
if ($bs) {
    $ac = [int][bool]$bs.PowerOnline
    $batt = if ($bf.FullChargedCapacity) { [math]::Round($bs.RemainingCapacity * 100 / $bf.FullChargedCapacity) } else { '' }
} else { $ac = 1; $batt = '' }   # 桌機沒有電池，視為插電

# GPU：只在插電時查詢，避免用電池時把休眠中的獨顯喚醒而耗電
$gT = ''; $gU = ''; $gW = ''
if ($ac -eq 1) {
    $smi = 'C:\Windows\System32\nvidia-smi.exe'
    if (Test-Path $smi) {
        $g = & $smi --query-gpu=temperature.gpu,utilization.gpu,power.draw --format=csv,noheader,nounits
        if ($g) { $p = $g.Split(',') | ForEach-Object { $_.Trim() }; $gT, $gU, $gW = $p[0], $p[1], $p[2] }
    }
}

# CPU 溫度：Windows 溫度區（ACPI Thermal Zone），取所有區的最高值。
# 是主機板量到的 CPU 附近溫度，不是晶片核心溫度；有些電腦沒有或數值不準，讀不到就留空。
$cpuT = ''
$z = Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation |
     ForEach-Object { [int]$_.Temperature - 273 } | Where-Object { $_ -gt 0 -and $_ -lt 125 } |
     Measure-Object -Maximum
if ($z.Count) { $cpuT = $z.Maximum }

# 非 NVIDIA（例：Intel Arc 內顯）：Windows 不提供內顯獨立溫度，GPU_C 沿用上面的溫度區（內顯與 CPU 同一顆晶片）
# ＋內顯 3D 負載；內顯不會有喚醒獨顯的耗電問題，電池時也記
if (-not (Test-Path 'C:\Windows\System32\nvidia-smi.exe')) {
    $gT = $cpuT
    $u = (Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine |
          Where-Object Name -like '*engtype_3D' | Measure-Object UtilizationPercentage -Sum).Sum
    $gU = [math]::Min(100, [int]$u)
}

# 機型資料（給 alert-check.ps1 依機型訂警戒線）：一天更新一次。
# ACPI 降頻點／關機點要 SYSTEM 身分才讀得到，所以在這裡讀、寫成檔案給一般權限的通知排程用。
$prof = Join-Path $dir 'machine-profile.json'
$old  = if (Test-Path $prof) { Get-Content $prof -Raw -Encoding UTF8 | ConvertFrom-Json }
# 用電池時不叫醒獨顯，查不到 NVIDIA 降頻溫度；插上電後馬上補查，不等 24 小時
if (-not $old -or ((Get-Date) - (Get-Item $prof).LastWriteTime).TotalHours -ge 24 -or
    ($old.Nvidia -and -not $old.NvQueried -and $ac -eq 1)) {
    function TripC($v, $lo, $hi) { if ($v) { $c = [math]::Round($v / 10 - 273.15); if ($c -ge $lo -and $c -le $hi) { $c } } }
    $zones = @(Get-CimInstance -Namespace root/wmi MSAcpi_ThermalZoneTemperature)
    # 多個溫度區時取最低的有效值（最保守）；範圍外的值多半是韌體沒填或填錯，不採用
    $passive  = ($zones | ForEach-Object { TripC $_.PassiveTripPoint 60 110 }  | Measure-Object -Minimum).Minimum
    $critical = ($zones | ForEach-Object { TripC $_.CriticalTripPoint 80 130 } | Measure-Object -Minimum).Minimum
    $nvTarget = $null; $nvSlow = $null; $nvQueried = $false
    $smiPath = 'C:\Windows\System32\nvidia-smi.exe'
    if ((Test-Path $smiPath) -and $ac -eq 1) {
        $nvQueried = $true
        foreach ($l in (& $smiPath -q -d TEMPERATURE)) {
            if (-not $nvTarget -and $l -match 'GPU Target Temperature\s*:\s*(\d+)') { $nvTarget = [int]$Matches[1] }
            if (-not $nvSlow   -and $l -match 'GPU Slowdown Temp\s*:\s*(\d+)')      { $nvSlow   = [int]$Matches[1] }
        }
    }
    $disk = Get-PhysicalDisk | Select-Object -First 1
    [ordered]@{
        Updated       = (Get-Date).ToString('s')
        Model         = ((Get-CimInstance Win32_ComputerSystem | ForEach-Object { "$($_.Manufacturer) $($_.Model)" }) -join '').Trim()
        Cpu           = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
        Gpu           = (@(Get-CimInstance Win32_VideoController | ForEach-Object Name) -join '／')
        Nvidia        = [bool](Test-Path $smiPath)
        NvQueried     = $nvQueried
        NvTargetC     = $nvTarget
        NvSlowdownC   = $nvSlow
        AcpiPassiveC  = $passive
        AcpiCriticalC = $critical
        Ssd           = $disk.FriendlyName
        SsdTempMaxC   = $ssd.TemperatureMax   # NVMe 多半回報的是 SSD 內建的警告溫度，不是歷史最高溫
    } | ConvertTo-Json | Out-File "$prof.tmp" -Encoding utf8
    Move-Item "$prof.tmp" $prof -Force   # 寫完再換名，通知排程不會讀到寫一半的檔
}

$hdr = 'Time,SSD_C,SSD_MaxC,CPU_Load,GPU_C,GPU_Load,GPU_W,AC,Battery,FreeRAM_MB,CPU_C'
if (-not (Test-Path $file)) {
    $hdr | Out-File $file -Encoding utf8
} elseif ((Get-Content $file -TotalCount 1 -Encoding UTF8) -notmatch 'CPU_C') {
    # 舊版記錄檔沒有 CPU_C 欄：只換標題列，舊資料該欄留空
    $all = @(Get-Content $file -Encoding UTF8); $all[0] = $hdr
    $all | Out-File $file -Encoding utf8
}
('{0:yyyy-MM-dd HH:mm:ss},{1},{2},{3},{4},{5},{6},{7},{8},{9},{10}' -f (Get-Date),
    $ssd.Temperature, $ssd.TemperatureMax, $cpu, $gT, $gU, $gW, $ac, $batt, $freeMB, $cpuT) |
    Out-File $file -Append -Encoding utf8
