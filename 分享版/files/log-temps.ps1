# 硬體溫度記錄器：由工作排程器每分鐘以 SYSTEM 身分執行一次，寫一行 CSV 後就結束。
# 記錄檔：%USERPROFILE%\RigDoc\logs\temps-YYYY-MM.csv（每月一個檔）
$ErrorActionPreference = 'SilentlyContinue'
$dir  = Join-Path $PSScriptRoot 'logs'
if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir | Out-Null }
$file = Join-Path $dir ("temps-{0:yyyy-MM}.csv" -f (Get-Date))

# 睡眠（現代待命，蓋上螢幕或按睡眠）時 Windows 仍會跑排程，每分鐘記一次會讓電腦一直醒來、在包包裡多耗電。
# 待命中改成每 10 分鐘記一次（還是看得到「放包包裡發燙」），其他分鐘馬上結束。
# 判斷方式：系統記錄最近一筆是「進入現代待命」（Kernel-Power 506）而不是「結束現代待命」（507）
$standby = $false
$pw = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 506, 507 } -MaxEvents 1 -ErrorAction SilentlyContinue
if ($pw -and $pw.Id -eq 506) {
    $standby = $true
    if ((Get-Date).Minute % 10 -ne 0) { exit }
}

# SSD 溫度（需管理員 / SYSTEM）：有多顆硬碟時取目前最熱的那顆。
# 不查 USB 外接硬碟和傳統硬碟（HDD）：讀溫度會讓已經停轉省電的硬碟重新轉起來，每分鐘一次就永遠停不下來
$ssd = @(Get-PhysicalDisk | Where-Object { $_.BusType -ne 'USB' -and $_.MediaType -ne 'HDD' } |
         Get-StorageReliabilityCounter | Where-Object { $_.Temperature -gt 0 }) |
       Sort-Object Temperature -Descending | Select-Object -First 1

# CPU 負載與 CPU 效能 %：讀兩次原始計數器、間隔 1 秒算差值（同 summary.ps1 的做法）。
# 效能 % = 實際速度 ÷ 基礎時脈；「CPU 在忙卻 <80%」就是被限速的直接證據，不需要讀核心溫度
function Get-CpuRaw {
    @{ T = Get-CimInstance Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
       P = Get-CimInstance Win32_PerfRawData_Counters_ProcessorInformation -Filter "Name='_Total'" }
}
# 同一秒也抓兩次程式清單，算「誰在吃 CPU」（見 top-procs.ps1）
. (Join-Path $PSScriptRoot 'top-procs.ps1')
. (Join-Path $PSScriptRoot 'gpu-state.ps1')
$hasNv = Test-Path 'C:\Windows\System32\nvidia-smi.exe'
# 內顯 3D 負載也在同一秒裡量（見 gpu-state.ps1 Get-GpuLoad）；NVIDIA 用 nvidia-smi，不需要
$ga = if (-not $hasNv) { Get-GpuEngineRaw }
$pa = Get-ProcSnapshot; $sw = [Diagnostics.Stopwatch]::StartNew()
$ra = Get-CpuRaw; Start-Sleep -Seconds 1; $rb = Get-CpuRaw
$pb = Get-ProcSnapshot; $sw.Stop()
$gb = if (-not $hasNv) { Get-GpuEngineRaw }
$cpuBy  = Get-CpuByApp $pa $pb $sw.Elapsed.TotalSeconds
$ramBy  = Get-RamByApp $pb
$topCpu = Format-Top $cpuBy 3 1
$topRam = Format-Top $ramBy 3 1
# 每小時所有程式統計（apps-YYYY-MM.csv）；出錯不能影響主記錄
try { Update-AppHour $dir $cpuBy $ramBy (Get-Date) } catch { }
$cpu = ''; $cpuPerf = ''
$dt = $rb.T.Timestamp_Sys100NS - $ra.T.Timestamp_Sys100NS
if ($dt -gt 0) { $cpu = [math]::Max(0, [math]::Round(100 * (1 - ($rb.T.PercentProcessorTime - $ra.T.PercentProcessorTime) / $dt))) }
$dB = $rb.P.PercentProcessorPerformance_Base - $ra.P.PercentProcessorPerformance_Base
if ($dB -gt 0) { $cpuPerf = [math]::Round(($rb.P.PercentProcessorPerformance - $ra.P.PercentProcessorPerformance) / $dB) }
if ($cpu -eq '') { $cpu = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average }

# 可用記憶體
$freeMB = [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB)

