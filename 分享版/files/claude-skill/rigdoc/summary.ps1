# 機醫 RigDoc 記錄摘要：給 Claude（或人）讀的精簡報告。唯讀，不改任何東西，不需要系統管理員。
#   -Hours  ：要看最近幾小時（預設 24）
#   -LogDir ：記錄資料夾；不給就自動找 %USERPROFILE%\RigDoc\logs、%USERPROFILE%\HWMonitor\logs
#   -NoLive ：不附「現在」的即時快照
param([double]$Hours = 24, [string]$LogDir, [switch]$NoLive)
$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

if (-not $LogDir) {
    $LogDir = "$env:USERPROFILE\RigDoc\logs", "$env:USERPROFILE\HWMonitor\logs" |
              Where-Object { Test-Path (Join-Path $_ 'temps-*.csv') } | Select-Object -First 1
}
if (-not $LogDir -or -not (Test-Path (Join-Path $LogDir 'temps-*.csv'))) {
    '找不到機醫記錄：這台電腦可能沒有安裝機醫 RigDoc（或記錄放在別的位置，可用 -LogDir 指定）。'
    return
}

function Num($v) { if ("$v" -match '^\s*-?[\d.]+\s*$') { [double]$v } else { $null } }
function Vals($col) { @($rows | ForEach-Object { Num $_.$col } | Where-Object { $_ -ne $null }) }

$now   = Get-Date
$since = $now.AddHours(-$Hours)
$files = Get-ChildItem $LogDir -Filter 'temps-*.csv' | Sort-Object Name
$rows  = @($files | Where-Object { $_.Name -ge ('temps-{0:yyyy-MM}.csv' -f $since) } |
           ForEach-Object { Import-Csv $_.FullName } |
           Where-Object { $_.Time -and [datetime]$_.Time -ge $since })
$last  = $files | Select-Object -Last 1 | ForEach-Object { Import-Csv $_.FullName | Select-Object -Last 1 }

"== 機醫 RigDoc 摘要：最近 $Hours 小時（{0:yyyy-MM-dd HH:mm} 產生）==" -f $now
"記錄資料夾：$LogDir（最早記錄 {0}）" -f ($files[0].BaseName -replace 'temps-', '')
$ver = "$(Get-Content (Join-Path (Split-Path $LogDir) 'VERSION') -TotalCount 1 -Encoding UTF8)".Trim()
"機醫版本：$(if ($ver) { $ver } else { '1.0.0 之前的舊版（重新執行安裝.bat 可更新）' })"
if ($last) {
    $age = [int]($now - [datetime]$last.Time).TotalMinutes
    $st  = if ($age -le 5) { '背景記錄正常' } elseif ($age -le 20) { '稍有延遲' } else { '⚠ 超過 20 分鐘沒新記錄（剛開機／睡眠醒來屬正常，否則排程可能停了）' }
    "最後一筆：$($last.Time)（$age 分鐘前）→ $st"
}
$tasks = Get-ScheduledTask -TaskName 'RigDoc-*', 'HWMonitor-*' -ErrorAction SilentlyContinue
if ($tasks) { '看得到的排程：' + (($tasks | ForEach-Object { "$($_.TaskName)[$($_.State)]" }) -join ', ') + '（SYSTEM 身分的 *-Temps 排程，一般權限可能看不到，屬正常）' }

$n  = $rows.Count
$ac = @($rows | Where-Object { $_.AC -eq '1' }).Count
"記錄筆數：$n（每分鐘一筆，約等於這段時間的開機分鐘數）；插電 $ac 筆、用電池 $($n - $ac) 筆"
if (-not $n) { '這段時間沒有任何記錄（電腦可能關機或睡眠）。可加大 -Hours 再看。' }

