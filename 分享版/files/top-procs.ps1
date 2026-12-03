# 「誰在吃效能」：log-temps.ps1 每分鐘記下最吃 CPU、最吃記憶體的前三名程式（Top_CPU／Top_RAM 欄），
# alert-check.ps1、live-view.ps1、summary.ps1 dot-source 這個檔來讀。
# 只記程式名稱（例：chrome），不記視窗標題、開了什麼檔案或網址、命令列參數。
# 同名的多個程序（瀏覽器的分頁、外掛等）合併成一筆，看起來跟工作管理員的「應用程式」分組差不多。

# 不是使用者能處理的系統項目，排除
$script:SkipProcs = 'Idle', 'Memory Compression', 'Secure System', 'Registry'

# 程式名稱去掉會破壞 CSV／格式的字元
function ConvertTo-ProcName([string]$n) { $n -replace '[,|:"\\<>\r\n]', '' }

# 程式清單快照：Get-Process 回傳的物件，CPU 時間是「讀取那一刻」才去抓的，不先存下來的話，
# 前後兩份讀到的會是同一個值、差值幾乎是 0
function Get-ProcSnapshot {
    @(Get-Process | ForEach-Object {
        $t = $_.TotalProcessorTime
        [pscustomobject]@{ Id = $_.Id; ProcessName = $_.ProcessName; Cpu = $(if ($t) { $t.TotalSeconds } else { $null }); WorkingSet64 = $_.WorkingSet64 }
    })
}

# 兩次 Get-ProcSnapshot 之間的 CPU 時間差 → 每支程式佔整顆 CPU 的 %（跟工作管理員「處理程序」頁一樣）
# 回傳 hashtable：程式名稱 → %（小數一位）；同名程序合併
function Get-CpuByApp($before, $after, [double]$seconds) {
    $by = @{}
    if ($seconds -le 0) { return $by }
    $t0 = @{}
    foreach ($p in $before) { if ($null -ne $p.Cpu) { $t0[$p.Id] = $p.Cpu } }
    foreach ($p in $after) {
        if ($p.Id -eq 0 -or $script:SkipProcs -contains $p.ProcessName -or $null -eq $p.Cpu -or -not $t0.ContainsKey($p.Id)) { continue }
        $d = $p.Cpu - $t0[$p.Id]
        if ($d -gt 0) { $by[(ConvertTo-ProcName $p.ProcessName)] += $d }
    }
    $cores = [Environment]::ProcessorCount
    $out = @{}
    foreach ($k in @($by.Keys)) { $out[$k] = [math]::Round($by[$k] / $seconds / $cores * 100, 1) }
    $out
}

# 記憶體用量（工作集，可能比工作管理員多一點）依程式名稱加總，回傳 hashtable：程式名稱 → MB
function Get-RamByApp($procs) {
    $by = @{}
    foreach ($p in $procs) {
        if ($p.Id -eq 0 -or $script:SkipProcs -contains $p.ProcessName) { continue }
        $by[(ConvertTo-ProcName $p.ProcessName)] += $p.WorkingSet64
    }
    $out = @{}
    foreach ($k in @($by.Keys)) { $out[$k] = [math]::Round($by[$k] / 1MB) }
    $out
}

# hashtable 取前 $n 名（≥ $min），回傳 'chrome:35|Code:12'
function Format-Top($by, [int]$n, [double]$min = 1) {
    @($by.Keys | ForEach-Object { [pscustomobject]@{ N = $_; V = [math]::Round($by[$_]) } } |
      Where-Object { $_.V -ge $min } | Sort-Object V -Descending | Select-Object -First $n |
      ForEach-Object { '{0}:{1}' -f $_.N, $_.V }) -join '|'
}

# 最吃 CPU 的前 $n 名，回傳 'chrome:35|Code:12|MsMpEng:5'；都低於 1% 回空字串
function Get-TopCpu($before, $after, [double]$seconds, [int]$n = 3) { Format-Top (Get-CpuByApp $before $after $seconds) $n 1 }

# 最吃記憶體的前 $n 名，回傳 'chrome:2100|Code:900|Teams:600'
function Get-TopRam($procs, [int]$n = 3) { Format-Top (Get-RamByApp $procs) $n 1 }

# ===== 每小時所有程式統計 =====
# 每分鐘只記前三名，一直排第四名的背景程式會看不到；所以另外把「這個小時每支程式的用量」累加在
# logs\apps-hour.json，換小時的時候整理成 logs\apps-YYYY-MM.csv（一小時一支程式一行）。
# 欄位：Hour, App, Seen（這小時出現幾分鐘）, Logged（這小時記了幾分鐘）, CpuAvg（以 Logged 平均，沒出現算 0）,
#       CpuMax, RamAvgMB（以 Seen 平均＝開著的時候平均吃多少）, RamMaxMB
# 只留有份量的程式（平均 CPU ≥0.2%、最高 ≥5%，或平均記憶體 ≥100 MB），一個月約 1～2 MB
$script:AppsHdr = 'Hour,App,Seen,Logged,CpuAvg,CpuMax,RamAvgMB,RamMaxMB'

