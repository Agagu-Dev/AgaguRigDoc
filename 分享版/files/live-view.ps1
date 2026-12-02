# 即時效能監控視窗：每 2 秒更新，關閉視窗即結束。不需要系統管理員。
param([switch]$Once)
$ErrorActionPreference = 'SilentlyContinue'
$Host.UI.RawUI.WindowTitle = '機醫 RigDoc 即時監控（關閉視窗即結束）'
$smi    = 'C:\Windows\System32\nvidia-smi.exe'
$hasNv  = Test-Path $smi
$gpuName = (Get-CimInstance Win32_VideoController | Select-Object -First 1).Name
$logDir = Join-Path $PSScriptRoot 'logs'
# 顏色門檻跟通知一致：讀 alert-check.ps1 依機型算好的 thresholds.json；沒有就用預設值
$thr = Join-Path $logDir 'thresholds.json'
$t = if (Test-Path $thr) { Get-Content $thr -Raw -Encoding UTF8 | ConvertFrom-Json }
$cpuW = if ($t.CPU_WARN) { [int]$t.CPU_WARN } else { 95 }
$gpuW = if ($t.GPU_WARN) { [int]$t.GPU_WARN } else { 87 }
$ssdW = if ($t.SSD_WARN) { [int]$t.SSD_WARN } else { 80 }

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

# CPU 負載與「CPU 效能 %」：讀原始計數器、跟上一輪的差值自己算（同 claude-skill\rigdoc\summary.ps1）。
# 單次讀格式化 WMI 值不可靠；效能 % = 實際速度 ÷ 基礎時脈，跟工作管理員「速度」同源，被限速時會卡在 20% 左右
function Get-CpuRaw {
    @{ T = Get-CimInstance Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
       P = Get-CimInstance Win32_PerfRawData_Counters_ProcessorInformation -Filter "Name='_Total'" }
}
$baseMHz = (Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed
$prev = Get-CpuRaw; Start-Sleep -Seconds 1

while ($true) {
    $raw = Get-CpuRaw
    $cpu = 0; $perf = $null
    $dt = $raw.T.Timestamp_Sys100NS - $prev.T.Timestamp_Sys100NS
    if ($dt -gt 0) { $cpu = [math]::Max(0, [math]::Round(100 * (1 - ($raw.T.PercentProcessorTime - $prev.T.PercentProcessorTime) / $dt))) }
    $dB = $raw.P.PercentProcessorPerformance_Base - $prev.P.PercentProcessorPerformance_Base
    if ($dB -gt 0) { $perf = [math]::Round(($raw.P.PercentProcessorPerformance - $prev.P.PercentProcessorPerformance) / $dB) }
    $prev = $raw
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
    if ($null -ne $perf) {
        $ghz = if ($baseMHz) { '（約 {0:N1} GHz）' -f ($baseMHz * $perf / 100000) } else { '' }
        $throttled = $perf -lt 80 -and $cpu -ge 25
        $note = if ($perf -ge 80) { '' } elseif ($throttled) { '   ⚠ 在忙卻跑不快：硬體正在限速（過熱、顯卡搶功耗、蓋螢幕）' } else { '   閒置降頻，正常' }
        Write-Host ("CPU效能   {0,3}%{1}{2}" -f $perf, $ghz, $note) -ForegroundColor $(if ($throttled) { 'Yellow' } else { 'Gray' })
    }
    if ($cpuT) {
        $tzNote = if ($hasNv) { '' } else { '   （內顯與 CPU 同一顆晶片，也就是顯卡溫度）' }
        Line 'CPU溫度' ([double]$cpuT) ("{0} °C{1}" -f $cpuT, $tzNote) ($cpuW - 10) $cpuW
    } else {
        Write-Host 'CPU溫度   （這台電腦沒有提供 CPU 溫度給 Windows）' -ForegroundColor DarkGray
    }
    Line '記憶體' $memP ("{0,3}%   已用 {1:N1} / {2:N1} GB，剩 {3:N0} MB" -f $memP, (($tot - $free) / 1KB), ($tot / 1KB), $free) 80 92
    Line '硬碟'   $dkP  ("{0,3}%   讀 {1} MB/s  寫 {2} MB/s" -f [int]$dkP, $rd, $wr) 70 95
    if ($gpu) {
        Line '顯卡'     ([double]$gpu[2]) ("{0,3}%   {1}" -f $gpu[2], $gpu[0]) 80 95
        Line '顯卡溫度' ([double]$gpu[1]) ("{0} °C   顯示記憶體 {1}/{2} MB   {3} W" -f $gpu[1], $gpu[3], $gpu[4], $gpu[5]) ($gpuW - 7) $gpuW
    } else {
        # 非 NVIDIA（例：Intel Arc 內顯）：負載取 3D 引擎；溫度跟 CPU 同一顆晶片，已在上面「CPU溫度」顯示
        $gU = (Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine |
               Where-Object Name -like '*engtype_3D' | Measure-Object UtilizationPercentage -Sum).Sum
        $gU = [math]::Min(100, [int]$gU)
        Line '顯卡' $gU ("{0,3}%   {1}" -f $gU, $gpuName) 80 95
    }
    if ("$ssd" -match '^\d+$') {
        Line 'SSD溫度' ([double]$ssd) ("{0} °C   （{1} 的記錄）" -f $ssd, $ssdAt.Substring(11)) ($ssdW - 10) $ssdW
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