# 電源狀態
$bs = Get-CimInstance -Namespace root/wmi BatteryStatus | Select-Object -First 1
$bf = Get-CimInstance -Namespace root/wmi BatteryFullChargedCapacity | Select-Object -First 1
if ($bs) {
    $ac = [int][bool]$bs.PowerOnline
    $batt = if ($bf.FullChargedCapacity) { [math]::Round($bs.RemainingCapacity * 100 / $bf.FullChargedCapacity) } else { '' }
} else { $ac = 1; $batt = '' }   # 桌機沒有電池，視為插電

# NVIDIA 獨顯：只在「插電而且獨顯本來就醒著」時查。nvidia-smi 會把休眠中的獨顯叫醒，每分鐘叫一次它就睡不了、多耗電。
# GPU_State 記下這一筆的狀況：on＝有查、sleep＝獨顯休眠沒查、battery＝用電池沒查、igpu＝沒有 NVIDIA（內顯）
$gT = ''; $gU = ''; $gW = ''
$smi = 'C:\Windows\System32\nvidia-smi.exe'
$gpuState = 'igpu'
if ($hasNv) {
    $nvPower = Get-NvidiaPower (Get-NvidiaIds)
    if ($ac -ne 1) { $gpuState = 'battery' }
    elseif ($nvPower -eq 'sleep') { $gpuState = 'sleep' }
    else {
        # 醒著才查；讀不到電源狀態（少見，多半是桌機）就照舊查
        $gpuState = 'on'
        $g = & $smi --query-gpu=temperature.gpu,utilization.gpu,power.draw --format=csv,noheader,nounits
        if ($g) { $p = $g.Split(',') | ForEach-Object { $_.Trim() }; $gT, $gU, $gW = $p[0], $p[1], $p[2] }
    }
}

# CPU 溫度：Windows 溫度區（ACPI Thermal Zone），取所有區的最高值。
# 是主機板量到的 CPU 附近溫度，不是晶片核心溫度；有些電腦沒有或數值不準，讀不到就留空。
$cpuT = ''; $tzLimit = ''
$tzs = @(Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation)
$z = $tzs | ForEach-Object { [int]$_.Temperature - 273 } | Where-Object { $_ -gt 0 -and $_ -lt 125 } |
     Measure-Object -Maximum
if ($z.Count) { $cpuT = $z.Maximum }
# 主機板的降頻程度（PercentPassiveLimit）：100＝沒限制，低於 100＝主機板正在因溫度壓低 CPU 速度
$l = $tzs | Where-Object { $_.PercentPassiveLimit -gt 0 } | Measure-Object PercentPassiveLimit -Minimum
if ($l.Count) { $tzLimit = $l.Minimum }

# 非 NVIDIA（例：Intel Arc 內顯）：Windows 不提供內顯獨立溫度，GPU_C 沿用上面的溫度區（內顯與 CPU 同一顆晶片）
# ＋內顯 3D 負載（上面那 1 秒的平均）；內顯不會有喚醒獨顯的耗電問題，電池時也記
if (-not $hasNv) {
    $gT = $cpuT
    $u = Get-GpuLoad $ga $gb
    $gU = if ($null -ne $u) { $u } else { '' }
}

# 機型資料（給 alert-check.ps1 依機型訂警戒線）：一天更新一次。
# ACPI 降頻點／關機點要 SYSTEM 身分才讀得到，所以在這裡讀、寫成檔案給一般權限的通知排程用。
$prof = Join-Path $dir 'machine-profile.json'
$old  = if (Test-Path $prof) { Get-Content $prof -Raw -Encoding UTF8 | ConvertFrom-Json }
# 不叫醒獨顯，所以用電池或獨顯休眠時查不到 NVIDIA 降頻溫度；等它醒著時馬上補查，不等 24 小時
if (-not $old -or ((Get-Date) - (Get-Item $prof).LastWriteTime).TotalHours -ge 24 -or
    ($old.Nvidia -and -not $old.NvQueried -and $gpuState -eq 'on')) {
    function TripC($v, $lo, $hi) { if ($v) { $c = [math]::Round($v / 10 - 273.15); if ($c -ge $lo -and $c -le $hi) { $c } } }
    $zones = @(Get-CimInstance -Namespace root/wmi MSAcpi_ThermalZoneTemperature)
    # 多個溫度區時取最低的有效值（最保守）；範圍外的值多半是韌體沒填或填錯，不採用
    $passive  = ($zones | ForEach-Object { TripC $_.PassiveTripPoint 60 110 }  | Measure-Object -Minimum).Minimum
    $critical = ($zones | ForEach-Object { TripC $_.CriticalTripPoint 80 130 } | Measure-Object -Minimum).Minimum
    $nvTarget = $null; $nvSlow = $null; $nvQueried = $false
    $smiPath = 'C:\Windows\System32\nvidia-smi.exe'
    if ((Test-Path $smiPath) -and $gpuState -eq 'on') {
        $nvQueried = $true
        foreach ($l in (& $smiPath -q -d TEMPERATURE)) {
            if (-not $nvTarget -and $l -match 'GPU Target Temperature\s*:\s*(\d+)') { $nvTarget = [int]$Matches[1] }
            if (-not $nvSlow   -and $l -match 'GPU Slowdown Temp\s*:\s*(\d+)')      { $nvSlow   = [int]$Matches[1] }
        }
    }
    $disk = @(Get-PhysicalDisk)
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
        Ssd           = (@($disk | ForEach-Object FriendlyName) -join '／')
        SsdTempMaxC   = $ssd.TemperatureMax   # NVMe 多半回報的是 SSD 內建的警告溫度，不是歷史最高溫
    } | ConvertTo-Json | Out-File "$prof.tmp" -Encoding utf8
    Move-Item "$prof.tmp" $prof -Force   # 寫完再換名，通知排程不會讀到寫一半的檔
}

