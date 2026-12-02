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

# ===== 門檻 =====
# 先用下面的預設值，再依 logs\machine-profile.json（log-temps.ps1 每天讀一次機型資料寫的）自動調整：
#   CPU  ：主機板設定的降頻點（ACPI Passive），但不超過強制關機點（ACPI Critical）減 10；
#          沒有降頻點就用關機點減 10；都沒有用 95；最後限制在 85～100
#   顯卡 ：NVIDIA 用驅動回報的目標溫度（GPU Target）；沒有就用降速溫度（Slowdown）減 5；都沒有用 87
#          內顯（Intel／AMD）跟 CPU 同一顆晶片，GPU_C 就是溫度區，不另外判斷，交給 CPU 門檻
#   SSD、記憶體：各機型差不多，用固定值
# 想固定用自己的數字，填在 $OVERRIDE，例：@{ CPU_WARN = 90; GPU_WARN = 83 }
$SSD_WARN = 80   # SSD 持續 ≥ 此溫度 → 警告
$SSD_CRIT = 85   # SSD 任一筆 ≥ 此溫度 → 危險
$CPU_WARN = 95   # CPU 持續 ≥ 此溫度 → 警告（溫度區數值）
$GPU_WARN = 87   # 獨顯持續 ≥ 此溫度 → 警告
$RAM_LOW  = 500  # 可用記憶體持續 < 此 MB → 警告
$SUSTAIN  = 3    # 「持續」= 至少幾筆（每分鐘一筆）
$COOLDOWN_HOURS = 3
$OVERRIDE = @{}

$GPU_CHECK = $true
$basis = [ordered]@{ CPU = '預設值 95°C（讀不到機型資料）'; GPU = '預設值 87°C（讀不到機型資料）' }
$profFile = Join-Path $logDir 'machine-profile.json'
$prof = if (Test-Path $profFile) { Get-Content $profFile -Raw -Encoding UTF8 | ConvertFrom-Json }
if ($prof) {
    # 有些筆電把降頻點設得跟關機點幾乎一樣（實測 Acer Swift SFG14-75：109／110°C），
    # 照用等於快關機才通知，所以不超過「關機點減 10」
    if ($prof.AcpiPassiveC -and $prof.AcpiCriticalC -and [int]$prof.AcpiPassiveC -gt [int]$prof.AcpiCriticalC - 10) {
        $CPU_WARN = [int]$prof.AcpiCriticalC - 10
        $basis.CPU = "強制關機點 $($prof.AcpiCriticalC)°C 減 10（主機板的降頻點 $($prof.AcpiPassiveC)°C 太接近關機點，不採用）"
    } elseif ($prof.AcpiPassiveC) {
        $CPU_WARN = [int]$prof.AcpiPassiveC; $basis.CPU = "主機板設定的降頻點 $($prof.AcpiPassiveC)°C"
    } elseif ($prof.AcpiCriticalC) {
        $CPU_WARN = [int]$prof.AcpiCriticalC - 10; $basis.CPU = "強制關機點 $($prof.AcpiCriticalC)°C 減 10"
    } else { $basis.CPU = '預設值 95°C（主機板沒提供降頻點）' }
    # 合理範圍 85～100：
    # - 太低：降頻點可能屬於「機殼表面」溫度區（例 60～70°C），但 CPU_C 取的是所有溫度區最高值，會一直誤報
    # - 太高：Intel／AMD 晶片最高約 100～105°C，溫度區又比晶片低，超過 100 等於永遠不會通知
    if ($CPU_WARN -lt 85) { $basis.CPU += "；低於 85°C 不合理，改用 85°C"; $CPU_WARN = 85 }
    if ($CPU_WARN -gt 100) { $basis.CPU += "；高於 100°C 等於不會通知，改用 100°C"; $CPU_WARN = 100 }
    if (-not $prof.Nvidia) {
        $GPU_CHECK = $false; $basis.GPU = "不另外判斷：內顯（$($prof.Gpu)）跟 CPU 同一顆晶片，看 CPU 門檻"
    } elseif ($prof.NvTargetC) {
        $GPU_WARN = [int]$prof.NvTargetC; $basis.GPU = "NVIDIA 驅動回報的目標溫度 $($prof.NvTargetC)°C"
    } elseif ($prof.NvSlowdownC) {
        $GPU_WARN = [int]$prof.NvSlowdownC - 5; $basis.GPU = "NVIDIA 降速溫度 $($prof.NvSlowdownC)°C 減 5"
    } else { $basis.GPU = '預設值 87°C（驅動沒回報降頻溫度，或還沒在插電時查過）' }
}
foreach ($k in $OVERRIDE.Keys) {
    Set-Variable -Name $k -Value $OVERRIDE[$k]
    if ($k -eq 'CPU_WARN') { $basis.CPU = "自訂 $($OVERRIDE[$k])°C" }
    if ($k -eq 'GPU_WARN') { $basis.GPU = "自訂 $($OVERRIDE[$k])°C"; $GPU_CHECK = $true }
}
# 寫出目前生效的門檻，給 summary.ps1、live-view.ps1 讀。先寫暫存檔再換名，避免別人讀到寫一半的檔
$thrFile = Join-Path $logDir 'thresholds.json'
[ordered]@{ Model = $prof.Model; CPU_WARN = $CPU_WARN; GPU_WARN = $GPU_WARN; GPU_CHECK = $GPU_CHECK
            SSD_WARN = $SSD_WARN; SSD_CRIT = $SSD_CRIT; RAM_LOW = $RAM_LOW; CpuBasis = $basis.CPU; GpuBasis = $basis.GPU } |
    ConvertTo-Json | Out-File "$thrFile.tmp" -Encoding utf8
