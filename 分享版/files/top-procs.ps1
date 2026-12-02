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

# 兩次 Get-ProcSnapshot 之間的 CPU 時間差 → 佔整顆 CPU 的 %（跟工作管理員「處理程序」頁一樣），取前 $n 名
# 回傳 'chrome:35|Code:12|MsMpEng:5'；都低於 1% 回空字串
function Get-TopCpu($before, $after, [double]$seconds, [int]$n = 3) {
    if ($seconds -le 0) { return '' }
    $t0 = @{}
    foreach ($p in $before) { if ($null -ne $p.Cpu) { $t0[$p.Id] = $p.Cpu } }
    $by = @{}
    foreach ($p in $after) {
        if ($p.Id -eq 0 -or $script:SkipProcs -contains $p.ProcessName -or $null -eq $p.Cpu -or -not $t0.ContainsKey($p.Id)) { continue }
        $d = $p.Cpu - $t0[$p.Id]
        if ($d -gt 0) { $by[$p.ProcessName] += $d }
    }
    $cores = [Environment]::ProcessorCount
    @($by.Keys | ForEach-Object { [pscustomobject]@{ N = $_; V = [math]::Round($by[$_] / $seconds / $cores * 100) } } |
      Where-Object { $_.V -ge 1 } | Sort-Object V -Descending | Select-Object -First $n |
      ForEach-Object { '{0}:{1}' -f (ConvertTo-ProcName $_.N), $_.V }) -join '|'
}

# 記憶體用量（工作集，可能比工作管理員多一點）依程式名稱加總，取前 $n 名，單位 MB
# 回傳 'chrome:2100|Code:900|Teams:600'
function Get-TopRam($procs, [int]$n = 3) {
    @($procs | Where-Object { $_.Id -ne 0 -and $script:SkipProcs -notcontains $_.ProcessName } | Group-Object ProcessName |
      ForEach-Object { [pscustomobject]@{ N = $_.Name; V = [math]::Round(($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB) } } |
      Sort-Object V -Descending | Select-Object -First $n |
      ForEach-Object { '{0}:{1}' -f (ConvertTo-ProcName $_.N), $_.V }) -join '|'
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
