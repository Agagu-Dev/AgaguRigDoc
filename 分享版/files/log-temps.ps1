# 硬體溫度記錄器：由工作排程器每分鐘以 SYSTEM 身分執行一次，寫一行 CSV 後就結束。
# 記錄檔：%USERPROFILE%\HWMonitor\logs\temps-YYYY-MM.csv（每月一個檔）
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

# 非 NVIDIA（例：Intel Arc 內顯）：Windows 不提供內顯獨立溫度，改記晶片溫度
# （ACPI thermal zone 最高值，內顯與 CPU 在同一顆晶片上）＋內顯 3D 負載；內顯不會有喚醒獨顯的耗電問題，電池時也記
if (-not (Test-Path 'C:\Windows\System32\nvidia-smi.exe')) {
    $tz = (Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation | Measure-Object Temperature -Maximum).Maximum
    if ($tz -gt 273) { $gT = [math]::Round($tz - 273.15) }
    $u = (Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine |
          Where-Object Name -like '*engtype_3D' | Measure-Object UtilizationPercentage -Sum).Sum
    $gU = [math]::Min(100, [int]$u)
}

if (-not (Test-Path $file)) {
    'Time,SSD_C,SSD_MaxC,CPU_Load,GPU_C,GPU_Load,GPU_W,AC,Battery,FreeRAM_MB' | Out-File $file -Encoding utf8
}
('{0:yyyy-MM-dd HH:mm:ss},{1},{2},{3},{4},{5},{6},{7},{8},{9}' -f (Get-Date),
    $ssd.Temperature, $ssd.TemperatureMax, $cpu, $gT, $gU, $gW, $ac, $batt, $freeMB) |
    Out-File $file -Append -Encoding utf8
