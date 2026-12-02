# 異常偵測與提醒：讀取 log-temps.ps1 產生的 CSV，發現異常就跳 Windows 通知並附解決方案。
#   -Mode Check  ：每 15 分鐘檢查最近 15 分鐘（同類提醒 3 小時內不重複）
#   -Mode Daily  ：每天晚上統計當天，寫入 logs\daily-report.txt；有異常才跳通知
#   -Test        ：送一則測試通知
param([ValidateSet('Check','Daily')][string]$Mode = 'Check', [switch]$Test)

$ErrorActionPreference = 'SilentlyContinue'
$root    = $PSScriptRoot
$logDir  = Join-Path $root 'logs'
$alerts  = Join-Path $logDir 'alerts.log'
$daily   = Join-Path $logDir 'daily-report.txt'
$state   = Join-Path $logDir 'alert-state.json'

# ===== 門檻（可自行調整）=====
$SSD_WARN = 80   # SSD 持續 ≥ 此溫度 → 警告
$SSD_CRIT = 85   # SSD 任一筆 ≥ 此溫度 → 危險
$CPU_WARN = 95   # CPU 持續 ≥ 此溫度 → 警告（溫度區數值，接近降頻）
$GPU_WARN = 87  # GPU 持續 ≥ 此溫度 → 警告（RTX 50 筆電約 87°C 開始降頻）
$RAM_LOW  = 500  # 可用記憶體持續 < 此 MB → 警告
$SUSTAIN  = 3    # 「持續」= 至少幾筆（每分鐘一筆）
$COOLDOWN_HOURS = 3

function Show-Toast([string]$title, [string]$body) {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
    $t = [Security.SecurityElement]::Escape($title); $b = [Security.SecurityElement]::Escape($body)
    $uri = 'file:///' + ($alerts -replace '\\','/')
    $xmlText = "<toast activationType='protocol' launch='$uri'><visual><binding template='ToastGeneric'><text>$t</text><text>$b</text><text placement='attribution'>機醫 RigDoc · 點擊查看完整記錄</text></binding></visual><actions><action content='關閉' arguments='dismiss' activationType='system'/></actions></toast>"
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument; $xml.LoadXml($xmlText)
    $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show([Windows.UI.Notifications.ToastNotification]::new($xml))
}

function Write-Alert([string]$text) {
    ("[{0:yyyy-MM-dd HH:mm}] {1}" -f (Get-Date), $text) | Out-File $alerts -Append -Encoding utf8
}

function Get-Rows([datetime]$since) {
    # 只讀 $since 之後的月份檔；只看最近一小時內（每 15 分鐘的檢查）就只讀檔尾，
    # 月底記錄檔四萬多行時不用整檔解析
    $tailN = if (((Get-Date) - $since).TotalMinutes -le 60) { 90 } else { 0 }
    Get-ChildItem $logDir -Filter 'temps-*.csv' | Sort-Object Name |
        Where-Object { $_.Name -ge ('temps-{0:yyyy-MM}.csv' -f $since) } |
        ForEach-Object {
            if ($tailN) {
                $hdr = Get-Content $_.FullName -TotalCount 1 -Encoding UTF8
                @($hdr) + @(Get-Content $_.FullName -Tail $tailN -Encoding UTF8 | Where-Object { $_ -ne $hdr }) | ConvertFrom-Csv
            } else { Import-Csv $_.FullName }
        } |
        Where-Object { $_.Time -and [datetime]$_.Time -ge $since }
}

function Num($v) { if ("$v" -match '^\s*-?[\d.]+\s*$') { [double]$v } else { $null } }

