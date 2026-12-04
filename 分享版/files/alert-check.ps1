# 異常偵測與提醒：讀取 log-temps.ps1 產生的 CSV，發現異常就跳 Windows 通知並附解決方案。
#   -Mode Check  ：每 15 分鐘（整點、15、30、45 分）檢查上次檢查以來的記錄（同類提醒 3 小時內不重複）；
#                  到了 settings.txt 設定的報告時間就順便寫報告（logs\daily-report.txt）；
#                  每天第一次執行時清掉超過 $KEEP_MONTHS 個月的記錄、查一次 GitHub 有沒有新版（只提醒，不自動下載）
#   -Mode Daily  ：馬上補寫最近一份報告（不管時間到了沒），並做上面的每日維護；手動或測試用
#   -Test        ：送一則測試通知
param([ValidateSet('Check','Daily')][string]$Mode = 'Check', [switch]$Test)

$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'lang.ps1')
. (Join-Path $PSScriptRoot 'top-procs.ps1')
$root    = $PSScriptRoot
$logDir  = Join-Path $root 'logs'
$alerts  = Join-Path $logDir 'alerts.log'
$daily   = Join-Path $logDir 'daily-report.txt'
$state   = Join-Path $logDir 'alert-state.json'
$version = "$(Get-Content (Join-Path $root 'VERSION') -TotalCount 1 -Encoding UTF8)".Trim()
$KEEP_MONTHS = 6          # 記錄檔保留幾個月
$UPDATE_CHECK = $true     # 每天查一次有沒有新版；不想連網改成 $false
$REPO = 'Agagu-Dev/AgaguRigDoc'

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
$THROTTLE_PERF = 50   # 插電、CPU 負載 ≥25% 時，CPU 效能 % 低於此值算被限速（正常約 100～175%，被限速常卡在 20～25%）
$THROTTLE_MIN  = 5    # 被限速累計幾分鐘才通知
$CORE_TJ_MARGIN = 5   # 精準溫度模組：Intel 核心離 TjMax（降頻點）≤ 此值 → 警告
$CORE_WARN      = 90  # 精準溫度模組：讀不到 TjMax（AMD 等）時，核心 ≥ 此溫度 → 警告
$COOLDOWN_HOURS = 3
$OVERRIDE = @{}

$GPU_CHECK = $true
$basis = [ordered]@{ CPU = (L '預設值 95°C（讀不到機型資料）' 'default 95°C (no machine profile)')
                     GPU = (L '預設值 87°C（讀不到機型資料）' 'default 87°C (no machine profile)') }
