# 異常偵測與提醒：讀取 log-temps.ps1 產生的 CSV，發現異常就跳 Windows 通知並附解決方案。
#   -Mode Check  ：每 15 分鐘檢查最近 15 分鐘（同類提醒 3 小時內不重複）
#   -Mode Daily  ：每天晚上統計當天，寫入 logs\daily-report.txt；有異常才跳通知；
#                  順便清掉超過 $KEEP_MONTHS 個月的記錄、查一次 GitHub 有沒有新版（只提醒，不自動下載）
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
# 寫出目前生效的門檻，給 summary.ps1、live-view.ps1 讀。先寫暫存檔再換名，避免別人讀到寫一半的檔
$thrFile = Join-Path $logDir 'thresholds.json'
[ordered]@{ Model = $prof.Model; CPU_WARN = $CPU_WARN; GPU_WARN = $GPU_WARN; GPU_CHECK = $GPU_CHECK
            SSD_WARN = $SSD_WARN; SSD_CRIT = $SSD_CRIT; RAM_LOW = $RAM_LOW; THROTTLE_PERF = $THROTTLE_PERF
            CORE_TJ_MARGIN = $CORE_TJ_MARGIN; CORE_WARN = $CORE_WARN
            PreciseTemp = (Test-Path (Join-Path $root 'lhm\LibreHardwareMonitorLib.dll'))
            CpuBasis = $basis.CPU; GpuBasis = $basis.GPU; Version = $version } |
    ConvertTo-Json | Out-File "$thrFile.tmp" -Encoding utf8
Move-Item "$thrFile.tmp" $thrFile -Force