# 回傳 @(@{Key; Title; Body; Detail}, ...)
function Find-Issues($rows, [bool]$checkGap) {
    $issues = @()
    $ssd = @($rows | ForEach-Object { Num $_.SSD_C } | Where-Object { $_ -ne $null })
    $gpu = @($rows | ForEach-Object { Num $_.GPU_C } | Where-Object { $_ -ne $null })
    $ram = @($rows | ForEach-Object { Num $_.FreeRAM_MB } | Where-Object { $_ -ne $null })
    $cpuT = @($rows | ForEach-Object { Num $_.CPU_C } | Where-Object { $_ -ne $null })

    $ssdMax = ($ssd | Measure-Object -Maximum).Maximum
    if ($ssdMax -ge $SSD_CRIT) {
        $issues += @{ Key='ssd_crit'; Title="⚠️ SSD 溫度危險：$ssdMax°C"
            Body='立即暫停大量下載/解壓/複製；確認筆電底部進風口沒被擋住，墊高後座。'
            Detail='SSD 長時間 85°C 以上會降速並加速老化。解法：1) 暫停大量寫入 2) 筆電放硬桌面並墊高後方 3) 加裝 M.2 散熱片（石墨烯或薄鋁片，約 100～300 元，注意厚度）4) 檢查是否有程式在背景大量寫入（工作管理員 → 磁碟欄排序）' }
    } elseif (($ssd | Where-Object { $_ -ge $SSD_WARN }).Count -ge $SUSTAIN) {
        $issues += @{ Key='ssd_warn'; Title="SSD 溫度偏高：最高 $ssdMax°C"
            Body='持續 80°C 以上。檢查是否在大量寫入，並讓筆電底部通風。'
            Detail='解法：1) 工作管理員 → 磁碟欄排序，找出大量寫入的程式 2) 筆電底部保持通風、勿放床或軟墊上 3) 若經常發生，考慮加 M.2 散熱片' }
    }

    $cpuMax = ($cpuT | Measure-Object -Maximum).Maximum
    if (($cpuT | Where-Object { $_ -ge $CPU_WARN }).Count -ge $SUSTAIN) {
        $issues += @{ Key='cpu_hot'; Title="CPU 過熱：最高 $cpuMax°C"
            Body='CPU 已接近降頻溫度。切到「平衡/靜音」模式，並讓進風口保持通風。'
            Detail='解法：1) 改用「平衡」效能模式或降低 CPU 功耗上限 2) 筆電放硬桌面、墊高後方或用散熱墊 3) 沒在跑重度工作也常這麼燙，可能是灰塵堵住或散熱膏老化，建議清灰／換散熱膏' }
    }

    $gpuMax = ($gpu | Measure-Object -Maximum).Maximum
    if (($gpu | Where-Object { $_ -ge $GPU_WARN }).Count -ge $SUSTAIN) {
        $issues += @{ Key='gpu_hot'; Title="顯卡／晶片過熱：最高 $gpuMax°C"
            Body='已達降頻溫度。切到「平衡/靜音」模式或降 GPU 功耗，並改善通風。'
            Detail='解法：1) 改用「平衡」效能模式，或在 GPU 設定降低功耗上限/鎖幀（遊戲開垂直同步或限 FPS）2) 使用散熱墊、墊高後方 3) 若長期都這樣，可能需清灰（約一年一次）' }
    }

    if (($ram | Where-Object { $_ -lt $RAM_LOW }).Count -ge 5) {
        $ramMin = ($ram | Measure-Object -Minimum).Minimum
        $issues += @{ Key='ram_low'; Title="記憶體快用完：最低剩 $ramMin MB"
            Body='系統會變慢並大量寫入分頁檔。可關閉不用的程式或瀏覽器分頁。'
            Detail='解法：1) 關閉不用的程式與瀏覽器分頁（工作管理員 → 記憶體欄排序找出元兇）2) 經常發生的話，考慮加裝記憶體' }
    }

    if ($checkGap) {
        $lastTime = Get-ChildItem $logDir -Filter 'temps-*.csv' | Sort-Object Name | Select-Object -Last 1 |
                    ForEach-Object { "$(Get-Content $_.FullName -Tail 1 -Encoding UTF8)".Split(',')[0] -as [datetime] }
        if (-not $lastTime -or ((Get-Date) - $lastTime).TotalMinutes -gt 20) {
            $issues += @{ Key='logger_stopped'; Title='機醫 RigDoc 的背景記錄好像停了'
                Body='超過 20 分鐘沒有新的記錄，請確認排程 RigDoc-Temps。'
                Detail='解法：重新執行安裝包裡的「安裝.bat」' }
        }
    }
    return ,$issues
}