# 精準溫度模組（可選，precise-temp.ps1 裝的）：有裝才讀 CPU 核心溫度，沒裝兩欄留空
$core = ''; $tjDist = ''
if (Test-Path (Join-Path $PSScriptRoot 'lhm\LibreHardwareMonitorLib.dll')) {
    . (Join-Path $PSScriptRoot 'core-temp.ps1')
    $ct = Read-CoreTemp (Join-Path $PSScriptRoot 'lhm')
    if ($null -ne $ct.Core)   { $core   = [math]::Round($ct.Core) }
    if ($null -ne $ct.TjDist) { $tjDist = [math]::Round($ct.TjDist) }
}

# 風扇轉速（ASUS 筆電）：ASUS WMI 的 DSTS 要 SYSTEM／管理員才讀得到，一般權限的即時頁和 AI 讀不到，所以在這裡記。
# 回傳 0x0001xxxx：0x0001＝有這顆風扇，低 16 位元 ×100＝RPM（FA608PP 實測 0x00010022＝3400 RPM，數量級合理，還沒跟 G-Helper 逐一對過）。
# 不是 ASUS、或沒有這顆風扇（回 0xFFFFFFFE 等）就留空；0 RPM（靜音模式停轉）照實記 0
$fanC = ''; $fanG = ''
$atk = Get-CimInstance -Namespace root/wmi -ClassName AsusAtkWmi_WMNB | Select-Object -First 1
if ($atk) {
    function Get-AsusFan($id) {
        $r = Invoke-CimMethod -InputObject $atk -MethodName DSTS -Arguments @{ Device_ID = [uint32]$id }
        if ($null -eq $r) { return '' }
        $v = [uint32]$r.device_status
        if (($v -shr 16) -eq 1) { ($v -band 0xFFFF) * 100 } else { '' }
    }
    $fanC = Get-AsusFan 0x00110013   # CPU 風扇
    $fanG = Get-AsusFan 0x00110014   # 顯卡風扇
}

# 新欄位一律加在最後面，舊資料少的欄位讀起來就是空白
$hdr = 'Time,SSD_C,SSD_MaxC,CPU_Load,GPU_C,GPU_Load,GPU_W,AC,Battery,FreeRAM_MB,CPU_C,CPU_Perf,TZ_Limit,CPU_Core,CPU_TjDist,GPU_State,Top_CPU,Top_RAM,CPU_Fan,GPU_Fan'
if (-not (Test-Path $file)) {
    $hdr | Out-File $file -Encoding utf8
} elseif ((Get-Content $file -TotalCount 1 -Encoding UTF8) -ne $hdr) {
    # 舊版記錄檔欄位比較少：只換標題列，舊資料新欄位留空
    $all = @(Get-Content $file -Encoding UTF8); $all[0] = $hdr
    $all | Out-File $file -Encoding utf8
}
('{0:yyyy-MM-dd HH:mm:ss},{1},{2},{3},{4},{5},{6},{7},{8},{9},{10},{11},{12},{13},{14},{15},{16},{17},{18},{19}' -f (Get-Date),
    $ssd.Temperature, $ssd.TemperatureMax, $cpu, $gT, $gU, $gW, $ac, $batt, $freeMB, $cpuT, $cpuPerf, $tzLimit, $core, $tjDist, $gpuState, $topCpu, $topRam, $fanC, $fanG) |
    Out-File $file -Append -Encoding utf8
