# 即時效能監控視窗：每 2 秒更新，關閉視窗即結束。不需要系統管理員。
param([switch]$Once)
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'lang.ps1')
$ver = "$(Get-Content (Join-Path $PSScriptRoot 'VERSION') -TotalCount 1 -Encoding UTF8)".Trim()
$Host.UI.RawUI.WindowTitle = L "機醫 RigDoc $ver 即時監控（關閉視窗即結束）" "RigDoc $ver live monitor (close the window to exit)"
$smi    = 'C:\Windows\System32\nvidia-smi.exe'
$hasNv  = Test-Path $smi
# 獨顯休眠時不呼叫 nvidia-smi（每 2 秒叫一次它就一直醒著、耗電），見 gpu-state.ps1
. (Join-Path $PSScriptRoot 'gpu-state.ps1')
$nvIds  = if ($hasNv) { Get-NvidiaIds } else { @() }
$prevGpu = Get-GpuEngineRaw   # 內顯負載：跟上一輪比累計執行時間（見 gpu-state.ps1）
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
# 標籤補空白到固定寬度（中文字佔 2 格）
function Pad([string]$label, [int]$width = 10) {
    $w = 0; foreach ($ch in $label.ToCharArray()) { $w += $(if ([int]$ch -ge 0x2E80) { 2 } else { 1 }) }
    $label + (' ' * [math]::Max(1, $width - $w))
}
# 畫面更新不用 Clear-Host（先清空再一行行畫會閃）：游標移回左上角直接覆寫，每行補空白蓋掉上一輪較長的字，
# 最後把上一輪多出來的行清掉。W 取代 Write-Host，會記住目前這行寫了多寬。
$script:colW = 0; $script:rows = 0; $script:prevRows = 0
# 輸出被導向（不是真的視窗）時讀不到寬度，當 120
function WinWidth { try { [Console]::WindowWidth } catch { 120 } }
function TextWidth([string]$s) { $w = 0; foreach ($ch in $s.ToCharArray()) { $w += $(if ([int]$ch -ge 0x2E80) { 2 } else { 1 }) }; $w }
function W([string]$s = '', $fg, [switch]$NoNewline) {
    if ($fg) { Write-Host $s -NoNewline -ForegroundColor $fg } else { Write-Host $s -NoNewline }
    $script:colW += TextWidth $s
    if (-not $NoNewline) {
        $width = (WinWidth) - 1
        Write-Host (' ' * [math]::Max(0, $width - ($script:colW % [math]::Max(1, $width + 1))))
        $script:colW = 0; $script:rows++
    }
}
function Line([string]$label, [double]$pct, [string]$text, [double]$warn, [double]$crit) {
    W (Pad $label) -NoNewline
    W (Bar $pct) (Col $pct $warn $crit) -NoNewline
    W "  $text"
}
try { [Console]::CursorVisible = $false } catch { }
Clear-Host
$lastWidth = WinWidth

