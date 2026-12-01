# 即時效能監控視窗：每 2 秒更新，關閉視窗即結束。不需要系統管理員。
param([switch]$Once)
$ErrorActionPreference = 'SilentlyContinue'
$Host.UI.RawUI.WindowTitle = '機醫 RigDoc 即時監控（關閉視窗即結束）'
$smi    = 'C:\Windows\System32\nvidia-smi.exe'
$hasNv  = Test-Path $smi
$gpuName = (Get-CimInstance Win32_VideoController | Select-Object -First 1).Name
$logDir = Join-Path $PSScriptRoot 'logs'

function Bar([double]$pct, [int]$w = 30) {
    $n = [int][math]::Round([math]::Min(100, [math]::Max(0, $pct)) * $w / 100)
    ('█' * $n) + ('░' * ($w - $n))
}
function Col([double]$v, [double]$warn, [double]$crit) {
    if ($v -ge $crit) { 'Red' } elseif ($v -ge $warn) { 'Yellow' } else { 'Green' }
}
function Line([string]$label, [double]$pct, [string]$text, [double]$warn, [double]$crit) {
    $w = 0; foreach ($ch in $label.ToCharArray()) { $w += $(if ([int]$ch -ge 0x2E80) { 2 } else { 1 }) }
    Write-Host ($label + (' ' * [math]::Max(1, 10 - $w))) -NoNewline
    Write-Host (Bar $pct) -NoNewline -ForegroundColor (Col $pct $warn $crit)
    Write-Host "  $text"
}

while ($true) {
    $cpu  = [double](Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
    $os   = Get-CimInstance Win32_OperatingSystem
    $tot  = [math]::Round($os.TotalVisibleMemorySize / 1KB)
    $free = [math]::Round($os.FreePhysicalMemory / 1KB)
    $memP = [math]::Round(($tot - $free) * 100 / $tot)
    $dk   = Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'"
    $dkP  = [math]::Min(100, [double]$dk.PercentDiskTime)
    $rd   = [math]::Round($dk.DiskReadBytesPersec / 1MB, 1)
    $wr   = [math]::Round($dk.DiskWriteBytesPersec / 1MB, 1)
    # CPU 溫度：Windows 溫度區（主機板量的 CPU 附近溫度），取最高值；讀不到就不顯示
    $cpuT = (Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation |
             ForEach-Object { [int]$_.Temperature - 273 } | Where-Object { $_ -gt 0 -and $_ -lt 125 } |
             Measure-Object -Maximum).Maximum
    $gpu  = $null
    if ($hasNv) {
        $g = & $smi --query-gpu=name,temperature.gpu,utilization.gpu,memory.used,memory.total,power.draw --format=csv,noheader,nounits
        if ($g) { $gpu = @($g)[0].Split(',') | ForEach-Object { $_.Trim() } }
    }
    # SSD 溫度取自背景記錄（每分鐘一筆，由系統排程寫入）
    $ssd = $null; $ssdAt = $null
    $csv = Get-ChildItem $logDir -Filter 'temps-*.csv' | Sort-Object Name | Select-Object -Last 1
    if ($csv) { $last = (Get-Content $csv.FullName -Tail 1 -Encoding UTF8).Split(','); $ssd = $last[1]; $ssdAt = $last[0] }
    $top = Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 5

    Clear-Host
    Write-Host ("  機醫 RigDoc 即時監控   {0:yyyy-MM-dd HH:mm:ss}   （每 2 秒更新）" -f (Get-Date)) -ForegroundColor Cyan
    Write-Host ''
    Line 'CPU'    $cpu  ("{0,3}%" -f $cpu) 70 90
    if ($cpuT) {
        Line 'CPU溫度' ([double]$cpuT) ("{0} °C" -f $cpuT) 85 95
    } else {
        Write-Host 'CPU溫度   （這台電腦沒有提供 CPU 溫度給 Windows）' -ForegroundColor DarkGray
    }
    Line '記憶體' $memP ("{0,3}%   已用 {1:N1} / {2:N1} GB，剩 {3:N0} MB" -f $memP, (($tot - $free) / 1KB), ($tot / 1KB), $free) 80 92
    Line '硬碟'   $dkP  ("{0,3}%   讀 {1} MB/s  寫 {2} MB/s" -f [int]$dkP, $rd, $wr) 70 95
    if ($gpu) {
        Line '顯卡'     ([double]$gpu[2]) ("{0,3}%   {1}" -f $gpu[2], $gpu[0]) 80 95
        Line '顯卡溫度' ([double]$gpu[1]) ("{0} °C   顯示記憶體 {1}/{2} MB   {3} W" -f $gpu[1], $gpu[3], $gpu[4], $gpu[5]) 80 87
    } else {
        # 非 NVIDIA（例：Intel Arc 內顯）：負載取 3D 引擎；溫度取晶片溫度（內顯與 CPU 同一顆晶片，Windows 不提供內顯獨立溫度）
        $gU = (Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine |
               Where-Object Name -like '*engtype_3D' | Measure-Object UtilizationPercentage -Sum).Sum
        $gU = [math]::Min(100, [int]$gU)
        $tz = (Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation | Measure-Object Temperature -Maximum).Maximum
        Line '顯卡' $gU ("{0,3}%   {1}" -f $gU, $gpuName) 80 95
        if ($tz -gt 273) {
            $tc = [math]::Round($tz - 273.15)
            Line '晶片溫度' $tc ("{0} °C   （內顯與 CPU 共用同一顆晶片）" -f $tc) 80 87
        } else {
            Write-Host '晶片溫度  （這台讀不到）' -ForegroundColor DarkGray
        }
    }
    if ("$ssd" -match '^\d+$') {
        Line 'SSD溫度' ([double]$ssd) ("{0} °C   （{1} 的記錄）" -f $ssd, $ssdAt.Substring(11)) 70 80
    } else {
        Write-Host 'SSD溫度   （尚無記錄，背景排程每分鐘寫一次）' -ForegroundColor DarkGray
    }
    Write-Host ''
    Write-Host '  最吃記憶體的程式：' -ForegroundColor Cyan
    foreach ($p in $top) { Write-Host ("    {0,-28} {1,6:N0} MB" -f $p.Name, ($p.WorkingSet64 / 1MB)) }
    Write-Host ''
    Write-Host '  綠＝正常  黃＝偏高  紅＝過高        關閉這個視窗就會結束' -ForegroundColor DarkGray

    if ($Once) { break }
    Start-Sleep -Seconds 2
}