$profFile = Join-Path $logDir 'machine-profile.json'
$prof = if (Test-Path $profFile) { Get-Content $profFile -Raw -Encoding UTF8 | ConvertFrom-Json }
if ($prof) {
    # 有些筆電把降頻點設得跟關機點幾乎一樣（實測 Acer Swift SFG14-75：109／110°C），
    # 照用等於快關機才通知，所以不超過「關機點減 10」
    if ($prof.AcpiPassiveC -and $prof.AcpiCriticalC -and [int]$prof.AcpiPassiveC -gt [int]$prof.AcpiCriticalC - 10) {
        $CPU_WARN = [int]$prof.AcpiCriticalC - 10
        $basis.CPU = L "強制關機點 $($prof.AcpiCriticalC)°C 減 10（主機板的降頻點 $($prof.AcpiPassiveC)°C 太接近關機點，不採用）" `
                       "shutdown point $($prof.AcpiCriticalC)°C minus 10 (firmware throttle point $($prof.AcpiPassiveC)°C is too close to shutdown, ignored)"
    } elseif ($prof.AcpiPassiveC) {
        $CPU_WARN = [int]$prof.AcpiPassiveC
        $basis.CPU = L "主機板設定的降頻點 $($prof.AcpiPassiveC)°C" "firmware throttle point $($prof.AcpiPassiveC)°C"
    } elseif ($prof.AcpiCriticalC) {
        $CPU_WARN = [int]$prof.AcpiCriticalC - 10
        $basis.CPU = L "強制關機點 $($prof.AcpiCriticalC)°C 減 10" "shutdown point $($prof.AcpiCriticalC)°C minus 10"
    } else { $basis.CPU = L '預設值 95°C（主機板沒提供降頻點）' 'default 95°C (firmware reports no throttle point)' }
    # 合理範圍 85～100：
    # - 太低：降頻點可能屬於「機殼表面」溫度區（例 60～70°C），但 CPU_C 取的是所有溫度區最高值，會一直誤報
    # - 太高：Intel／AMD 晶片最高約 100～105°C，溫度區又比晶片低，超過 100 等於永遠不會通知
    if ($CPU_WARN -lt 85) { $basis.CPU += (L "；低於 85°C 不合理，改用 85°C" "; below 85°C is implausible, using 85°C"); $CPU_WARN = 85 }
    if ($CPU_WARN -gt 100) { $basis.CPU += (L "；高於 100°C 等於不會通知，改用 100°C" "; above 100°C would never alert, using 100°C"); $CPU_WARN = 100 }
    if (-not $prof.Nvidia) {
        $GPU_CHECK = $false
        $basis.GPU = L "不另外判斷：內顯（$($prof.Gpu)）跟 CPU 同一顆晶片，看 CPU 門檻" `
                       "not checked separately: integrated GPU ($($prof.Gpu)) shares the CPU die, covered by the CPU limit"
    } elseif ($prof.NvTargetC) {
        $GPU_WARN = [int]$prof.NvTargetC
        $basis.GPU = L "NVIDIA 驅動回報的目標溫度 $($prof.NvTargetC)°C" "NVIDIA driver target temperature $($prof.NvTargetC)°C"
    } elseif ($prof.NvSlowdownC) {
        $GPU_WARN = [int]$prof.NvSlowdownC - 5
        $basis.GPU = L "NVIDIA 降速溫度 $($prof.NvSlowdownC)°C 減 5" "NVIDIA slowdown temperature $($prof.NvSlowdownC)°C minus 5"
    } else { $basis.GPU = L '預設值 87°C（驅動沒回報降頻溫度，或還沒在插電時查過）' 'default 87°C (driver reports no limit, or not yet queried on AC power)' }
}
foreach ($k in $OVERRIDE.Keys) {
    Set-Variable -Name $k -Value $OVERRIDE[$k]
    if ($k -eq 'CPU_WARN') { $basis.CPU = L "自訂 $($OVERRIDE[$k])°C" "custom $($OVERRIDE[$k])°C" }
    if ($k -eq 'GPU_WARN') { $basis.GPU = L "自訂 $($OVERRIDE[$k])°C" "custom $($OVERRIDE[$k])°C"; $GPU_CHECK = $true }
}
if (Test-Path (Join-Path $root 'lhm\LibreHardwareMonitorLib.dll')) {
    $basis.CPU = (L "精準溫度模組：核心離降頻點 ≤$CORE_TJ_MARGIN°C（讀不到降頻點時 ≥$CORE_WARN°C）；核心溫度讀不到時才用溫度區：" `
                    "precise module: cores within $CORE_TJ_MARGIN°C of TjMax (≥$CORE_WARN°C if TjMax is unknown); thermal zone only when cores can't be read: ") + $basis.CPU
}
# 寫出目前生效的門檻，給 summary.ps1、web.ps1 讀。先寫暫存檔再換名，避免別人讀到寫一半的檔
$thrFile = Join-Path $logDir 'thresholds.json'
[ordered]@{ Model = $prof.Model; CPU_WARN = $CPU_WARN; GPU_WARN = $GPU_WARN; GPU_CHECK = $GPU_CHECK
            SSD_WARN = $SSD_WARN; SSD_CRIT = $SSD_CRIT; RAM_LOW = $RAM_LOW; THROTTLE_PERF = $THROTTLE_PERF
            CORE_TJ_MARGIN = $CORE_TJ_MARGIN; CORE_WARN = $CORE_WARN
            PreciseTemp = (Test-Path (Join-Path $root 'lhm\LibreHardwareMonitorLib.dll'))
            CpuBasis = $basis.CPU; GpuBasis = $basis.GPU; Version = $version } |
    ConvertTo-Json | Out-File "$thrFile.tmp" -Encoding utf8
Move-Item "$thrFile.tmp" $thrFile -Force

function Show-Toast([string]$title, [string]$body, [string]$open = $alerts) {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
    $t = [Security.SecurityElement]::Escape($title); $b = [Security.SecurityElement]::Escape($body)
    $uri = [Security.SecurityElement]::Escape('file:///' + ($open -replace '\\','/'))
    $xmlText = "<toast activationType='protocol' launch='$uri'><visual><binding template='ToastGeneric'><text>$t</text><text>$b</text><text placement='attribution'>$AppName · $(L '點擊查看完整記錄' 'click for full details')</text></binding></visual><actions><action content='$(L '關閉' 'Dismiss')' arguments='dismiss' activationType='system'/></actions></toast>"
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument; $xml.LoadXml($xmlText)
    $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show([Windows.UI.Notifications.ToastNotification]::new($xml))
}

function Write-Alert([string]$text) {
    ("[{0:yyyy-MM-dd HH:mm}] {1}" -f (Get-Date), $text) | Out-File $alerts -Append -Encoding utf8
}

function Get-Rows([datetime]$since, [datetime]$until = [datetime]::MaxValue) {
    # 只讀 $since 之後的月份檔；兩天內的範圍只讀檔尾（每分鐘最多一筆，多讀 30 筆當餘裕），
    # 月底記錄檔四萬多行時不用整檔解析
    $mins  = ((Get-Date) - $since).TotalMinutes
    $tailN = if ($mins -le 2880) { [int]$mins + 30 } else { 0 }
    $all = Get-ChildItem $logDir -Filter 'temps-*.csv' | Sort-Object Name |
        Where-Object { $_.Name -ge ('temps-{0:yyyy-MM}.csv' -f $since.AddMonths(-1)) } |
        ForEach-Object {
            if ($tailN) {
                $hdr = Get-Content $_.FullName -TotalCount 1 -Encoding UTF8
                @($hdr) + @(Get-Content $_.FullName -Tail $tailN -Encoding UTF8 | Where-Object { $_ -ne $hdr }) | ConvertFrom-Csv
            } else { Import-Csv $_.FullName }
        } | Where-Object { $_.Time -as [datetime] }
    # 每筆記錄代表幾分鐘（W 欄）：平常每分鐘一筆＝1；睡眠待命時每 10 分鐘才記一筆（log-temps.ps1）＝10。
    # 「持續幾分鐘」一律用 Mins 加總 W，不能數筆數，不然待命中（放包包裡）過熱永遠湊不滿門檻。
    # 跟上一筆隔超過 15 分鐘是關機或真的睡著，不知道中間怎樣，只算 1。上一筆可能在 $since 之前，所以先算再篩
    $prev = $null
    foreach ($r in $all) {
        $t = [datetime]$r.Time; $w = 1
        if ($prev) { $g = ($t - $prev).TotalMinutes; if ($g -gt 1.5 -and $g -le 15) { $w = [int][math]::Round($g) } }
        $prev = $t
        if ($t -ge $since -and $t -lt $until) { $r | Add-Member -NotePropertyName W -NotePropertyValue $w -PassThru }
    }
}

function Num($v) { if ("$v" -match '^\s*-?[\d.]+\s*$') { [double]$v } else { $null } }
# 這些記錄共代表幾分鐘（見 Get-Rows 的 W）
function Mins($rows) { $s = (@($rows) | Where-Object { $_ } | Measure-Object W -Sum).Sum; if ($s) { [int]$s } else { 0 } }

# 這一筆是否被限速：插電，且（CPU 負載 ≥25% 但效能 % 低於門檻，或主機板回報降頻 <100%）
function Test-Throttled($r) {
    if ($r.AC -ne '1') { return $false }
    $load = Num $r.CPU_Load; $perf = Num $r.CPU_Perf; $tz = Num $r.TZ_Limit
    (($load -ne $null -and $perf -ne $null -and $load -ge 25 -and $perf -lt $THROTTLE_PERF) -or
     ($tz -ne $null -and $tz -lt 100))
}

# 通知加上「當時是誰在吃」：從出問題的那幾筆記錄的 Top_CPU／Top_RAM 算前三名，放在內文最前面
function Add-Who($issue, $rs, [string]$col) {
    $w = Format-Culprits (Get-Culprits $rs $col) $col (L '、' ', ')
    if (-not $w) { return }   # 1.0.2 之前的舊記錄沒有這欄
    $t = if ($col -eq 'Top_RAM') { L "當時最吃記憶體：$w" "Top memory users at the time: $w" } else { L "當時最吃 CPU：$w" "Top CPU users at the time: $w" }
    $issue.Body   = $t + (L '。' '. ') + $issue.Body
    $issue.Detail = $t + (L '。' '. ') + $issue.Detail
}

# 回傳 @(@{Key; Title; Body; Detail}, ...)
function Find-Issues($rows, [bool]$checkGap) {
    $issues = @()
    # 「持續」一律看分鐘數（Mins），不是筆數：睡眠待命時一筆代表 10 分鐘
    $ssdRows = @($rows | Where-Object { (Num $_.SSD_C) -ne $null })
    $ssdMax  = ($ssdRows | ForEach-Object { Num $_.SSD_C } | Measure-Object -Maximum).Maximum
    # 內顯電腦的舊記錄沒有 CPU_C，但 GPU_C 就是同一個溫度區
    $cpuCol = 'CPU_C'
    if (-not $GPU_CHECK -and -not @($rows | Where-Object { (Num $_.CPU_C) -ne $null }).Count) { $cpuCol = 'GPU_C' }

    if ($ssdMax -ge $SSD_CRIT) {
        $issues += @{ Key='ssd_crit'; Title=(L "⚠️ SSD 溫度危險：$ssdMax°C" "⚠️ SSD temperature critical: $ssdMax°C")
            Body=(L '立即暫停大量下載/解壓/複製；確認筆電底部進風口沒被擋住，墊高後座。' 'Pause large downloads/extraction/copies now; make sure the bottom air intake is not blocked and raise the back of the laptop.')
            Detail=(L 'SSD 長時間 85°C 以上會降速並加速老化。解法：1) 暫停大量寫入 2) 筆電放硬桌面並墊高後方 3) 加裝 M.2 散熱片（石墨烯或薄鋁片，約 100～300 元，注意厚度）4) 檢查是否有程式在背景大量寫入（工作管理員 → 磁碟欄排序）' `
                      'Above 85°C for long the SSD slows down and wears faster. Fixes: 1) pause heavy writes 2) use the laptop on a hard surface with the back raised 3) add an M.2 heatsink (graphene or thin aluminium, mind the thickness) 4) find programs writing heavily in the background (Task Manager → sort by Disk)') }
    } elseif ((Mins ($ssdRows | Where-Object { (Num $_.SSD_C) -ge $SSD_WARN })) -ge $SUSTAIN) {
        $issues += @{ Key='ssd_warn'; Title=(L "SSD 溫度偏高：最高 $ssdMax°C" "SSD running hot: up to $ssdMax°C")
            Body=(L "持續 $SSD_WARN°C 以上。檢查是否在大量寫入，並讓筆電底部通風。" "Above $SSD_WARN°C for several minutes. Check for heavy writes and keep the bottom of the laptop ventilated.")
            Detail=(L '解法：1) 工作管理員 → 磁碟欄排序，找出大量寫入的程式 2) 筆電底部保持通風、勿放床或軟墊上 3) 若經常發生，考慮加 M.2 散熱片' `
                      'Fixes: 1) Task Manager → sort by Disk to find heavy writers 2) keep the laptop bottom ventilated, not on a bed or cushion 3) if it happens often, consider an M.2 heatsink') }
    }

    # 有精準溫度模組（CPU_Core）就用核心溫度判斷，比主機板溫度區準；Intel 看離 TjMax 多近，AMD 看絕對溫度
    $coreRows = @($rows | Where-Object { (Num $_.CPU_Core) -ne $null })
    if ($coreRows.Count) {
        $hotCore = @($coreRows | Where-Object { $d = Num $_.CPU_TjDist
            if ($d -ne $null) { $d -le $CORE_TJ_MARGIN } else { (Num $_.CPU_Core) -ge $CORE_WARN } })
        if ((Mins $hotCore) -ge $SUSTAIN) {
            $coreMax = ($coreRows | ForEach-Object { Num $_.CPU_Core } | Measure-Object -Maximum).Maximum
            $lim = if (($coreRows | Where-Object { (Num $_.CPU_TjDist) -ne $null }).Count) { L "離降頻點 ≤$CORE_TJ_MARGIN°C" "within $CORE_TJ_MARGIN°C of TjMax" } else { "≥$CORE_WARN°C" }
            $issues += @{ Key='cpu_hot'; Title=(L "CPU 核心過熱：最高 $coreMax°C（$lim）" "CPU cores overheating: up to $coreMax°C ($lim)")
                Body=(L 'CPU 核心已接近降頻溫度。切到「平衡/靜音」模式，並讓進風口保持通風。' 'The CPU cores are close to their throttling temperature. Switch to Balanced/Quiet mode and keep the air intakes clear.')
                Detail=(L '解法：1) 改用「平衡」效能模式或降低 CPU 功耗上限 2) 筆電放硬桌面、墊高後方或用散熱墊 3) 沒在跑重度工作也常這麼燙，可能是灰塵堵住或散熱膏老化，建議清灰／換散熱膏' `
                          'Fixes: 1) use the Balanced power mode or lower the CPU power limit 2) use the laptop on a hard surface, raise the back or use a cooling pad 3) if it is this hot even when idle, dust or old thermal paste is likely: clean it / repaste') }
            Add-Who $issues[-1] $hotCore 'Top_CPU'
        }
        $cpuCol = $null   # 已用核心溫度判斷，主機板溫度區不再重複報
    }

    $hotCpu = @(if ($cpuCol) { $rows | Where-Object { $v = Num $_.$cpuCol; $v -ne $null -and $v -ge $CPU_WARN } })
    $cpuMax = ($hotCpu | ForEach-Object { Num $_.$cpuCol } | Measure-Object -Maximum).Maximum
    if ((Mins $hotCpu) -ge $SUSTAIN) {
        $issues += @{ Key='cpu_hot'; Title=(L "CPU 過熱：最高 $cpuMax°C（門檻 $CPU_WARN°C）" "CPU overheating: up to $cpuMax°C (limit $CPU_WARN°C)")
            Body=(L 'CPU 已達這台電腦的降頻溫度。切到「平衡/靜音」模式，並讓進風口保持通風。' 'The CPU reached this machine''s throttling temperature. Switch to Balanced/Quiet mode and keep the air intakes clear.')
            Detail=(L '解法：1) 改用「平衡」效能模式或降低 CPU 功耗上限 2) 筆電放硬桌面、墊高後方或用散熱墊 3) 沒在跑重度工作也常這麼燙，可能是灰塵堵住或散熱膏老化，建議清灰／換散熱膏' `
                      'Fixes: 1) use the Balanced power mode or lower the CPU power limit 2) use the laptop on a hard surface, raise the back or use a cooling pad 3) if it is this hot even when idle, dust or old thermal paste is likely: clean it / repaste') }
        Add-Who $issues[-1] $hotCpu 'Top_CPU'
    }

    $hotGpu = @($rows | Where-Object { $v = Num $_.GPU_C; $v -ne $null -and $v -ge $GPU_WARN })
    $gpuMax = ($hotGpu | ForEach-Object { Num $_.GPU_C } | Measure-Object -Maximum).Maximum
    if ($GPU_CHECK -and (Mins $hotGpu) -ge $SUSTAIN) {
        $issues += @{ Key='gpu_hot'; Title=(L "顯卡過熱：最高 $gpuMax°C（門檻 $GPU_WARN°C）" "GPU overheating: up to $gpuMax°C (limit $GPU_WARN°C)")
            Body=(L '已達降頻溫度。切到「平衡/靜音」模式或降 GPU 功耗，並改善通風。' 'Throttling temperature reached. Switch to Balanced/Quiet mode or lower the GPU power, and improve airflow.')
            Detail=(L '解法：1) 改用「平衡」效能模式，或在 GPU 設定降低功耗上限/鎖幀（遊戲開垂直同步或限 FPS）2) 使用散熱墊、墊高後方 3) 若長期都這樣，可能需清灰（約一年一次）' `
                      'Fixes: 1) use Balanced mode, or lower the GPU power limit / cap the frame rate (V-Sync or an FPS limit in games) 2) use a cooling pad, raise the back 3) if it is always like this, clean the dust (about once a year)') }
    }

    $lowRam = @($rows | Where-Object { $v = Num $_.FreeRAM_MB; $v -ne $null -and $v -lt $RAM_LOW })
    if ((Mins $lowRam) -ge 5) {
        $ramMin = ($lowRam | ForEach-Object { Num $_.FreeRAM_MB } | Measure-Object -Minimum).Minimum
        $issues += @{ Key='ram_low'; Title=(L "記憶體快用完：最低剩 $ramMin MB" "Memory almost full: only $ramMin MB free")
            Body=(L '系統會變慢並大量寫入分頁檔。可關閉不用的程式或瀏覽器分頁。' 'Windows slows down and swaps to disk. Close programs or browser tabs you are not using.')
            Detail=(L '解法：1) 關閉不用的程式與瀏覽器分頁（工作管理員 → 記憶體欄排序找出元兇）2) 經常發生的話，考慮加裝記憶體' `
                      'Fixes: 1) close unused programs and browser tabs (Task Manager → sort by Memory to find the culprit) 2) if it happens often, consider adding RAM') }
        Add-Who $issues[-1] $lowRam 'Top_RAM'
    }

    # 被限速：不看溫度，直接看結果（CPU 在忙卻跑不快，或主機板回報正在降頻）。
    # 只看插電：用電池時省電降速是設計如此，不算異常
    $thr = @($rows | Where-Object { Test-Throttled $_ }); $thrMin = Mins $thr
    if ($thrMin -ge $THROTTLE_MIN) {
        $perfMin = ($thr | ForEach-Object { Num $_.CPU_Perf } | Where-Object { $_ -ne $null } | Measure-Object -Minimum).Minimum
        $tzMin   = ($thr | ForEach-Object { Num $_.TZ_Limit } | Where-Object { $_ -ne $null } | Measure-Object -Minimum).Minimum
        $why = @()
        if ($perfMin -ne $null) { $why += (L "CPU 效能最低 $perfMin%" "CPU performance as low as $perfMin%") }
        if ($tzMin -ne $null -and $tzMin -lt 100) { $why += (L "主機板降頻到 $tzMin%" "firmware throttled to $tzMin%") }
        $issues += @{ Key='cpu_throttle'
            Title=(L "CPU 被限速 $thrMin 分鐘（$($why -join '、')）" "CPU throttled for $thrMin min ($($why -join ', '))")
            Body=(L 'CPU 在忙卻跑不快，電腦會明顯變慢。先確認沒有蓋上螢幕、通風口沒被擋住。' 'The CPU is busy but running slow, so the PC will feel sluggish. Check the lid is open and the vents are not blocked.')
            Detail=(L 'CPU 效能 % = 實際速度 ÷ 基礎時脈，正常約 100～175%；被限速時常卡在 20～25%。常見原因與解法：1) 過熱：墊高筆電、清灰、改「平衡」模式 2) 顯卡長時間滿載搶走散熱與功耗額度：遊戲限 FPS 3) 蓋上螢幕或螢幕逾時熄掉（新式待命）4) 電源模式是「最佳電池效能」或變壓器瓦數不足 5) 可以打開「工作管理員 → 效能 → CPU」看「速度」對照，被限速時約只剩 0.5 GHz' `
                      'CPU performance % = actual speed ÷ base clock; normally about 100–175%, often stuck at 20–25% when throttled. Common causes and fixes: 1) overheating: raise the laptop, clean the dust, use Balanced mode 2) the GPU at full load for a long time takes the cooling and power budget: cap the FPS in games 3) the lid closed or the screen timed out (Modern Standby) 4) power mode set to "Best power efficiency", or an underpowered charger 5) compare with Task Manager → Performance → CPU → Speed: about 0.5 GHz when throttled') }
        Add-Who $issues[-1] $thr 'Top_CPU'
    }

    if ($checkGap) {
        $lastTime = Get-ChildItem $logDir -Filter 'temps-*.csv' | Sort-Object Name | Select-Object -Last 1 |
                    ForEach-Object { "$(Get-Content $_.FullName -Tail 1 -Encoding UTF8)".Split(',')[0] -as [datetime] }
        if (-not $lastTime -or ((Get-Date) - $lastTime).TotalMinutes -gt 20) {
            $issues += @{ Key='logger_stopped'; Title=(L "$AppName 的背景記錄好像停了" "$AppName background logging seems to have stopped")
                Body=(L '超過 20 分鐘沒有新的記錄，請確認排程 RigDoc-Temps。' 'No new records for over 20 minutes. Check the RigDoc-Temps scheduled task.')
                Detail=(L '解法：重新執行安裝包裡的「安裝.bat」' 'Fix: run Install.bat from the download again') }
        }
    }
    return ,$issues
}