# CPU 負載與「CPU 效能 %」：讀原始計數器、跟上一輪的差值自己算（同 claude-skill\rigdoc\summary.ps1）。
# 單次讀格式化 WMI 值不可靠；效能 % = 實際速度 ÷ 基礎時脈，跟工作管理員「速度」同源，被限速時會卡在 20% 左右
function Get-CpuRaw {
    @{ T = Get-CimInstance Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
       P = Get-CimInstance Win32_PerfRawData_Counters_ProcessorInformation -Filter "Name='_Total'" }
}
$baseMHz = (Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed
. (Join-Path $PSScriptRoot 'top-procs.ps1')
$prev = Get-CpuRaw; $prevProcs = Get-ProcSnapshot; $sw = [Diagnostics.Stopwatch]::StartNew(); Start-Sleep -Seconds 1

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
    $tzs  = @(Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation)
    $cpuT = ($tzs | ForEach-Object { [int]$_.Temperature - 273 } | Where-Object { $_ -gt 0 -and $_ -lt 125 } |
             Measure-Object -Maximum).Maximum
    # 主機板降頻程度：100＝沒限制，低於 100＝正在因溫度壓低 CPU 速度
    $tzLimit = ($tzs | Where-Object { $_.PercentPassiveLimit -gt 0 } | Measure-Object PercentPassiveLimit -Minimum).Minimum
    $gpu  = $null
    $nvSleep = $nvIds.Count -and (Get-NvidiaPower $nvIds) -eq 'sleep'
    if ($hasNv -and -not $nvSleep) {
        $g = & $smi --query-gpu=name,temperature.gpu,utilization.gpu,memory.used,memory.total,power.draw --format=csv,noheader,nounits
        if ($g) { $gpu = @($g)[0].Split(',') | ForEach-Object { $_.Trim() } }
    }
    # SSD 溫度取自背景記錄（每分鐘一筆，由系統排程寫入）
    $ssd = $null; $ssdAt = $null
    $csv = Get-ChildItem $logDir -Filter 'temps-*.csv' | Sort-Object Name | Select-Object -Last 1
    if ($csv) { $last = (Get-Content $csv.FullName -Tail 1 -Encoding UTF8).Split(','); $ssd = $last[1]; $ssdAt = $last[0] }
    # 精準溫度模組的核心溫度要系統管理員才讀得到，這裡取背景記錄的最後一筆（第 14 欄）
    $coreT = if ($last.Count -ge 14 -and $last[13] -match '^\d+$') { $last[13] } else { $null }
    # 誰在吃：跟上一輪的程式清單比 CPU 時間差；同名程序合併（瀏覽器分頁等）
    $procs = Get-ProcSnapshot
    $topCpu = Get-TopCpu $prevProcs $procs $sw.Elapsed.TotalSeconds 5
    $topRam = Get-TopRam $procs 5
    $prevProcs = $procs; $sw.Restart()
    # 內顯負載（Intel Arc 等，或獨顯休眠時正在用的內顯）：3D 引擎這 2 秒的平均。查詢比較慢，要在開始畫之前查好
    $curGpu = Get-GpuEngineRaw
    $gU = [int](Get-GpuLoad $prevGpu $curGpu); $prevGpu = $curGpu

    # 視窗寬度變了才整個清掉重畫（舊的折行會殘留）；平常只把游標移回左上角覆寫
    if ((WinWidth) -ne $lastWidth) { Clear-Host; $lastWidth = WinWidth; $script:prevRows = 0 }
    try { [Console]::SetCursorPosition(0, 0) } catch { Clear-Host }
    $script:rows = 0; $script:colW = 0
    W ((L "  機醫 RigDoc {1} 即時監控   {0:yyyy-MM-dd HH:mm:ss}   （每 2 秒更新）" "  RigDoc {1} live monitor   {0:yyyy-MM-dd HH:mm:ss}   (updates every 2 s)") -f (Get-Date), $ver) Cyan
    W
    Line 'CPU'    $cpu  ("{0,3}%" -f $cpu) 70 90
    if ($null -ne $perf) {
        $ghz = if ($baseMHz) { (L '（約 {0:N1} GHz）' ' (~{0:N1} GHz)') -f ($baseMHz * $perf / 100000) } else { '' }
        $throttled = $perf -lt 80 -and $cpu -ge 25
        $note = if ($perf -ge 80) { '' } elseif ($throttled) { L '   ⚠ 在忙卻跑不快：硬體正在限速（過熱、顯卡搶功耗、蓋螢幕）' '   ⚠ busy but slow: hardware is throttling (heat, GPU taking the power budget, lid closed)' } else { L '   閒置降頻，正常' '   idle clock-down, normal' }
        W ((Pad (L 'CPU效能' 'CPU perf')) + ("{0,3}%{1}{2}" -f $perf, $ghz, $note)) $(if ($throttled) { 'Yellow' } else { 'Gray' })
    }
    if ($tzLimit -and $tzLimit -lt 100) {
        W ((Pad (L '主機板降頻' 'Firmware')) + ((L "{0}%   ⚠ 主機板因為溫度正在壓低 CPU 速度" "{0}%   ⚠ the firmware is slowing the CPU because of heat") -f $tzLimit)) Yellow
    }
    if ($coreT) {
        Line (L 'CPU核心' 'CPU core') ([double]$coreT) ((L "{0} °C   （精準，{1} 的記錄）" "{0} °C   (precise, logged at {1})") -f $coreT, $ssdAt.Substring(11)) 85 95
    }
    if ($cpuT) {
        $tzNote = if ($hasNv) { '' } else { L '   （內顯與 CPU 同一顆晶片，也就是顯卡溫度）' '   (integrated GPU shares the CPU die, so this is the GPU temp too)' }
        Line (L 'CPU溫度' 'CPU temp') ([double]$cpuT) ("{0} °C{1}" -f $cpuT, $tzNote) ($cpuW - 10) $cpuW
    } else {
        W ((Pad (L 'CPU溫度' 'CPU temp')) + (L '（這台電腦沒有提供 CPU 溫度給 Windows）' '(this PC does not report a CPU temperature to Windows)')) DarkGray
    }
    Line (L '記憶體' 'Memory') $memP ((L "{0,3}%   已用 {1:N1} / {2:N1} GB，剩 {3:N0} MB" "{0,3}%   used {1:N1} / {2:N1} GB, {3:N0} MB free") -f $memP, (($tot - $free) / 1KB), ($tot / 1KB), $free) 80 92
    Line (L '硬碟' 'Disk')     $dkP  ((L "{0,3}%   讀 {1} MB/s  寫 {2} MB/s" "{0,3}%   read {1} MB/s  write {2} MB/s") -f [int]$dkP, $rd, $wr) 70 95
    if ($gpu) {
        Line (L '顯卡' 'GPU')          ([double]$gpu[2]) ("{0,3}%   {1}" -f $gpu[2], $gpu[0]) 80 95
        Line (L '顯卡溫度' 'GPU temp') ([double]$gpu[1]) ((L "{0} °C   顯示記憶體 {1}/{2} MB   {3} W" "{0} °C   VRAM {1}/{2} MB   {3} W") -f $gpu[1], $gpu[3], $gpu[4], $gpu[5]) ($gpuW - 7) $gpuW
    } else {
        if ($nvSleep) {
            W ((Pad (L '獨顯' 'dGPU')) + (L '休眠中（沒有程式在用；不去叫醒它，免得耗電）' 'sleeping (nothing is using it; not waking it up to save power)')) DarkGray
        }
        # 內顯溫度跟 CPU 同一顆晶片，已在上面「CPU溫度」顯示
        Line (L '顯卡' 'GPU') $gU ("{0,3}%   {1}" -f $gU, $gpuName) 80 95
    }
    if ("$ssd" -match '^\d+$') {
        Line (L 'SSD溫度' 'SSD temp') ([double]$ssd) ((L "{0} °C   （{1} 的記錄）" "{0} °C   (logged at {1})") -f $ssd, $ssdAt.Substring(11)) ($ssdW - 10) $ssdW
    } else {
        W ((Pad (L 'SSD溫度' 'SSD temp')) + (L '（尚無記錄，背景排程每分鐘寫一次）' '(no record yet; the background task writes one every minute)')) DarkGray
    }
    W
    W (L '  最吃 CPU 的程式（佔整顆 CPU）：' '  Top CPU users (share of the whole CPU):') Cyan
    if ($topCpu) { foreach ($e in $topCpu.Split('|')) { $k, $v = $e.Split(':'); W ("    {0,-28} {1,6}%" -f $k, $v) } }
    else { W (L '    （都很閒，沒有程式超過 1%）' '    (all idle, nothing above 1%)') DarkGray }
    W (L '  最吃記憶體的程式：' '  Top memory users:') Cyan
    foreach ($e in $topRam.Split('|')) { $k, $v = $e.Split(':'); W ("    {0,-28} {1,6:N0} MB" -f $k, [double]$v) }
    W
    W (L '  綠＝正常  黃＝偏高  紅＝過高        關閉這個視窗就會結束' '  green = OK  yellow = high  red = too high        close this window to exit') DarkGray

    # 上一輪比較長（例如程式清單少了幾行）：多出來的行清成空白
    $n = $script:rows
    for ($i = $n; $i -lt $script:prevRows; $i++) { W }
    $script:prevRows = $n
    if ($Once) { break }
    Start-Sleep -Seconds 2
}