if ($n) {
    ''
    # 門檻跟通知一致：讀 alert-check.ps1 依機型算好的 thresholds.json；沒有（舊版）就用預設值
    $thr = Join-Path $LogDir 'thresholds.json'
    $t = if (Test-Path $thr) { Get-Content $thr -Raw -Encoding UTF8 | ConvertFrom-Json }
    $cW = if ($t.CPU_WARN) { $t.CPU_WARN } else { 95 }
    $gW = if ($t -and -not $t.GPU_CHECK) { $null } elseif ($t.GPU_WARN) { $t.GPU_WARN } else { 87 }
    $sW = if ($t.SSD_WARN) { $t.SSD_WARN } else { 80 }
    $rW = if ($t.RAM_LOW) { $t.RAM_LOW } else { 500 }
    '-- 各項統計（門檻同通知設定）--'
    if ($t) { "門檻依機型（$($t.Model)）：CPU $($t.CpuBasis)；顯卡 $($t.GpuBasis)" }
    else { '門檻：預設值（這台的機醫是舊版，還沒依機型調整）' }
    $spec = @(
        @{ C='CPU_Core';   L='CPU 核心';   U='°C'; W=$null; Low=$false },
        @{ C='CPU_C';      L='CPU 溫度';   U='°C'; W=$cW; Low=$false },
        @{ C='GPU_C';      L='顯卡溫度';   U='°C'; W=$gW; Low=$false },
        @{ C='SSD_C';      L='SSD 溫度';   U='°C'; W=$sW; Low=$false },
        @{ C='CPU_Load';   L='CPU 負載';   U='%';  W=90;  Low=$false },
        @{ C='GPU_Load';   L='顯卡負載';   U='%';  W=95;  Low=$false },
        @{ C='GPU_W';      L='顯卡功耗';   U='W';  W=$null; Low=$false },
        @{ C='FreeRAM_MB'; L='可用記憶體'; U='MB'; W=$rW; Low=$true },
        @{ C='CPU_Fan';    L='CPU 風扇';   U='RPM'; W=$null; Low=$false },
        @{ C='GPU_Fan';    L='顯卡風扇';   U='RPM'; W=$null; Low=$false }
    )
    foreach ($s in $spec) {
        $v = Vals $s.C
        if (-not $v.Count) {
            if ($s.C -eq 'CPU_Core') { 'CPU 核心  無資料（沒裝精準溫度模組；CPU 溫度是主機板溫度區）' }
            elseif ($s.C -like '*_Fan') { "{0,-6}  無資料（只有 ASUS 筆電讀得到，1.1.1 之前沒記）" -f $s.L }
            else { "{0,-6}  無資料" -f $s.L }
            continue
        }
        $m = $v | Measure-Object -Maximum -Minimum -Average
        $line = "{0,-6}  最高 {1}{4}  平均 {2:N0}{4}  最低 {3}{4}" -f $s.L, [math]::Round($m.Maximum, 1), $m.Average, [math]::Round($m.Minimum, 1), $s.U
        if ($null -ne $s.W) {
            $cnt = if ($s.Low) { @($v | Where-Object { $_ -lt $s.W }).Count } else { @($v | Where-Object { $_ -ge $s.W }).Count }
            $line += "  ；{0}{1}{2} 共 {3} 分鐘" -f $(if ($s.Low) { '<' } else { '≥' }), $s.W, $s.U, $cnt
        }
        $line
    }
    # 被限速：插電，且（CPU 負載 ≥25% 但效能 % 低於門檻，或主機板回報降頻 <100%）；跟 alert-check.ps1 同一套判斷
    $tp = if ($t.THROTTLE_PERF) { $t.THROTTLE_PERF } else { 50 }
    $perfRows = @($rows | Where-Object { (Num $_.CPU_Perf) -ne $null })
    if ($perfRows.Count) {
        $thr = @($perfRows | Where-Object {
            $_.AC -eq '1' -and ((((Num $_.CPU_Load) -ge 25) -and ((Num $_.CPU_Perf) -lt $tp)) -or
                                (((Num $_.TZ_Limit) -ne $null) -and ((Num $_.TZ_Limit) -lt 100))) })
        $busy = @($perfRows | Where-Object { (Num $_.CPU_Load) -ge 25 } | ForEach-Object { Num $_.CPU_Perf })
        $busyAvg = if ($busy.Count) { '{0:N0}%' -f ($busy | Measure-Object -Average).Average } else { '-（CPU 沒忙過）' }
        "CPU 效能  CPU 忙（負載 ≥25%）時平均 $busyAvg；被限速 $($thr.Count) 分鐘（插電、效能 <$tp% 或主機板降頻）"
        if ($thr.Count) { '被限速時刻 ' + (($thr | Select-Object -Last 5 | ForEach-Object { "$($_.Time.Substring(5,11)) 負載$($_.CPU_Load)% 效能$($_.CPU_Perf)% 主機板$($_.TZ_Limit)%" }) -join '  ') }
    } else { 'CPU 效能  無資料（1.0.0 之前的舊版沒有記錄這一欄）' }
    $ssdMax = Num $last.SSD_MaxC
    # Windows 的 TemperatureMax 在 NVMe 上多半是 SSD 內建的警告溫度（固定值），不是歷史最高溫；
    # 數字從第一筆起從沒變過就更可以確定，不要拿它說 SSD「曾經到過」幾度
    if ($ssdMax) { "SSD 回報的 TemperatureMax：$ssdMax°C（多半是 SSD 內建的警告溫度，不是曾經到過的溫度）" }
    # GPU_State：on 有查、sleep 獨顯休眠沒查、battery 用電池沒查、igpu 內顯；顯卡欄空白時用它解釋原因
    $gs = @($rows | Where-Object { $_.GPU_State -in 'on', 'sleep', 'battery' } | Group-Object GPU_State)
    if ($gs.Count) {
        $n = @{}; foreach ($g in $gs) { $n[$g.Name] = $g.Count }
        "NVIDIA 獨顯  醒著有記錄 $([int]$n.on) 筆；休眠沒查 $([int]$n.sleep) 筆；用電池沒查 $([int]$n.battery) 筆（沒查的那幾分鐘顯卡欄空白，不是故障）"
    }

    ''
    '-- 最熱／最吃緊的時刻 --'
    foreach ($c in 'CPU_C', 'GPU_C', 'SSD_C') {
        $top = $rows | Where-Object { (Num $_.$c) -ne $null } | Sort-Object { Num $_.$c } -Descending | Select-Object -First 3
        if ($top) { "{0,-6} " -f $c + (($top | ForEach-Object { "$($_.Time.Substring(5,11)) $($_.$c)°C(CPU負載$($_.CPU_Load)% 顯卡$($_.GPU_Load)%" + $(if ("$($_.CPU_Fan)$($_.GPU_Fan)") { " 風扇$($_.CPU_Fan)/$($_.GPU_Fan)" }) + ")" }) -join '  ') }
    }
    # 風扇 vs 溫度：CPU 很燙時風扇轉多快。燙但轉速低＝風扇沒認真轉（模式／風扇曲線）；燙又轉很快＝散熱器本身不夠力（灰塵、散熱膏）
    $fanRows = @($rows | Where-Object { (Num $_.CPU_Fan) -ne $null })
    if ($fanRows.Count) {
        $tc = if (@($fanRows | Where-Object { (Num $_.CPU_Core) -ne $null }).Count) { 'CPU_Core' } else { 'CPU_C' }
        $hot = @($fanRows | Where-Object { (Num $_.$tc) -ge 85 })
        $cool = @($fanRows | Where-Object { (Num $_.$tc) -ne $null -and (Num $_.$tc) -lt 70 })
        $fa = { param($r) if ($r.Count) { '{0:N0} RPM（{1} 分鐘）' -f ($r | ForEach-Object { Num $_.CPU_Fan } | Measure-Object -Average).Average, $r.Count } else { '-（沒有這種時段）' } }
        "風扇 vs 溫度（$tc）：≥85°C 時 CPU 風扇平均 $(& $fa $hot)；<70°C 時平均 $(& $fa $cool)"
    }
    $low = $rows | Where-Object { (Num $_.FreeRAM_MB) -ne $null } | Sort-Object { Num $_.FreeRAM_MB } | Select-Object -First 3
    if ($low) { 'RAM 最少 ' + (($low | ForEach-Object { "$($_.Time.Substring(5,11)) 剩$($_.FreeRAM_MB)MB" + $(if ($_.Top_RAM) { "（$($_.Top_RAM -replace '\|', ' ' -replace ':(\d+)', ' ${1}MB')）" }) }) -join '  ') }

    # 誰在吃效能：Top_CPU（佔整顆 CPU 的 %）、Top_RAM（MB），每分鐘前三名；1.0.2 之前的記錄沒有
    $tpFile = Join-Path (Split-Path $LogDir) 'top-procs.ps1'
    if ((Test-Path $tpFile) -and @($rows | Where-Object { $_.Top_CPU -or $_.Top_RAM }).Count) {
        . $tpFile
        ''
        '-- 誰在吃效能（同名程序合併；百分比是佔整顆 CPU）--'
        $busy = @($rows | Where-Object { (Num $_.CPU_Load) -ge 50 -and $_.Top_RAM })
        if ($busy.Count) {
            "CPU 忙（≥50%）的 $($busy.Count) 分鐘：" + ((Get-Culprits $busy 'Top_CPU' 5 | ForEach-Object { '{0} 平均 {1:N0}%（上榜 {2} 次）' -f $_.Name, $_.Avg, $_.Count }) -join '、')
        } else { 'CPU 這段時間沒有忙過（都 <50%）' }
        "整段時間平均：CPU " + (Format-Culprits (Get-Culprits $rows 'Top_CPU' 5) 'Top_CPU') + "；記憶體 " + (Format-Culprits (Get-Culprits $rows 'Top_RAM' 5) 'Top_RAM')
        $thrRows = @($rows | Where-Object { $_.AC -eq '1' -and (((Num $_.CPU_Load) -ge 25 -and (Num $_.CPU_Perf) -ne $null -and (Num $_.CPU_Perf) -lt $tp) -or ((Num $_.TZ_Limit) -ne $null -and (Num $_.TZ_Limit) -lt 100)) })
        if ($thrRows.Count) { "被限速的 $($thrRows.Count) 分鐘：" + (Format-Culprits (Get-Culprits $thrRows 'Top_CPU') 'Top_CPU') }
        $hi = $rows | Where-Object { $_.Top_CPU } | Sort-Object { Num $_.CPU_Load } -Descending | Select-Object -First 3
        if ($hi) { 'CPU 負載最高時刻 ' + (($hi | ForEach-Object { "$($_.Time.Substring(5,11)) 負載$($_.CPU_Load)%（$($_.Top_CPU -replace '\|', ' ' -replace ':(\d+)', ' ${1}%')）" }) -join '  ') }
    }

    # 每小時所有程式統計（apps-YYYY-MM.csv，1.0.3 起）：不只前三名，排第四名以後的背景程式也看得到
    $appRows = @(Get-ChildItem $LogDir -Filter 'apps-*.csv' | Sort-Object Name | ForEach-Object { Import-Csv $_.FullName } |
                 Where-Object { $_.Hour -and [datetime]$_.Hour -ge $since.AddHours(-1) })
    if ($appRows.Count) {
        $mins = ($appRows | Group-Object Hour | ForEach-Object { [int]$_.Group[0].Logged } | Measure-Object -Sum).Sum
        $agg = $appRows | Group-Object App | ForEach-Object {
            $g = $_.Group
            [pscustomobject]@{
                Name   = $_.Name
                Cpu    = ($g | ForEach-Object { [double]$_.CpuAvg * [int]$_.Logged } | Measure-Object -Sum).Sum / [math]::Max(1, $mins)
                CpuMax = ($g | ForEach-Object { [double]$_.CpuMax } | Measure-Object -Maximum).Maximum
                Ram    = ($g | ForEach-Object { [double]$_.RamAvgMB } | Measure-Object -Average).Average
                RamMax = ($g | ForEach-Object { [double]$_.RamMaxMB } | Measure-Object -Maximum).Maximum
                Hours  = $g.Count
            }
        }
        ''
        "-- 所有程式用量（每小時統計，$(@($appRows | Group-Object Hour).Count) 小時；CPU 是整段平均佔整顆 CPU，記憶體是開著時的平均）--"
        'CPU 前 10：' + (($agg | Sort-Object Cpu -Descending | Select-Object -First 10 | ForEach-Object { '{0} {1:N1}%（最高 {2:N0}%）' -f $_.Name, $_.Cpu, $_.CpuMax }) -join '、')
        '記憶體前 10：' + (($agg | Sort-Object Ram -Descending | Select-Object -First 10 | ForEach-Object {
            $v = if ($_.Ram -ge 1024) { '{0:N1} GB' -f ($_.Ram / 1024) } else { '{0:N0} MB' -f $_.Ram }; '{0} {1}（開 {2} 小時）' -f $_.Name, $v, $_.Hours }) -join '、')
    }

    if ($Hours -le 72) {
        ''
        '-- 每小時平均（時段｜筆數｜CPU溫｜顯卡溫｜SSD溫｜CPU負載｜顯卡負載｜可用RAM最低）--'
        $rows | Group-Object { $_.Time.Substring(0, 13) } | ForEach-Object {
            $g = $_.Group
            $avg = { param($c) $x = @($g | ForEach-Object { Num $_.$c } | Where-Object { $_ -ne $null }); if ($x.Count) { [math]::Round(($x | Measure-Object -Average).Average) } else { '-' } }
            $ram = @($g | ForEach-Object { Num $_.FreeRAM_MB } | Where-Object { $_ -ne $null })
            '{0}時｜{1,2}｜{2}｜{3}｜{4}｜{5}%｜{6}%｜{7}MB' -f $_.Name.Substring(5), $g.Count, (& $avg 'CPU_C'), (& $avg 'GPU_C'), (& $avg 'SSD_C'),
                (& $avg 'CPU_Load'), (& $avg 'GPU_Load'), $(if ($ram.Count) { ($ram | Measure-Object -Minimum).Minimum } else { '-' })
        }
    }
}