function Save-AppHour([string]$logDir, $st) {
    $logged = [int]$st.Minutes
    if ($logged -le 0) { return }
    $lines = foreach ($p in $st.Apps.PSObject.Properties) {
        $a = @($p.Value)   # [cpuSum, cpuMax, ramSum, ramMax, seen]
        $seen = [int]$a[4]; if ($seen -le 0) { continue }
        $cpuAvg = [math]::Round([double]$a[0] / $logged, 1); $ramAvg = [math]::Round([double]$a[2] / $seen)
        if ($cpuAvg -lt 0.2 -and [double]$a[1] -lt 5 -and $ramAvg -lt 100) { continue }
        '{0},{1},{2},{3},{4},{5},{6},{7}' -f $st.Hour, $p.Name, $seen, $logged, $cpuAvg, [math]::Round([double]$a[1], 1), $ramAvg, [math]::Round([double]$a[3])
    }
    if (-not $lines) { return }
    $f = Join-Path $logDir ('apps-{0}.csv' -f ([datetime]$st.Hour).ToString('yyyy-MM'))
    if (-not (Test-Path $f)) { $script:AppsHdr | Out-File $f -Encoding utf8 }
    $lines | Out-File $f -Append -Encoding utf8
}

# 記錄器每分鐘呼叫一次：$cpu、$ram 是 Get-CpuByApp／Get-RamByApp 的結果
function Update-AppHour([string]$logDir, $cpu, $ram, [datetime]$now) {
    $f = Join-Path $logDir 'apps-hour.json'
    $hour = $now.ToString('yyyy-MM-dd HH:00')
    $st = $null
    if (Test-Path $f) { try { $st = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $st = $null } }
    if ($st -and $st.Hour -ne $hour) { Save-AppHour $logDir $st; $st = $null }   # 換小時（含睡眠後醒來）：上一小時寫進月檔
    $apps = @{}
    if ($st) { foreach ($p in $st.Apps.PSObject.Properties) { $apps[$p.Name] = @($p.Value) } }
    foreach ($k in @(@($cpu.Keys) + @($ram.Keys) | Select-Object -Unique)) {
        $c = [double]$cpu[$k]; $r = [double]$ram[$k]
        if ($c -le 0 -and $r -lt 10) { continue }   # 幾乎沒用量的小程式不累加，檔案才不會變大
        $a = if ($apps.ContainsKey($k)) { $apps[$k] } else { @(0.0, 0.0, 0.0, 0.0, 0) }
        $apps[$k] = @(([double]$a[0] + $c), [math]::Max([double]$a[1], $c), ([double]$a[2] + $r), [math]::Max([double]$a[3], $r), ([int]$a[4] + 1))
    }
    $min = if ($st) { [int]$st.Minutes + 1 } else { 1 }
    $json = [ordered]@{ Hour = $hour; Minutes = $min; Apps = $apps } | ConvertTo-Json -Depth 4 -Compress
    [IO.File]::WriteAllText("$f.tmp", $json, (New-Object Text.UTF8Encoding $false))
    Move-Item "$f.tmp" $f -Force   # 寫完再換名，不會留下寫一半的檔
}

# 把多筆記錄的 Top_CPU／Top_RAM 合起來：每支程式在這些記錄裡的平均用量（沒上榜的那幾分鐘算 0），由大到小
# 回傳 @([pscustomobject]@{ Name; Avg; Count })；舊記錄沒有這欄就回空陣列
function Get-Culprits($rows, [string]$col, [int]$n = 3) {
    # 只算有這兩欄的記錄（Top_RAM 每筆都有值，可當「新格式」的記號）；升級前的舊記錄不能當 0 平均進去
    $rows = @($rows | Where-Object { $_.Top_RAM }); $agg = @{}; $cnt = @{}
    foreach ($r in $rows) {
        foreach ($e in "$($r.$col)".Split('|')) {
            if ($e -match '^(.+):(\d+(?:\.\d+)?)$') { $agg[$Matches[1]] += [double]$Matches[2]; $cnt[$Matches[1]] += 1 }
        }
    }
    if (-not $agg.Count) { return @() }
    @($agg.Keys | ForEach-Object { [pscustomobject]@{ Name = $_; Avg = $agg[$_] / $rows.Count; Count = $cnt[$_] } } |
      Sort-Object Avg -Descending | Select-Object -First $n)
}

# 'chrome 35%、Code 12%' 或 'chrome 2.1 GB、Code 900 MB'
function Format-Culprits($list, [string]$col, [string]$sep = '、') {
    # 空清單從函式傳回來會變成 $null，要先濾掉，不然會印出「 %」
    (@($list) | Where-Object { $_ -and $_.Name } | ForEach-Object {
        if ($col -eq 'Top_RAM') { if ($_.Avg -ge 1024) { '{0} {1:N1} GB' -f $_.Name, ($_.Avg / 1024) } else { '{0} {1:N0} MB' -f $_.Name, $_.Avg } }
        else { '{0} {1:N0}%' -f $_.Name, $_.Avg }
    }) -join $sep
}