# ===== 設定檔 settings.txt（安裝資料夾裡，用記事本改，存檔就生效，重新安裝也不會被蓋掉）=====
$settingsFile = Join-Path $root 'settings.txt'
if (-not (Test-Path $settingsFile)) {
    $txt = (L @'
# 機醫 RigDoc 設定：用記事本改，存檔後下一次檢查（最多 15 分鐘）就生效，不用重新安裝。
# 「#」開頭的是說明，不會被讀取。

# 報告時間（24 小時制），可以填一個或多個，用逗號分開。背景每 15 分鐘檢查一次，
# 建議填整點或 15、30、45 分，報告才會準時出來（例如填 22:10 會在 22:15 出）。
#   一個，例 22:00         → 每天一份，統計前 24 小時（前一天 22:00 到今天 22:00）
#   兩個，例 10:00, 22:00  → 每天兩份，每份統計上一份到這份之間（這個例子各 12 小時）
#   off                    → 不產生報告（過熱、限速等即時通知照常）
# 報告時間電腦沒開，下次開機會補寫。
ReportTimes = 22:00

# 報告什麼時候跳通知：issues ＝有異常才跳；always ＝每份報告都跳（正常也會告訴你）
ReportNotify = issues
'@ @'
# RigDoc settings: edit with Notepad and save; takes effect at the next check (within 15 minutes), no reinstall needed.
# Lines starting with "#" are comments.

# Report times (24-hour clock), one or more separated by commas. The background check runs every 15 minutes,
# so whole hours or :15/:30/:45 give on-time reports (e.g. 22:10 arrives at 22:15).
#   one, e.g. 22:00          → one report a day covering the previous 24 hours
#   two, e.g. 10:00, 22:00   → two a day, each covering the time since the previous report (12 hours each here)
#   off                      → no reports (overheating/throttling alerts still work)
# If the PC is off at report time, the report is written the next time it is on.
ReportTimes = 22:00

# When a report shows a notification: issues = only when something is wrong; always = every report
ReportNotify = issues
'@)
    [IO.File]::WriteAllText($settingsFile, ($txt -replace "`r?`n", "`r`n"), (New-Object Text.UTF8Encoding $true))
}
$cfg = @{ ReportTimes = '22:00'; ReportNotify = 'issues' }
foreach ($ln in (Get-Content $settingsFile -Encoding UTF8)) {
    if ($ln -match '^\s*([A-Za-z]+)\s*[=＝]\s*(.*?)\s*$') { $cfg[$Matches[1]] = $Matches[2] }   # 鍵名不分大小寫
}

# 安裝時的測試通知（放在建立 settings.txt 之後，裝好就看得到設定檔）
if ($Test) {
    Show-Toast (L "$AppName 測試通知" "$AppName test notification") (L '看到這則就代表提醒功能正常。點擊可開啟 alerts.log。' 'If you can see this, notifications work. Click to open alerts.log.')
    Write-Alert (L '測試通知' 'Test notification')
    return
}

# 報告時間 → 每天的時刻（TimeSpan，由早到晚）；off → 空（不出報告）；全部填錯 → 22:00
function Get-ReportTimes([string]$v) {
    if ($v -match '^\s*(off|no|none|關閉?|不要)?\s*$') { return }
    $ts = foreach ($p in ($v -split '[,，、;；\s]+')) {
        if ($p -match '^(\d{1,2})[:：](\d{2})$' -and [int]$Matches[1] -lt 24 -and [int]$Matches[2] -lt 60) {
            New-TimeSpan -Hours ([int]$Matches[1]) -Minutes ([int]$Matches[2])
        }
    }
    $ts = @($ts | Sort-Object -Unique)
    if ($ts.Count) { $ts } else { New-TimeSpan -Hours 22 }
}
# $now 以前（含）最近 $days 天的所有報告時刻，由舊到新；第 i 份報告統計 slots[i-1] ～ slots[i]
function Get-Slots($times, [datetime]$now, [int]$days = 8) {
    @(for ($d = $days; $d -ge 0; $d--) { foreach ($t in $times) { $s = $now.Date.AddDays(-$d) + $t; if ($s -le $now) { $s } } })
}

# 寫一份報告：統計 $from ～ $to（不含 $to）。沒有任何記錄（電腦整段沒開）就不寫，回傳 $null
function Write-Report([datetime]$from, [datetime]$to, [bool]$notify) {
    $rows = @(Get-Rows $from $to)
    $n    = $rows.Count
    if (-not $n) { return }
    $span = [math]::Round(($to - $from).TotalHours, 1)
    function Stat($col) {
        $v = @($rows | ForEach-Object { Num $_.$col } | Where-Object { $_ -ne $null })
        if ($v.Count) { $m = $v | Measure-Object -Maximum -Average -Minimum; @{Max=$m.Maximum; Avg=[math]::Round($m.Average,1); Min=$m.Minimum} } else { @{Max='-';Avg='-';Min='-'} }
    }
    $s = Stat 'SSD_C'; $g = Stat 'GPU_C'; $gl = Stat 'GPU_Load'; $c = Stat 'CPU_Load'; $ct = Stat 'CPU_C'; $r = Stat 'FreeRAM_MB'; $cc = Stat 'CPU_Core'
    # 超標「分鐘數」用 Mins 加總（睡眠待命時一筆代表 10 分鐘）
    $onMin  = Mins $rows
    $cpuHot = Mins ($rows | Where-Object { (Num $_.CPU_C) -ge $CPU_WARN })
    $ssdHot = Mins ($rows | Where-Object { (Num $_.SSD_C) -ge $SSD_WARN })
    $gpuHot = if ($GPU_CHECK) { Mins ($rows | Where-Object { (Num $_.GPU_C) -ge $GPU_WARN }) } else { '-' }
    $gpuThr = if ($GPU_CHECK) { "≥$GPU_WARN°C" } else { L '（內顯，看 CPU 門檻）' '(integrated GPU, see CPU limit)' }
    $ramLow = Mins ($rows | Where-Object { $v = Num $_.FreeRAM_MB; $v -ne $null -and $v -lt $RAM_LOW })
    $throttled = Mins ($rows | Where-Object { Test-Throttled $_ })
    $hasPerf = @($rows | Where-Object { (Num $_.CPU_Perf) -ne $null }).Count
    $throttleLine = if ($hasPerf) { L "被限速 $throttled 分鐘" "throttled $throttled min" } else { L '被限速：-（舊版記錄沒有 CPU 效能欄）' 'throttled: - (older records have no CPU performance column)' }
    $issues = Find-Issues $rows $false
    # 最吃 CPU（只看 CPU 在忙 ≥50% 的時段，閒置時誰排第一沒意義）、最吃記憶體（整段平均）
    $busyRows = @($rows | Where-Object { (Num $_.CPU_Load) -ge 50 })
    $whoCpu = Format-Culprits (Get-Culprits $busyRows 'Top_CPU') 'Top_CPU' (L '、' ', ')
    $whoRam = Format-Culprits (Get-Culprits $rows 'Top_RAM') 'Top_RAM' (L '、' ', ')
    $status = if ($issues.Count) { ($issues | ForEach-Object { $_.Title }) -join (L '；' '; ') } else { L '正常 ✅' 'OK ✅' }

    $lines = @(
        (L '===== {0:yyyy-MM-dd HH:mm} ～ {1:yyyy-MM-dd HH:mm} 報告（{2} 小時）=====' '===== {0:yyyy-MM-dd HH:mm} – {1:yyyy-MM-dd HH:mm} report ({2} h) =====') -f $from, $to, $span
        (L "記錄筆數：$n（約 $onMin 分鐘開機或待命）" "Records: $n (about $onMin minutes on or in standby)")
        (L "門檻依據：CPU $($basis.CPU)；顯卡 $($basis.GPU)" "Limits: CPU $($basis.CPU); GPU $($basis.GPU)")
        (L "SSD 溫度：最高 $($s.Max)°C／平均 $($s.Avg)°C；≥$SSD_WARN°C 共 $ssdHot 分鐘" "SSD temp: max $($s.Max)°C / avg $($s.Avg)°C; ≥$SSD_WARN°C for $ssdHot min")
        (L "GPU 溫度：最高 $($g.Max)°C／平均 $($g.Avg)°C；$gpuThr 共 $gpuHot 分鐘；平均負載 $($gl.Avg)%" "GPU temp: max $($g.Max)°C / avg $($g.Avg)°C; $gpuThr for $gpuHot min; avg load $($gl.Avg)%")
        (L "CPU 溫度：最高 $($ct.Max)°C／平均 $($ct.Avg)°C；≥$CPU_WARN°C 共 $cpuHot 分鐘" "CPU temp: max $($ct.Max)°C / avg $($ct.Avg)°C; ≥$CPU_WARN°C for $cpuHot min")
        $(if ($cc.Max -ne '-') { L "CPU 核心（精準）：最高 $($cc.Max)°C／平均 $($cc.Avg)°C" "CPU cores (precise): max $($cc.Max)°C / avg $($cc.Avg)°C" })
        (L "CPU 負載：平均 $($c.Avg)%／最高 $($c.Max)%；$throttleLine" "CPU load: avg $($c.Avg)% / max $($c.Max)%; $throttleLine")
        (L "可用記憶體：最低 $($r.Min) MB／平均 $($r.Avg) MB；<$RAM_LOW MB 共 $ramLow 分鐘" "Free memory: min $($r.Min) MB / avg $($r.Avg) MB; <$RAM_LOW MB for $ramLow min")
        $(if ($busyRows.Count -and $whoCpu) { L "CPU 忙（≥50%）的 $($busyRows.Count) 分鐘裡最吃 CPU：$whoCpu" "Top CPU users during the $($busyRows.Count) busy minutes (≥50%): $whoCpu" })
        $(if ($whoRam) { L "平均最吃記憶體：$whoRam" "Top memory users on average: $whoRam" })
        (L "狀態：$status" "Status: $status")
    ) + @($issues | ForEach-Object { '  → ' + $_.Detail }) + @('')
    $lines | Out-File $daily -Append -Encoding utf8

    $when = (L '{0:MM-dd HH:mm} 前 {1} 小時' 'the {1} h to {0:MM-dd HH:mm}') -f $to, $span
    if ($issues.Count) { Write-Alert ((L "硬體報告（$when）：" "Hardware report ($when): ") + (($issues | ForEach-Object { $_.Title }) -join (L '；' '; '))) }
    if ($notify -and ($issues.Count -or $cfg.ReportNotify -match '^\s*always')) {
        if ($issues.Count) {
            Show-Toast (L "硬體報告（$when）：$($issues.Count) 項異常" "Hardware report ($when): $($issues.Count) issue(s)") (($issues | ForEach-Object { $_.Title }) -join "`n") $daily
        } else {
            Show-Toast (L "硬體報告（$when）：正常 ✅" "Hardware report ($when): OK ✅") `
                (L "CPU 最高 $($ct.Max)°C、SSD 最高 $($s.Max)°C、CPU 負載平均 $($c.Avg)%、記憶體最少剩 $($r.Min) MB" "CPU max $($ct.Max)°C, SSD max $($s.Max)°C, avg CPU load $($c.Avg)%, free memory min $($r.Min) MB") $daily
        }
    }
}

# 每天一次的維護：記錄保留、新版提醒
function Invoke-Maintenance {
    # 記錄保留：月記錄檔只留最近 $KEEP_MONTHS 個月；文字記錄只留最後 3000 行
    $keepMonth = '{0:yyyy-MM}' -f (Get-Date).AddMonths(-$KEEP_MONTHS)
    Get-ChildItem $logDir -Filter '*.csv' | Where-Object { $_.Name -match '^(temps|apps)-(\d{4}-\d{2})\.csv$' -and $Matches[2] -lt $keepMonth } |
        Remove-Item -Force
    foreach ($f in $alerts, $daily) {
        $ls = @(Get-Content $f -Encoding UTF8)
        if ($ls.Count -gt 3000) { $ls[-3000..-1] | Out-File "$f.tmp" -Encoding utf8; Move-Item "$f.tmp" $f -Force }
    }

    # 新版提醒：只讀 GitHub 上的 VERSION 檔比對，不送出任何本機資料；同一版只提醒一次
    if ($UPDATE_CHECK -and $version) {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $path = ('分享版', 'files', 'VERSION' | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
            $updateUrl = "https://raw.githubusercontent.com/$REPO/main/$path"
            $latest = "$((Invoke-WebRequest $updateUrl -UseBasicParsing -TimeoutSec 5 -Headers @{ 'User-Agent' = 'RigDoc-update-check' }).Content)" -replace '[^\d.]', ''
            if ($latest -match '^\d+(\.\d+){1,3}$' -and [version]$latest -gt [version]$version -and $st['update_notified'] -ne $latest) {
                Write-Alert (L "有新版 $latest（目前 $version）| 到 https://github.com/$REPO 下載 ZIP，解壓縮後再點一次「安裝.bat」，記錄會保留" `
                              "New version $latest (current $version) | Download the ZIP from https://github.com/$REPO, extract it and run Install.bat again; your records are kept")
                Show-Toast (L "$AppName 有新版 $latest" "$AppName $latest is available") `
                           (L "目前是 $version。到 GitHub 下載後再點一次「安裝.bat」，記錄會保留。" "You have $version. Download it from GitHub and run Install.bat again; your records are kept.")
                $st['update_notified'] = $latest
            }
        } catch { }   # 沒網路或 GitHub 連不到：安靜略過，明天再查
    }
    $st['last_maint'] = (Get-Date).ToString('yyyy-MM-dd')
}

$st = @{}
if (Test-Path $state) { try { (Get-Content $state -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $st[$_.Name] = $_.Value } } catch { } }
$times = @(Get-ReportTimes $cfg.ReportTimes)
$slots = if ($times.Count) { Get-Slots $times (Get-Date) } else { @() }

if ($Mode -eq 'Check') {
    # 上次檢查若在 25 分鐘內，代表電腦一直醒著，才判斷「記錄中斷」；剛從睡眠/關機醒來則跳過，避免誤報
    $lastCheck = $st['last_check'] -as [datetime]
    $awake = $lastCheck -and (((Get-Date) - $lastCheck).TotalMinutes -le 25)
    # 檢查範圍：上次檢查到現在（至少 15 分鐘、最多 12 小時）。睡眠待命時排程不一定有跑，
    # 醒來後的第一次檢查才看得到「放包包裡發燙」那段
    $since = (Get-Date).AddMinutes(-15)
    if ($lastCheck -and $lastCheck -lt $since) { $since = if ($lastCheck -gt (Get-Date).AddHours(-12)) { $lastCheck } else { (Get-Date).AddHours(-12) } }
    $st['last_check'] = (Get-Date).ToString('s')

    $rows   = @(Get-Rows $since)
    $issues = Find-Issues $rows ([bool]$awake)
    foreach ($i in $issues) {
        $lastAt = if ($st[$i.Key]) { [datetime]$st[$i.Key] } else { [datetime]::MinValue }
        if (((Get-Date) - $lastAt).TotalHours -lt $COOLDOWN_HOURS) { continue }
        Write-Alert "$($i.Title) | $($i.Detail)"
        Show-Toast $i.Title $i.Body
        $st[$i.Key] = (Get-Date).ToString('s')
    }

    # 到報告時間了：補寫上次報告之後該寫的每一份（電腦關著錯過的也補，最多 8 天內），只有最新一份跳通知
    if ($slots.Count -ge 2) {
        $done = $st['last_report'] -as [datetime]
        if (-not $done) {
            $st['last_report'] = $slots[-1].ToString('s')   # 第一次（剛安裝或剛升級）：從下一個報告時間開始
        } elseif ($slots[-1] -gt $done) {
            $due = @(for ($i = 1; $i -lt $slots.Count; $i++) { if ($slots[$i] -gt $done) { $i } })
            foreach ($i in $due) { Write-Report $slots[$i - 1] $slots[$i] ($i -eq $due[-1]) }
            $st['last_report'] = $slots[-1].ToString('s')
            $reported = $true
        }
    }
    if ($st['last_maint'] -ne (Get-Date).ToString('yyyy-MM-dd')) { Invoke-Maintenance }
    # 多台設備：有加入群組才上傳（見 sync.ps1）。寫完報告就傳；報告時間設成 off 的話超過 20 小時沒傳也補傳
    if (Test-Path (Join-Path $logDir 'sync.json')) {
        try { . (Join-Path $root 'sync.ps1'); Invoke-SyncAuto -Force:([bool]$reported) } catch { }
    }
}

if ($Mode -eq 'Daily') {
    # 手動：馬上寫最近一份報告（最近一個報告時間往前一段）；設定成 off 就寫前 24 小時
    if ($slots.Count -ge 2) { $from = $slots[-2]; $to = $slots[-1] } else { $to = Get-Date; $from = $to.AddHours(-24) }
    Write-Report $from $to $true
    if ($slots.Count) { $st['last_report'] = $slots[-1].ToString('s') }
    Invoke-Maintenance
}

# 先寫暫存檔再換名，別的檢查不會讀到寫一半的檔
$st | ConvertTo-Json | Out-File "$state.tmp" -Encoding utf8
Move-Item "$state.tmp" $state -Force