$alerts = Join-Path $LogDir 'alerts.log'
if (Test-Path $alerts) {
    ''
    '-- 最近的通知（alerts.log 最後 8 則）--'
    Get-Content $alerts -Tail 8 -Encoding UTF8
}
$daily = Join-Path $LogDir 'daily-report.txt'
if (Test-Path $daily) {
    $d = Get-Content $daily -Encoding UTF8
    $i = ($d | Select-String '^===== ' | Select-Object -Last 1).LineNumber
    if ($i) { ''; '-- 最近一份定時報告 --'; $d[($i - 1)..($d.Count - 1)] | Where-Object { $_.Trim() } }
}

if (-not $NoLive) {
    ''
    '-- 現在（即時快照）--'
    # CPU 負載與「CPU 效能 %」：讀兩次原始計數器、間隔 2 秒自己算差值。
    # - 不用 Get-Counter：計數器名稱在中文版 Windows 可能被翻譯，英文路徑會失敗
    # - 不用「格式化」WMI 類別：單次讀取的值不可靠（同一時間實測讀到 55%，實際是 23%）
    # - 不用 Processor Frequency 或 Win32_Processor.CurrentClockSpeed：前者是 Windows「要求」的時脈、
    #   後者是固定的基礎時脈，兩者都看不到硬體層的限速（實測被限速時仍顯示 2.1～2.4 GHz）
    # CPU 效能 % = 實際速度 ÷ 基礎時脈（工作管理員「速度」用的同一個值），加速時會超過 100%
    function Get-CpuRaw {
        @{ T = Get-CimInstance Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
           P = Get-CimInstance Win32_PerfRawData_Counters_ProcessorInformation -Filter "Name='_Total'" }
    }
    $a = Get-CpuRaw; Start-Sleep -Seconds 2; $b = Get-CpuRaw
    $cpu = $null; $perf = $null
    $dt = $b.T.Timestamp_Sys100NS - $a.T.Timestamp_Sys100NS
    if ($dt -gt 0) { $cpu = [math]::Round(100 * (1 - ($b.T.PercentProcessorTime - $a.T.PercentProcessorTime) / $dt)) }
    $dBase = $b.P.PercentProcessorPerformance_Base - $a.P.PercentProcessorPerformance_Base
    if ($dBase -gt 0) { $perf = [math]::Round(($b.P.PercentProcessorPerformance - $a.P.PercentProcessorPerformance) / $dBase) }
    $baseMHz = (Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed
    $perfTxt = if ($null -eq $perf) { '讀不到' } else {
        $ghz = if ($baseMHz) { '（約 {0:N1} GHz）' -f ($baseMHz * $perf / 100000) } else { '' }
        $note = if ($perf -ge 80) { '正常' }
                elseif ($cpu -ge 25) { '⚠ CPU 在忙卻跑不快，硬體正在限速（常見原因：過熱、顯卡滿載搶散熱與功耗、蓋上螢幕）' }
                else { 'CPU 很閒，閒置降頻屬正常；要判斷有沒有被限速，請在 CPU 有負載時再看一次' }
        "$perf%$ghz → $note"
    }
    $tz = (Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation | ForEach-Object { [int]$_.Temperature - 273 } |
           Where-Object { $_ -gt 0 -and $_ -lt 125 } | Measure-Object -Maximum).Maximum
    $os = Get-CimInstance Win32_OperatingSystem
    "CPU 負載 $cpu%；溫度區 $(if ($tz) { "$tz°C" } else { '讀不到' })"
    "CPU 效能 $perfTxt"
    "記憶體：可用 {0:N0} MB / 共 {1:N1} GB" -f ($os.FreePhysicalMemory / 1KB), ($os.TotalVisibleMemorySize / 1MB)
    $smi = 'C:\Windows\System32\nvidia-smi.exe'
    # 獨顯休眠時不呼叫 nvidia-smi（會把它叫醒）；判斷函式在安裝資料夾的 gpu-state.ps1
    $gs = Join-Path (Split-Path $LogDir) 'gpu-state.ps1'
    $nvSleep = (Test-Path $smi) -and (Test-Path $gs) -and $(. $gs; (Get-NvidiaPower (Get-NvidiaIds)) -eq 'sleep')
    if ($nvSleep) { '顯卡：NVIDIA 獨顯休眠中（沒有程式在用），為了不喚醒它沒有即時讀取' }
    elseif (Test-Path $smi) {
        $g = @(& $smi --query-gpu=name,temperature.gpu,utilization.gpu,power.draw,memory.used,memory.total --format=csv,noheader,nounits)[0]
        if ($g) { $p = $g.Split(',') | ForEach-Object { $_.Trim() }; "顯卡：$($p[0])  $($p[1])°C  負載 $($p[2])%  $($p[3])W  顯示記憶體 $($p[4])/$($p[5]) MB" }
    }
    '最吃記憶體的程式：' + ((Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 5 |
        ForEach-Object { '{0} {1:N0}MB' -f $_.Name, ($_.WorkingSet64 / 1MB) }) -join '、')
}