if ($Test) {
    Show-Toast '機醫 RigDoc 測試通知' '看到這則就代表提醒功能正常。點擊可開啟 alerts.log。'
    Write-Alert '測試通知'
    return
}

if ($Mode -eq 'Check') {
    $st = @{}
    if (Test-Path $state) { (Get-Content $state -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $st[$_.Name] = $_.Value } }
    # 上次檢查若在 25 分鐘內，代表電腦一直醒著，才判斷「記錄中斷」；剛從睡眠/關機醒來則跳過，避免誤報
    $awake = $st['last_check'] -and (((Get-Date) - [datetime]$st['last_check']).TotalMinutes -le 25)
    $st['last_check'] = (Get-Date).ToString('s')

    $rows   = @(Get-Rows (Get-Date).AddMinutes(-15))
    $issues = Find-Issues $rows ([bool]$awake)
    foreach ($i in $issues) {
        $lastAt = if ($st[$i.Key]) { [datetime]$st[$i.Key] } else { [datetime]::MinValue }
        if (((Get-Date) - $lastAt).TotalHours -lt $COOLDOWN_HOURS) { continue }
        Write-Alert "$($i.Title) | $($i.Detail)"
        Show-Toast $i.Title $i.Body
        $st[$i.Key] = (Get-Date).ToString('s')
    }
    $st | ConvertTo-Json | Out-File $state -Encoding utf8
}

if ($Mode -eq 'Daily') {
    $rows = @(Get-Rows (Get-Date).Date)
    $n    = $rows.Count
    function Stat($col) {
        $v = @($rows | ForEach-Object { Num $_.$col } | Where-Object { $_ -ne $null })
        if ($v.Count) { $m = $v | Measure-Object -Maximum -Average -Minimum; @{Max=$m.Maximum; Avg=[math]::Round($m.Average,1); Min=$m.Minimum} } else { @{Max='-';Avg='-';Min='-'} }
    }
    $s = Stat 'SSD_C'; $g = Stat 'GPU_C'; $gl = Stat 'GPU_Load'; $c = Stat 'CPU_Load'; $ct = Stat 'CPU_C'; $r = Stat 'FreeRAM_MB'
    $cpuHot = @($rows | Where-Object { (Num $_.CPU_C) -ge $CPU_WARN }).Count
    $ssdHot = @($rows | Where-Object { (Num $_.SSD_C) -ge $SSD_WARN }).Count
    $gpuHot = @($rows | Where-Object { (Num $_.GPU_C) -ge $GPU_WARN }).Count
    $ramLow = @($rows | Where-Object { $v = Num $_.FreeRAM_MB; $v -ne $null -and $v -lt $RAM_LOW }).Count
    $issues = Find-Issues $rows $false

    $report = @"
===== {0:yyyy-MM-dd} 每日報告 =====
記錄筆數：$n（約 $n 分鐘開機時間）
SSD 溫度：最高 $($s.Max)°C／平均 $($s.Avg)°C；≥$SSD_WARN°C 共 $ssdHot 分鐘
GPU 溫度：最高 $($g.Max)°C／平均 $($g.Avg)°C；≥$GPU_WARN°C 共 $gpuHot 分鐘；平均負載 $($gl.Avg)%
CPU 溫度：最高 $($ct.Max)°C／平均 $($ct.Avg)°C；≥$CPU_WARN°C 共 $cpuHot 分鐘
CPU 負載：平均 $($c.Avg)%／最高 $($c.Max)%
可用記憶體：最低 $($r.Min) MB／平均 $($r.Avg) MB；<$RAM_LOW MB 共 $ramLow 分鐘
狀態：$(if ($issues.Count) { ($issues | ForEach-Object { $_.Title }) -join '；' } else { '正常 ✅' })
$(($issues | ForEach-Object { '  → ' + $_.Detail }) -join "`r`n")

"@ -f (Get-Date)
    $report | Out-File $daily -Append -Encoding utf8

    if ($issues.Count) {
        Write-Alert "每日報告：$(($issues | ForEach-Object { $_.Title }) -join '；')"
        Show-Toast "今日硬體報告：$($issues.Count) 項異常" (($issues | ForEach-Object { $_.Title }) -join "`n")
    }
}