Move-Item "$thrFile.tmp" $thrFile -Force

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
    # 內顯電腦的舊記錄沒有 CPU_C，但 GPU_C 就是同一個溫度區
    if (-not $GPU_CHECK -and -not $cpuT.Count) { $cpuT = $gpu }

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
        $issues += @{ Key='cpu_hot'; Title="CPU 過熱：最高 $cpuMax°C（門檻 $CPU_WARN°C）"
            Body='CPU 已達這台電腦的降頻溫度。切到「平衡/靜音」模式，並讓進風口保持通風。'
            Detail='解法：1) 改用「平衡」效能模式或降低 CPU 功耗上限 2) 筆電放硬桌面、墊高後方或用散熱墊 3) 沒在跑重度工作也常這麼燙，可能是灰塵堵住或散熱膏老化，建議清灰／換散熱膏' }
    }

    $gpuMax = ($gpu | Measure-Object -Maximum).Maximum
    if ($GPU_CHECK -and ($gpu | Where-Object { $_ -ge $GPU_WARN }).Count -ge $SUSTAIN) {
        $issues += @{ Key='gpu_hot'; Title="顯卡過熱：最高 $gpuMax°C（門檻 $GPU_WARN°C）"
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
    # 22:00 電腦關機或睡眠時，排程會在下次開機補跑（不管幾點醒來）；22:00 前跑的都是補跑，算前一天，
    # 不然會報出「今天 0 筆」
    $day  = if ((Get-Date).Hour -lt 22) { (Get-Date).Date.AddDays(-1) } else { (Get-Date).Date }
    $rows = @(Get-Rows $day | Where-Object { [datetime]$_.Time -lt $day.AddDays(1) })
    $n    = $rows.Count
    function Stat($col) {
        $v = @($rows | ForEach-Object { Num $_.$col } | Where-Object { $_ -ne $null })
        if ($v.Count) { $m = $v | Measure-Object -Maximum -Average -Minimum; @{Max=$m.Maximum; Avg=[math]::Round($m.Average,1); Min=$m.Minimum} } else { @{Max='-';Avg='-';Min='-'} }
    }
    $s = Stat 'SSD_C'; $g = Stat 'GPU_C'; $gl = Stat 'GPU_Load'; $c = Stat 'CPU_Load'; $ct = Stat 'CPU_C'; $r = Stat 'FreeRAM_MB'
    $cpuHot = @($rows | Where-Object { (Num $_.CPU_C) -ge $CPU_WARN }).Count
    $ssdHot = @($rows | Where-Object { (Num $_.SSD_C) -ge $SSD_WARN }).Count
    $gpuHot = if ($GPU_CHECK) { @($rows | Where-Object { (Num $_.GPU_C) -ge $GPU_WARN }).Count } else { '-' }
    $gpuThr = if ($GPU_CHECK) { "≥$GPU_WARN°C" } else { '（內顯，看 CPU 門檻）' }
    $ramLow = @($rows | Where-Object { $v = Num $_.FreeRAM_MB; $v -ne $null -and $v -lt $RAM_LOW }).Count
    $issues = Find-Issues $rows $false

    $report = @"
===== {0:yyyy-MM-dd} 每日報告 =====
記錄筆數：$n（約 $n 分鐘開機時間）
門檻依據：CPU $($basis.CPU)；顯卡 $($basis.GPU)
SSD 溫度：最高 $($s.Max)°C／平均 $($s.Avg)°C；≥$SSD_WARN°C 共 $ssdHot 分鐘
GPU 溫度：最高 $($g.Max)°C／平均 $($g.Avg)°C；$gpuThr 共 $gpuHot 分鐘；平均負載 $($gl.Avg)%
CPU 溫度：最高 $($ct.Max)°C／平均 $($ct.Avg)°C；≥$CPU_WARN°C 共 $cpuHot 分鐘
CPU 負載：平均 $($c.Avg)%／最高 $($c.Max)%
可用記憶體：最低 $($r.Min) MB／平均 $($r.Avg) MB；<$RAM_LOW MB 共 $ramLow 分鐘
狀態：$(if ($issues.Count) { ($issues | ForEach-Object { $_.Title }) -join '；' } else { '正常 ✅' })
$(($issues | ForEach-Object { '  → ' + $_.Detail }) -join "`r`n")

"@ -f $day
    $report | Out-File $daily -Append -Encoding utf8

    if ($issues.Count) {
        Write-Alert "每日報告：$(($issues | ForEach-Object { $_.Title }) -join '；')"
        Show-Toast "今日硬體報告：$($issues.Count) 項異常" (($issues | ForEach-Object { $_.Title }) -join "`n")
    }
}