function Show-Toast([string]$title, [string]$body) {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
    $t = [Security.SecurityElement]::Escape($title); $b = [Security.SecurityElement]::Escape($body)
    $uri = 'file:///' + ($alerts -replace '\\','/')
    $xmlText = "<toast activationType='protocol' launch='$uri'><visual><binding template='ToastGeneric'><text>$t</text><text>$b</text><text placement='attribution'>$AppName · $(L '點擊查看完整記錄' 'click for full details')</text></binding></visual><actions><action content='$(L '關閉' 'Dismiss')' arguments='dismiss' activationType='system'/></actions></toast>"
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
    $ssd = @($rows | ForEach-Object { Num $_.SSD_C } | Where-Object { $_ -ne $null })
    $gpu = @($rows | ForEach-Object { Num $_.GPU_C } | Where-Object { $_ -ne $null })
    $ram = @($rows | ForEach-Object { Num $_.FreeRAM_MB } | Where-Object { $_ -ne $null })
    $cpuT = @($rows | ForEach-Object { Num $_.CPU_C } | Where-Object { $_ -ne $null })
    # 內顯電腦的舊記錄沒有 CPU_C，但 GPU_C 就是同一個溫度區
    if (-not $GPU_CHECK -and -not $cpuT.Count) { $cpuT = $gpu }

    $ssdMax = ($ssd | Measure-Object -Maximum).Maximum
    if ($ssdMax -ge $SSD_CRIT) {
        $issues += @{ Key='ssd_crit'; Title=(L "⚠️ SSD 溫度危險：$ssdMax°C" "⚠️ SSD temperature critical: $ssdMax°C")
            Body=(L '立即暫停大量下載/解壓/複製；確認筆電底部進風口沒被擋住，墊高後座。' 'Pause large downloads/extraction/copies now; make sure the bottom air intake is not blocked and raise the back of the laptop.')
            Detail=(L 'SSD 長時間 85°C 以上會降速並加速老化。解法：1) 暫停大量寫入 2) 筆電放硬桌面並墊高後方 3) 加裝 M.2 散熱片（石墨烯或薄鋁片，約 100～300 元，注意厚度）4) 檢查是否有程式在背景大量寫入（工作管理員 → 磁碟欄排序）' `
                      'Above 85°C for long the SSD slows down and wears faster. Fixes: 1) pause heavy writes 2) use the laptop on a hard surface with the back raised 3) add an M.2 heatsink (graphene or thin aluminium, mind the thickness) 4) find programs writing heavily in the background (Task Manager → sort by Disk)') }
    } elseif (($ssd | Where-Object { $_ -ge $SSD_WARN }).Count -ge $SUSTAIN) {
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
        if ($hotCore.Count -ge $SUSTAIN) {
            $coreMax = ($coreRows | ForEach-Object { Num $_.CPU_Core } | Measure-Object -Maximum).Maximum
            $lim = if (($coreRows | Where-Object { (Num $_.CPU_TjDist) -ne $null }).Count) { L "離降頻點 ≤$CORE_TJ_MARGIN°C" "within $CORE_TJ_MARGIN°C of TjMax" } else { "≥$CORE_WARN°C" }
            $issues += @{ Key='cpu_hot'; Title=(L "CPU 核心過熱：最高 $coreMax°C（$lim）" "CPU cores overheating: up to $coreMax°C ($lim)")
                Body=(L 'CPU 核心已接近降頻溫度。切到「平衡/靜音」模式，並讓進風口保持通風。' 'The CPU cores are close to their throttling temperature. Switch to Balanced/Quiet mode and keep the air intakes clear.')
                Detail=(L '解法：1) 改用「平衡」效能模式或降低 CPU 功耗上限 2) 筆電放硬桌面、墊高後方或用散熱墊 3) 沒在跑重度工作也常這麼燙，可能是灰塵堵住或散熱膏老化，建議清灰／換散熱膏' `
                          'Fixes: 1) use the Balanced power mode or lower the CPU power limit 2) use the laptop on a hard surface, raise the back or use a cooling pad 3) if it is this hot even when idle, dust or old thermal paste is likely: clean it / repaste') }
            Add-Who $issues[-1] $hotCore 'Top_CPU'
        }
        $cpuT = @()   # 已用核心溫度判斷，主機板溫度區不再重複報
    }

    $cpuMax = ($cpuT | Measure-Object -Maximum).Maximum
    if (($cpuT | Where-Object { $_ -ge $CPU_WARN }).Count -ge $SUSTAIN) {
        $issues += @{ Key='cpu_hot'; Title=(L "CPU 過熱：最高 $cpuMax°C（門檻 $CPU_WARN°C）" "CPU overheating: up to $cpuMax°C (limit $CPU_WARN°C)")
            Body=(L 'CPU 已達這台電腦的降頻溫度。切到「平衡/靜音」模式，並讓進風口保持通風。' 'The CPU reached this machine''s throttling temperature. Switch to Balanced/Quiet mode and keep the air intakes clear.')
            Detail=(L '解法：1) 改用「平衡」效能模式或降低 CPU 功耗上限 2) 筆電放硬桌面、墊高後方或用散熱墊 3) 沒在跑重度工作也常這麼燙，可能是灰塵堵住或散熱膏老化，建議清灰／換散熱膏' `
                      'Fixes: 1) use the Balanced power mode or lower the CPU power limit 2) use the laptop on a hard surface, raise the back or use a cooling pad 3) if it is this hot even when idle, dust or old thermal paste is likely: clean it / repaste') }
        Add-Who $issues[-1] @($rows | Where-Object { (Num $_.CPU_C) -ge $CPU_WARN }) 'Top_CPU'
    }

    $gpuMax = ($gpu | Measure-Object -Maximum).Maximum
    if ($GPU_CHECK -and ($gpu | Where-Object { $_ -ge $GPU_WARN }).Count -ge $SUSTAIN) {
        $issues += @{ Key='gpu_hot'; Title=(L "顯卡過熱：最高 $gpuMax°C（門檻 $GPU_WARN°C）" "GPU overheating: up to $gpuMax°C (limit $GPU_WARN°C)")
            Body=(L '已達降頻溫度。切到「平衡/靜音」模式或降 GPU 功耗，並改善通風。' 'Throttling temperature reached. Switch to Balanced/Quiet mode or lower the GPU power, and improve airflow.')
            Detail=(L '解法：1) 改用「平衡」效能模式，或在 GPU 設定降低功耗上限/鎖幀（遊戲開垂直同步或限 FPS）2) 使用散熱墊、墊高後方 3) 若長期都這樣，可能需清灰（約一年一次）' `
                      'Fixes: 1) use Balanced mode, or lower the GPU power limit / cap the frame rate (V-Sync or an FPS limit in games) 2) use a cooling pad, raise the back 3) if it is always like this, clean the dust (about once a year)') }
    }

    if (($ram | Where-Object { $_ -lt $RAM_LOW }).Count -ge 5) {
        $ramMin = ($ram | Measure-Object -Minimum).Minimum
        $issues += @{ Key='ram_low'; Title=(L "記憶體快用完：最低剩 $ramMin MB" "Memory almost full: only $ramMin MB free")
            Body=(L '系統會變慢並大量寫入分頁檔。可關閉不用的程式或瀏覽器分頁。' 'Windows slows down and swaps to disk. Close programs or browser tabs you are not using.')
            Detail=(L '解法：1) 關閉不用的程式與瀏覽器分頁（工作管理員 → 記憶體欄排序找出元兇）2) 經常發生的話，考慮加裝記憶體' `
                      'Fixes: 1) close unused programs and browser tabs (Task Manager → sort by Memory to find the culprit) 2) if it happens often, consider adding RAM') }
        Add-Who $issues[-1] @($rows | Where-Object { $v = Num $_.FreeRAM_MB; $v -ne $null -and $v -lt $RAM_LOW }) 'Top_RAM'
    }

    # 被限速：不看溫度，直接看結果（CPU 在忙卻跑不快，或主機板回報正在降頻）。
    # 只看插電：用電池時省電降速是設計如此，不算異常
    $thr = @($rows | Where-Object { Test-Throttled $_ })
    if ($thr.Count -ge $THROTTLE_MIN) {
        $perfMin = ($thr | ForEach-Object { Num $_.CPU_Perf } | Where-Object { $_ -ne $null } | Measure-Object -Minimum).Minimum
        $tzMin   = ($thr | ForEach-Object { Num $_.TZ_Limit } | Where-Object { $_ -ne $null } | Measure-Object -Minimum).Minimum
        $why = @()
        if ($perfMin -ne $null) { $why += (L "CPU 效能最低 $perfMin%" "CPU performance as low as $perfMin%") }
        if ($tzMin -ne $null -and $tzMin -lt 100) { $why += (L "主機板降頻到 $tzMin%" "firmware throttled to $tzMin%") }
        $issues += @{ Key='cpu_throttle'
            Title=(L "CPU 被限速 $($thr.Count) 分鐘（$($why -join '、')）" "CPU throttled for $($thr.Count) min ($($why -join ', '))")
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

if ($Test) {
    Show-Toast (L "$AppName 測試通知" "$AppName test notification") (L '看到這則就代表提醒功能正常。點擊可開啟 alerts.log。' 'If you can see this, notifications work. Click to open alerts.log.')
    Write-Alert (L '測試通知' 'Test notification')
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
    $s = Stat 'SSD_C'; $g = Stat 'GPU_C'; $gl = Stat 'GPU_Load'; $c = Stat 'CPU_Load'; $ct = Stat 'CPU_C'; $r = Stat 'FreeRAM_MB'; $cc = Stat 'CPU_Core'
    $cpuHot = @($rows | Where-Object { (Num $_.CPU_C) -ge $CPU_WARN }).Count
    $ssdHot = @($rows | Where-Object { (Num $_.SSD_C) -ge $SSD_WARN }).Count
    $gpuHot = if ($GPU_CHECK) { @($rows | Where-Object { (Num $_.GPU_C) -ge $GPU_WARN }).Count } else { '-' }
    $gpuThr = if ($GPU_CHECK) { "≥$GPU_WARN°C" } else { L '（內顯，看 CPU 門檻）' '(integrated GPU, see CPU limit)' }
    $ramLow = @($rows | Where-Object { $v = Num $_.FreeRAM_MB; $v -ne $null -and $v -lt $RAM_LOW }).Count
    $throttled = @($rows | Where-Object { Test-Throttled $_ }).Count
    $hasPerf = @($rows | Where-Object { (Num $_.CPU_Perf) -ne $null }).Count
    $throttleLine = if ($hasPerf) { L "被限速 $throttled 分鐘" "throttled $throttled min" } else { L '被限速：-（舊版記錄沒有 CPU 效能欄）' 'throttled: - (older records have no CPU performance column)' }
    $issues = Find-Issues $rows $false
    # 今天最吃 CPU（只看 CPU 在忙 ≥50% 的時段，閒置時誰排第一沒意義）、最吃記憶體（整天平均）
    $busyRows = @($rows | Where-Object { (Num $_.CPU_Load) -ge 50 })
    $whoCpu = Format-Culprits (Get-Culprits $busyRows 'Top_CPU') 'Top_CPU' (L '、' ', ')
    $whoRam = Format-Culprits (Get-Culprits $rows 'Top_RAM') 'Top_RAM' (L '、' ', ')
    $status = if ($issues.Count) { ($issues | ForEach-Object { $_.Title }) -join (L '；' '; ') } else { L '正常 ✅' 'OK ✅' }

    $lines = @(
        (L '===== {0:yyyy-MM-dd} 每日報告 =====' '===== {0:yyyy-MM-dd} daily report =====') -f $day
        (L "記錄筆數：$n（約 $n 分鐘開機時間）" "Records: $n (about $n minutes powered on)")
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

    if ($issues.Count) {
        Write-Alert ((L '每日報告：' 'Daily report: ') + (($issues | ForEach-Object { $_.Title }) -join (L '；' '; ')))
        Show-Toast (L "今日硬體報告：$($issues.Count) 項異常" "Today's hardware report: $($issues.Count) issue(s)") (($issues | ForEach-Object { $_.Title }) -join "`n")
    }

    # 記錄保留：月記錄檔只留最近 $KEEP_MONTHS 個月；文字記錄只留最後 3000 行
    $keepFrom = 'temps-{0:yyyy-MM}.csv' -f (Get-Date).AddMonths(-$KEEP_MONTHS)
    Get-ChildItem $logDir -Filter 'temps-*.csv' | Where-Object { $_.Name -match '^temps-\d{4}-\d{2}\.csv$' -and $_.Name -lt $keepFrom } |
        Remove-Item -Force
    foreach ($f in $alerts, $daily) {
        $lines = @(Get-Content $f -Encoding UTF8)
        if ($lines.Count -gt 3000) { $lines[-3000..-1] | Out-File "$f.tmp" -Encoding utf8; Move-Item "$f.tmp" $f -Force }
    }

    # 新版提醒：只讀 GitHub 上的 VERSION 檔比對，不送出任何本機資料；同一版只提醒一次
    if ($UPDATE_CHECK -and $version) {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $path = ('分享版', 'files', 'VERSION' | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
            $updateUrl = "https://raw.githubusercontent.com/$REPO/main/$path"
            $latest = "$((Invoke-WebRequest $updateUrl -UseBasicParsing -TimeoutSec 5 -Headers @{ 'User-Agent' = 'RigDoc-update-check' }).Content)" -replace '[^\d.]', ''
            $st = @{}
            if (Test-Path $state) { (Get-Content $state -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $st[$_.Name] = $_.Value } }
            if ($latest -match '^\d+(\.\d+){1,3}$' -and [version]$latest -gt [version]$version -and $st['update_notified'] -ne $latest) {
                Write-Alert (L "有新版 $latest（目前 $version）| 到 https://github.com/$REPO 下載 ZIP，解壓縮後再點一次「安裝.bat」，記錄會保留" `
                              "New version $latest (current $version) | Download the ZIP from https://github.com/$REPO, extract it and run Install.bat again; your records are kept")
                Show-Toast (L "$AppName 有新版 $latest" "$AppName $latest is available") `
                           (L "目前是 $version。到 GitHub 下載後再點一次「安裝.bat」，記錄會保留。" "You have $version. Download it from GitHub and run Install.bat again; your records are kept.")
                $st['update_notified'] = $latest
                $st | ConvertTo-Json | Out-File $state -Encoding utf8
            }
        } catch { }   # 沒網路或 GitHub 連不到：安靜略過，明天再查
    }
}
