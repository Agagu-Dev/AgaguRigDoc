# 機醫 RigDoc 自動測試：在暫存資料夾用假資料跑 alert-check.ps1、log-temps.ps1、summary.ps1，
# 檢查門檻計算、各種通知、每日報告、記錄保留、新版提醒。不會跳真的通知、不會連網、不動已安裝的機醫。
# 執行：powershell -NoProfile -ExecutionPolicy Bypass -File 分享版\tests\run-tests.ps1
#   全部通過 exit 0；有失敗 exit 1
$ErrorActionPreference = 'Continue'   # 子程序的 stderr 不要中斷測試，結果靠下面的 Check 判斷
$src = Join-Path (Split-Path $PSScriptRoot) 'files'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("rigdoc-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$logs = Join-Path $tmp 'logs'
New-Item -ItemType Directory $logs -Force | Out-Null
$utf8Bom = New-Object Text.UTF8Encoding $true
function Save([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, $utf8Bom) }

# 測試用 alert-check：通知改成印出 TOAST:，連網查版本改成固定回 9.9.9
$ac = [IO.File]::ReadAllText((Join-Path $src 'alert-check.ps1'), [Text.Encoding]::UTF8)
$ac = $ac -replace 'function Show-Toast\(([^)]*)\) \{', 'function Show-Toast($1) { "TOAST: $title"; return'
$ac = $ac -replace '(?m)^(\s*)\$latest = .*$', '$1$latest = ''9.9.9'''
Save (Join-Path $tmp 'alert-check.ps1') $ac
Copy-Item (Join-Path $src 'log-temps.ps1'), (Join-Path $src 'VERSION'), (Join-Path $src 'lang.ps1'), (Join-Path $src 'core-temp.ps1'), (Join-Path $src 'report.ps1'), (Join-Path $src 'gpu-state.ps1'), (Join-Path $src 'top-procs.ps1'), (Join-Path $src 'web.ps1') $tmp
$langTxt = Join-Path $tmp 'lang.txt'
Save $langTxt 'zh'   # 預設用中文跑，英文另外測；不受測試機的 Windows 語言影響
$summary = Join-Path $src 'claude-skill\rigdoc\summary.ps1'

$script:fail = 0; $script:pass = 0
function Check([string]$name, [bool]$ok, [string]$got = '') {
    if ($ok) { $script:pass++; Write-Host "  ✅ $name" -ForegroundColor Green }
    else { $script:fail++; Write-Host "  ❌ $name    實際：$got" -ForegroundColor Red }
}
function Run([string]$mode) {
    @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'alert-check.ps1') -Mode $mode 2>&1 | ForEach-Object { "$_" })
}
# 狀態檔標記「今天已做過每日維護」，背景檢查才不會順便跑新版提醒（那個在每日報告的測試裡另外測）
function Reset-State {
    Remove-Item (Join-Path $logs 'alerts.log') -ErrorAction SilentlyContinue
    Save (Join-Path $logs 'alert-state.json') ('{{"last_maint":"{0:yyyy-MM-dd}"}}' -f (Get-Date))
}
function Set-Profile([string]$json) {
    $p = Join-Path $logs 'machine-profile.json'
    if ($json) { Save $p $json } else { Remove-Item $p -ErrorAction SilentlyContinue }
}
function Get-Thr { [IO.File]::ReadAllText((Join-Path $logs 'thresholds.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json }
$hdr = 'Time,SSD_C,SSD_MaxC,CPU_Load,GPU_C,GPU_Load,GPU_W,AC,Battery,FreeRAM_MB,CPU_C,CPU_Perf,TZ_Limit,CPU_Core,CPU_TjDist,GPU_State,Top_CPU,Top_RAM,CPU_Fan,GPU_Fan'
# 最近幾分鐘的假記錄：$row 是 Time 之後的欄位
# $gap：每幾分鐘一筆（睡眠待命時是 10）
function Set-Rows([string]$row, [int]$count = 6, [int]$gap = 1) {
    Get-ChildItem $logs -Filter 'temps-*.csv' | Remove-Item
    $now = Get-Date
    $lines = @($hdr) + (1..$count | ForEach-Object { '{0:yyyy-MM-dd HH:mm:ss},{1}' -f $now.AddMinutes((-$count - 1 + $_) * $gap), $row })
    Save (Join-Path $logs ('temps-{0:yyyy-MM}.csv' -f $now)) (($lines -join "`r`n") + "`r`n")
}
$intel  = '{"Model":"Test iGPU","Nvidia":false,"Gpu":"Arc","AcpiPassiveC":109,"AcpiCriticalC":110}'
$nvidia = '{"Model":"Test RTX","Nvidia":true,"NvQueried":true,"NvTargetC":87,"AcpiPassiveC":95,"AcpiCriticalC":105}'
$normal = '40,84,30,50,5,,1,100,8000,50,150,100'

try {
    Write-Host '== 依機型算門檻 =='
    $cases = @(
        @{ N = '降頻點太接近關機點 109/110'; J = $intel; Cpu = 100; Gpu = $false },
        @{ N = '降頻點 60（機殼溫度區）→ 85'; J = '{"Nvidia":false,"AcpiPassiveC":60,"AcpiCriticalC":105}'; Cpu = 85; Gpu = $false },
        @{ N = '只有關機點 128 → 100'; J = '{"Nvidia":false,"AcpiCriticalC":128}'; Cpu = 100; Gpu = $false },
        @{ N = 'NVIDIA 目標溫度 87、降頻點 95'; J = $nvidia; Cpu = 95; Gpu = 87 },
        @{ N = 'NVIDIA 只有降速溫度 98 → 93'; J = '{"Nvidia":true,"NvQueried":true,"NvSlowdownC":98}'; Cpu = 95; Gpu = 93 },
        @{ N = 'NVIDIA 什麼都沒回報 → 預設'; J = '{"Nvidia":true,"NvQueried":false}'; Cpu = 95; Gpu = 87 },
        @{ N = '機型檔壞掉 → 預設'; J = '{"Nvidia":tr'; Cpu = 95; Gpu = 87 },
        @{ N = '沒有機型檔 → 預設'; J = $null; Cpu = 95; Gpu = 87 }
    )
    Set-Rows $normal
    foreach ($c in $cases) {
        Set-Profile $c.J; Reset-State; Run 'Check' | Out-Null; $t = Get-Thr
        $gpuOk = if ($c.Gpu -eq $false) { -not $t.GPU_CHECK } else { $t.GPU_CHECK -and $t.GPU_WARN -eq $c.Gpu }
        Check $c.N ($t.CPU_WARN -eq $c.Cpu -and $gpuOk) "CPU=$($t.CPU_WARN) GPU=$($t.GPU_WARN) 檢查顯卡=$($t.GPU_CHECK)"
    }
    Check '門檻檔帶版本號' ((Get-Thr).Version -eq (Get-Content (Join-Path $src 'VERSION') -TotalCount 1).Trim()) (Get-Thr).Version

    Write-Host '== 通知 =='
    Set-Profile $intel
    Reset-State; Set-Rows $normal
    $o = Run 'Check'; Check '一切正常 → 不通知' (-not ($o -match 'TOAST')) ($o -join ' / ')

    Reset-State; Set-Rows '40,84,90,101,50,,1,100,8000,101,150,100' 4
    $o = Run 'Check'
    Check '內顯過熱 → 報 CPU' ($o -match 'TOAST: CPU 過熱') ($o -join ' / ')
    Check '內顯過熱 → 不重複報顯卡' (-not ($o -match 'TOAST: 顯卡')) ($o -join ' / ')
    $o = Run 'Check'; Check '3 小時內同一問題不重複通知' (-not ($o -match 'TOAST')) ($o -join ' / ')

    Set-Profile $nvidia; Reset-State
    $o = Run 'Check'
    Check 'NVIDIA 過熱 → CPU、顯卡都報' (($o -match 'TOAST: CPU 過熱') -and ($o -match 'TOAST: 顯卡過熱')) ($o -join ' / ')

    Set-Profile $intel
    Reset-State; Set-Rows '40,84,80,60,5,,1,100,8000,60,22,100'
    $o = Run 'Check'; Check '插電、忙、效能 22% → 報限速' ($o -match 'TOAST: CPU 被限速') ($o -join ' / ')
    Reset-State; Set-Rows '40,84,80,60,5,,0,60,8000,60,22,100'
    $o = Run 'Check'; Check '用電池時效能低 → 不報限速' (-not ($o -match '限速')) ($o -join ' / ')
    Reset-State; Set-Rows '40,84,5,45,5,,1,100,8000,45,20,100'
    $o = Run 'Check'; Check '閒置降頻（負載 5%）→ 不報限速' (-not ($o -match '限速')) ($o -join ' / ')
    Reset-State; Set-Rows '40,84,30,70,5,,1,100,8000,70,150,80'
    $o = Run 'Check'; Check '主機板降頻 80% → 報限速' ($o -match 'TOAST: CPU 被限速') ($o -join ' / ')
    Reset-State; Set-Rows '40,84,80,60,5,,1,100,8000,60,22,100' 4
    $o = Run 'Check'; Check '限速只有 4 分鐘 → 不報' (-not ($o -match '限速')) ($o -join ' / ')
    Reset-State; Set-Rows '40,84,20,50,5,,1,100,400,50,150,100'
    $o = Run 'Check'; Check '記憶體剩 400 MB → 報記憶體' ($o -match 'TOAST: 記憶體快用完') ($o -join ' / ')
    # 睡眠待命時每 10 分鐘一筆：15 分鐘的檢查範圍裡只有 1 筆，但它代表 10 分鐘
    Reset-State; Set-Rows '40,84,5,101,0,,1,100,8000,101,150,100' 2 10
    $o = Run 'Check'; Check '待命中每 10 分鐘一筆、過熱 → 照樣通知' ($o -match 'TOAST: CPU 過熱') ($o -join ' / ')
    Reset-State; Set-Rows '40,84,5,101,0,,1,100,8000,101,150,100' 2
    $o = Run 'Check'; Check '平常每分鐘一筆、只熱 2 分鐘 → 不報' (-not ($o -match '過熱')) ($o -join ' / ')
    # 醒來後第一次檢查：看上次檢查以來（不只最近 15 分鐘）
    Reset-State; Set-Rows '40,84,5,101,0,,1,100,8000,101,150,100' 6 10
    Save (Join-Path $logs 'alert-state.json') ('{{"last_check":"{0:s}","last_maint":"{0:yyyy-MM-dd}"}}' -f (Get-Date).AddMinutes(-70))
    $o = Run 'Check'; Check '醒來後補看睡眠那段 → 報過熱' ($o -match 'TOAST: CPU 過熱') ($o -join ' / ')

    Write-Host '== 誰在吃效能 =='
    $alerts = Join-Path $logs 'alerts.log'
    Reset-State; Set-Rows '40,84,80,60,5,,1,100,8000,60,22,100,,,igpu,chrome:40|Code:15|MsMpEng:5,chrome:3000|Code:900'
    $o = Run 'Check'; $al = [IO.File]::ReadAllText($alerts, [Text.Encoding]::UTF8)
    Check '限速通知點名元凶' ($al -match '當時最吃 CPU：chrome 40%、Code 15%、MsMpEng 5%') $al
    Reset-State; Set-Rows '40,84,20,50,5,,1,100,400,50,150,100,,,igpu,chrome:5,chrome:3000|Teams:1200|Code:900'
    $o = Run 'Check'; $al = [IO.File]::ReadAllText($alerts, [Text.Encoding]::UTF8)
    Check '記憶體通知點名元凶（GB／MB 換算）' ($al -match '當時最吃記憶體：chrome 2\.9 GB、Teams 1\.2 GB、Code 900 MB') $al
    Reset-State; Set-Rows '40,84,80,60,5,,1,100,8000,60,22,100'
    $o = Run 'Check'; $al = [IO.File]::ReadAllText($alerts, [Text.Encoding]::UTF8)
    Check '舊記錄沒有元凶欄 → 通知照常、不出現空白點名' (($al -match 'CPU 被限速') -and -not ($al -match '當時最吃')) $al
    . (Join-Path $src 'top-procs.ps1')
    $fakeA = @([pscustomobject]@{ Id = 11; ProcessName = 'chrome'; Cpu = 10.0 },
               [pscustomobject]@{ Id = 12; ProcessName = 'chrome'; Cpu = 5.0 },
               [pscustomobject]@{ Id = 0;  ProcessName = 'Idle';   Cpu = 1.0 })
    $fakeB = @([pscustomobject]@{ Id = 11; ProcessName = 'chrome'; Cpu = 10 + [Environment]::ProcessorCount * 0.2 },
               [pscustomobject]@{ Id = 12; ProcessName = 'chrome'; Cpu = 5 + [Environment]::ProcessorCount * 0.1 },
               [pscustomobject]@{ Id = 0;  ProcessName = 'Idle';   Cpu = 999.0 })
    $tc = Get-TopCpu $fakeA $fakeB 1.0
    Check '同名程序合併、排除 Idle：chrome 30%' ($tc -eq 'chrome:30') $tc
    # 真的跑一支吃滿一個核心的程式，確認抓得到（防止又拿到「讀取當下才抓」的 CPU 時間）
    $burn = Start-Process powershell -ArgumentList '-NoProfile -Command "$e=(Get-Date).AddSeconds(5); while((Get-Date) -lt $e){}"' -PassThru -WindowStyle Hidden
    Start-Sleep -Milliseconds 1500
    $pa = Get-ProcSnapshot; $sw = [Diagnostics.Stopwatch]::StartNew(); Start-Sleep 1; $pb = Get-ProcSnapshot; $sw.Stop()
    $real = Get-TopCpu $pa $pb $sw.Elapsed.TotalSeconds 5; $burn | Wait-Process
    $exp = [math]::Round(100 / [Environment]::ProcessorCount)
    $got = if ($real -match 'powershell:(\d+)') { [int]$Matches[1] } else { 0 }
    Check "實測：吃滿一核心的程式約 $exp%" ($got -ge $exp - 3) $real
    $tr = Get-TopRam @([pscustomobject]@{ Id = 1; ProcessName = 'a,b|c'; WorkingSet64 = 100MB })
    Check '程式名稱去掉逗號和分隔符號' ($tr -eq 'abc:100') $tr

    Write-Host '== 每小時所有程式統計 =='
    $ad = Join-Path $tmp 'apps-test'; New-Item -ItemType Directory $ad | Out-Null
    $h0 = (Get-Date).Date.AddHours(10)
    Update-AppHour $ad @{ chrome = 30.0; tiny = 0.0 } @{ chrome = 2000.0; tiny = 5.0; bg = 300.0 } $h0.AddMinutes(5)
    Update-AppHour $ad @{ chrome = 10.0 } @{ chrome = 3000.0; bg = 300.0 } $h0.AddMinutes(6)
    $st = Get-Content (Join-Path $ad 'apps-hour.json') -Raw | ConvertFrom-Json
    Check '同一小時累加（2 分鐘）' ($st.Minutes -eq 2 -and -not $st.Apps.tiny) ($st | ConvertTo-Json -Compress -Depth 4)
    Update-AppHour $ad @{ chrome = 5.0 } @{ chrome = 1000.0 } $h0.AddHours(1)
    $af = Join-Path $ad ('apps-{0:yyyy-MM}.csv' -f $h0)
    $ar = @(if (Test-Path $af) { Import-Csv $af })
    $ch = $ar | Where-Object App -eq 'chrome'
    Check '換小時寫進月檔：chrome 平均 20%、最高 30%、記憶體平均 2500 MB' ($ch -and $ch.CpuAvg -eq '20' -and $ch.CpuMax -eq '30' -and $ch.RamAvgMB -eq '2500' -and $ch.Logged -eq '2') ($ar | ConvertTo-Csv -NoTypeInformation | Out-String)
    Check '背景程式 300 MB 也有記（不只前三名）' (@($ar | Where-Object App -eq 'bg').Count -eq 1) ''
    $st = Get-Content (Join-Path $ad 'apps-hour.json') -Raw | ConvertFrom-Json
    Check '新的小時重新累計' ($st.Minutes -eq 1 -and $st.Hour -eq $h0.AddHours(1).ToString('yyyy-MM-dd HH:00')) ($st | ConvertTo-Json -Compress -Depth 4)

    Write-Host '== 精準溫度（CPU_Core 欄）=='
    Reset-State; Set-Rows '40,84,80,60,5,,1,100,8000,60,150,100,98,2'
    $o = Run 'Check'; Check '核心離 TjMax 2°C → 報核心過熱' ($o -match 'TOAST: CPU 核心過熱') ($o -join ' / ')
    Reset-State; Set-Rows '40,84,80,101,5,,1,100,8000,101,150,100,70,30'
    $o = Run 'Check'; Check '核心 70°C 但溫度區 101 → 以核心為準不報' (-not ($o -match '過熱')) ($o -join ' / ')
    Reset-State; Set-Rows '40,84,80,60,5,,1,100,8000,60,150,100,92,'
    $o = Run 'Check'; Check '讀不到 TjMax、核心 92°C → 報（≥90）' ($o -match 'TOAST: CPU 核心過熱') ($o -join ' / ')

    Write-Host '== 英文介面 =='
    Save $langTxt 'en'
    Reset-State; Set-Rows '40,84,90,101,50,,1,100,8000,101,150,100'
    $o = Run 'Check'; Check 'lang.txt=en → 英文通知' ($o -match 'TOAST: CPU overheating') ($o -join ' / ')
    Check '英文門檻依據' ((Get-Thr).CpuBasis -match 'firmware|default|precise') (Get-Thr).CpuBasis
    Save $langTxt 'zh'

    Write-Host '== 每日報告、記錄保留、新版提醒 =='
    Reset-State; Set-Rows $normal
    $old = Join-Path $logs 'temps-2020-01.csv'; Save $old "$hdr`r`n"
    $keep = Join-Path $logs ('temps-{0:yyyy-MM}.csv' -f (Get-Date).AddMonths(-5)); Save $keep "$hdr`r`n"
    $oldApps = Join-Path $logs 'apps-2020-01.csv'; Save $oldApps "Hour,App`r`n"
    $repFile = Join-Path $logs 'daily-report.txt'
    Remove-Item $repFile -ErrorAction SilentlyContinue
    # 報告時間設成「這一分鐘」，假記錄（前 1～6 分鐘）就落在報告範圍裡
    $slot = (Get-Date).Date.AddHours((Get-Date).Hour).AddMinutes((Get-Date).Minute)
    $setFile = Join-Path $tmp 'settings.txt'
    Check '第一次執行自動產生 settings.txt' ((Test-Path $setFile) -and ([IO.File]::ReadAllText($setFile, [Text.Encoding]::UTF8) -match 'ReportTimes = 22:00')) ''
    Save $setFile ("ReportTimes = {0:HH:mm}`r`nReportNotify = issues`r`n" -f $slot)
    $o = Run 'Daily'
    $rep = [IO.File]::ReadAllText($repFile, [Text.Encoding]::UTF8)
    Check '報告有寫入、標出統計時段' ($rep -match ('===== {0:yyyy-MM-dd HH:mm} ～ {1:yyyy-MM-dd HH:mm} 報告（24 小時）' -f $slot.AddDays(-1), $slot)) $rep
    Check '報告有限速分鐘數' ($rep -match '被限速') $rep
    Check '報告正常、ReportNotify=issues → 不跳報告通知' (-not ($o -match 'TOAST: 硬體報告')) ($o -join ' / ')

    Check '超過 6 個月的記錄被刪除' (-not (Test-Path $old))
    Check '5 個月前的記錄保留' (Test-Path $keep)
    Check '超過 6 個月的程式統計也刪除' (-not (Test-Path $oldApps))
    Check '有新版 → 通知' ($o -match 'TOAST: 機醫 RigDoc 有新版 9.9.9') ($o -join ' / ')
    $o = Run 'Daily'; Check '同一版只提醒一次' (-not ($o -match '有新版')) ($o -join ' / ')

    Write-Host '== 報告時間設定（settings.txt）=='
    $today = (Get-Date).ToString('yyyy-MM-dd')
    function Set-ReportState($last) { Save (Join-Path $logs 'alert-state.json') ('{{"last_maint":"{0}"{1}}}' -f $today, $(if ($last) { ',"last_report":"{0:s}"' -f $last })) }
    # 一天兩份：上一份是 12 小時前 → 背景檢查補寫這一份，統計 12 小時，ReportNotify=always 就算正常也通知
    Save $setFile ("ReportTimes = {0:HH:mm}, {1:HH:mm}`r`nReportNotify = always`r`n" -f $slot, $slot.AddHours(12))
    Remove-Item $repFile; Set-ReportState $slot.AddHours(-12)
    $o = Run 'Check'; $rep = if (Test-Path $repFile) { [IO.File]::ReadAllText($repFile, [Text.Encoding]::UTF8) } else { '' }
    Check '一天兩份 → 背景檢查到點寫報告、統計 12 小時' ($rep -match ('===== {0:yyyy-MM-dd HH:mm} ～ {1:yyyy-MM-dd HH:mm} 報告（12 小時）' -f $slot.AddHours(-12), $slot)) $rep
    Check 'ReportNotify=always → 正常也通知' ($o -match 'TOAST: 硬體報告.*正常') ($o -join ' / ')
    Remove-Item $repFile; $o = Run 'Check'
    Check '同一份報告不重寫' (-not (Test-Path $repFile)) ''
    # 剛升級（狀態檔沒有 last_report）：不補寫舊的，從下一個報告時間開始
    Set-ReportState $null; $o = Run 'Check'
    Check '剛升級 → 不立刻出報告' (-not (Test-Path $repFile)) ''
    # off：完全不出報告
    Save $setFile "ReportTimes = off`r`n"; Set-ReportState $slot.AddDays(-2); $o = Run 'Check'
    Check 'ReportTimes=off → 不出報告' (-not (Test-Path $repFile)) ''
    # 填錯 → 當 22:00
    Save $setFile "ReportTimes = 25:99`r`n"; Remove-Item (Join-Path $logs 'alert-state.json'); $o = Run 'Check'
    $sj = Get-Content (Join-Path $logs 'alert-state.json') -Raw | ConvertFrom-Json
    Check '時間填錯 → 用 22:00' (([datetime]$sj.last_report).ToString('HH:mm') -eq '22:00') $sj.last_report

    Write-Host '== 記錄器 =='
    $cur = Join-Path $logs ('temps-{0:yyyy-MM}.csv' -f (Get-Date))
    $oldHdr = 'Time,SSD_C,SSD_MaxC,CPU_Load,GPU_C,GPU_Load,GPU_W,AC,Battery,FreeRAM_MB,CPU_C'
    Save $cur ("$oldHdr`r`n" + ('{0:yyyy-MM-dd HH:mm:ss},40,84,10,50,1,,1,100,8000,50' -f (Get-Date).AddMinutes(-1)) + "`r`n")
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'log-temps.ps1')
    $lines = [IO.File]::ReadAllLines($cur, [Text.Encoding]::UTF8)
    Check '舊版標題列自動換成新欄位' ($lines[0] -eq $hdr) $lines[0]
    Check '新的一筆欄位數跟標題一致' (($lines[-1].Split(',')).Count -eq ($hdr.Split(',')).Count) $lines[-1]
    $r = $lines[-1].Split(',')
    Check '新的一筆有 CPU 負載和 CPU 效能' (($r[3] -match '^\d+$') -and ($r[11] -match '^\d+$')) $lines[-1]
    Check '新的一筆有最吃記憶體的程式' ($r[17] -match '^[^|:]+:\d+(\|[^|:]+:\d+){0,2}$') $lines[-1]
    $expState = if (Test-Path 'C:\Windows\System32\nvidia-smi.exe') { '^(on|sleep|battery)$' } else { '^igpu$' }
    Check '新的一筆有記顯卡狀態 GPU_State' ($r[15] -match $expState) $lines[-1]
    # 風扇欄：一般權限讀不到 ASUS WMI（或不是 ASUS）→ 空白；讀得到時是整數 RPM
    Check '風扇欄是空白或整數 RPM' (($r[18] -match '^\d*$') -and ($r[19] -match '^\d*$')) $lines[-1]
    if ($r[15] -eq 'igpu') { Check '內顯負載是 0～100 的整數（原始計數器算的）' ($r[5] -match '^\d+$' -and [int]$r[5] -le 100) $lines[-1] }
    . (Join-Path $src 'gpu-state.ps1')
    Check '顯卡負載：沒有起點資料回 null、空資料回 0' (($null -eq (Get-GpuLoad $null @{ x = @(1.0, 1.0) })) -and ((Get-GpuLoad @{} @{ x = @(1.0, 1.0) }) -eq 0)) ''
    $g1 = @{ 'pid_1_luid_0x0_0x1_phys_0_eng_0_engtype_3D' = @(0.0, 0.0); 'pid_2_luid_0x0_0x1_phys_0_eng_0_engtype_3D' = @(0.0, 0.0) }
    $g2 = @{ 'pid_1_luid_0x0_0x1_phys_0_eng_0_engtype_3D' = @(3e6, 1e7); 'pid_2_luid_0x0_0x1_phys_0_eng_0_engtype_3D' = @(2e6, 1e7) }
    Check '顯卡負載：同一張卡各程序加總（30%+20%=50%）' ((Get-GpuLoad $g1 $g2) -eq 50) (Get-GpuLoad $g1 $g2)
    Check '獨顯電源狀態判斷：沒有 NVIDIA 回空字串' ((Get-NvidiaPower @()) -eq '') ''
    Check '機型檔有寫出' (Test-Path (Join-Path $logs 'machine-profile.json'))
    Check '沒有殘留 .tmp 檔' (-not (Get-ChildItem $logs -Filter '*.tmp'))

    Write-Host '== 摘要 =='
    Copy-Item (Join-Path $src 'VERSION') $tmp -Force
    $s = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $summary -LogDir $logs -Hours 2 -NoLive 2>&1 | ForEach-Object { "$_" })
    Check '摘要印出版本' (($s -match '機醫版本：\d') -as [bool]) (($s | Select-Object -First 5) -join ' / ')
    Check '摘要印出 CPU 效能統計' (($s -match '^CPU 效能') -as [bool]) ($s -join ' / ')
    Check '摘要印出門檻依據' (($s -match '門檻依機型') -as [bool]) ($s -join ' / ')
    Set-Rows '40,84,30,,,,1,100,8000,50,150,100,,,sleep' 3
    $s = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $summary -LogDir $logs -Hours 2 -NoLive 2>&1 | ForEach-Object { "$_" })
    Copy-Item (Join-Path $src 'top-procs.ps1') $tmp -Force
    Set-Rows '40,84,80,60,5,,1,100,8000,60,150,100,,,igpu,chrome:40|Code:15,chrome:3000' 5
    $s2 = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $summary -LogDir $logs -Hours 2 -NoLive 2>&1 | ForEach-Object { "$_" })
    Check '摘要列出 CPU 忙時的元凶' (($s2 -match '忙（≥50%）的 5 分鐘：chrome 平均 40%（上榜 5 次）') -as [bool]) ($s2 -join ' / ')
    Save (Join-Path $logs ('apps-{0:yyyy-MM}.csv' -f (Get-Date))) ("Hour,App,Seen,Logged,CpuAvg,CpuMax,RamAvgMB,RamMaxMB`r`n" +
        ('{0:yyyy-MM-dd HH}:00,backupsvc,60,60,3.5,12,450,600' -f (Get-Date).AddHours(-1)) + "`r`n")
    $s3 = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $summary -LogDir $logs -Hours 2 -NoLive 2>&1 | ForEach-Object { "$_" })
    Check '摘要列出每小時統計的程式排行' (($s3 -match '^CPU 前 10：backupsvc 3\.5%（最高 12%）') -as [bool]) ($s3 -join ' / ')
    Check '摘要說明獨顯休眠沒查' (($s -match '休眠沒查 3 筆') -as [bool]) ($s -join ' / ')

    Write-Host '== 歷史圖表 =='
    Set-Rows '40,84,80,60,5,,1,100,8000,60,22,100,75,25,igpu,chrome:40|Code:15,chrome:3000' 30
    Save (Join-Path $logs ('apps-{0:yyyy-MM}.csv' -f (Get-Date))) ("Hour,App,Seen,Logged,CpuAvg,CpuMax,RamAvgMB,RamMaxMB`r`n" +
        ('{0:yyyy-MM-dd HH}:00,backupsvc,60,60,3.5,12,450,600' -f (Get-Date).AddHours(-1)) + "`r`n")
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'report.ps1') -NoOpen 2>&1 | Out-Null
    $html = Join-Path $logs 'report.html'
    Check '產生 report.html' (Test-Path $html)
    if (Test-Path $html) {
        $h = [IO.File]::ReadAllText($html, [Text.Encoding]::UTF8)
        Check '圖表帶資料與核心溫度欄' (($h -match '"CPU_Core"') -and ($h -match '"CPU_Perf"')) ($h.Substring(0, [math]::Min(300, $h.Length)))
        Check '圖表帶元凶資料' ($h -match '"Top_CPU":\["chrome:40\|Code:15"') ''
        Check '圖表帶每小時程式統計' ($h -match '"apps":\{"names":\["backupsvc"\]') ''
        Check '圖表有顯卡圖與功耗欄' (($h -match '"GPU_W"') -and ($h -match "T\('顯卡', 'GPU'\)")) ''
        Check '圖表有應用程式區（地圖、排行、熱圖、出事、記憶體）' (($h -match 'function apps\(') -and ($h -match 'mm-root') -and ($h -match '出事時誰在場')) ''
        Check '懸停一律用懸停卡（DetailTooltipCard 樣式），不用原生 title' (($h -match 'function tipCard\(') -and -not ($h -match '(?<!document)\.title = |<g[^>]*><title>')) ''   # 分頁名稱（<head> 的 <title>、document.title）不算懸停
        Check '圖表不依賴外部 CDN' (-not ($h -match '<script[^>]+src=')) ''
        Check '網頁有「現在／歷史」分頁與即時區' (($h -match 'id="pg-now"') -and ($h -match 'id="pg-hist"') -and ($h -match 'function renderNow\(') -and ($h -match 'function diagnose\(')) ''
    }

    Write-Host '== 本機網頁伺服器（web.ps1）=='
    $web = Join-Path $tmp 'web.ps1'
    $wp = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$web`" -NoOpen -IdleSeconds 8" -PassThru -WindowStyle Hidden
    $wj = Join-Path $logs 'web.json'
    for ($i = 0; $i -lt 30 -and -not (Test-Path $wj); $i++) { Start-Sleep -Milliseconds 500 }
    $ws = if (Test-Path $wj) { Get-Content $wj -Raw | ConvertFrom-Json }
    Check '啟動後寫出 web.json（埠、代碼）' ($ws.Port -gt 0 -and $ws.Token.Length -eq 32) "$ws"
    if ($ws.Port) {
        $base = "http://localhost:$($ws.Port)/$($ws.Token)/"
        function Get-Code([string]$u, [string]$hostHdr) {
            $rq = [Net.WebRequest]::Create($u); $rq.Timeout = 30000
            if ($hostHdr) { $rq.Host = $hostHdr }
            try { $rs = $rq.GetResponse(); $code = [int]$rs.StatusCode; $body = (New-Object IO.StreamReader $rs.GetResponseStream()).ReadToEnd(); $rs.Close(); @($code, $body) }
            catch [Net.WebException] { if ($_.Exception.Response) { @([int]$_.Exception.Response.StatusCode, '') } else { @(0, '') } }
        }
        $r = Get-Code $base; Check '網頁 200、含分頁' ($r[0] -eq 200 -and $r[1] -match 'id="pg-now"') "$($r[0])"
        $r = Get-Code "${base}live"; $lj = $r[1] | ConvertFrom-Json
        Check '即時資料 JSON（CPU、記憶體、程式排行）' ($r[0] -eq 200 -and $null -ne $lj.memTotal -and $lj.memTotal -gt 0 -and $lj.topRam.Count -gt 0 -and @($lj.topRam[0]).Count -eq 2) $r[1]
        Check '即時資料讀到背景記錄的 SSD／核心溫度' ($lj.ssd -eq 40 -and $lj.core -eq 75) "ssd=$($lj.ssd) core=$($lj.core)"
        $r = Get-Code "http://localhost:$($ws.Port)/wrongtoken/live"; Check '代碼錯 → 404' ($r[0] -eq 404) "$($r[0])"
        # Host 不在監聽清單時 http.sys 自己就回 400，到不了 web.ps1；兩種都算擋掉
        $r = Get-Code "${base}live" 'evil.example:80'; Check 'Host 不是本機（DNS rebinding）→ 擋掉' ($r[0] -eq 400 -or $r[0] -eq 404) "$($r[0])"
        $again = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $web -NoOpen 2>&1 | ForEach-Object { "$_" })
        Check '再點一次捷徑 → 沿用同一個伺服器' (($again -join '') -eq $base) ($again -join ' / ')
        $exited = $wp.WaitForExit(30000)
        Check '沒人連線 8 秒 → 伺服器自己結束、清掉 web.json' ($exited -and -not (Test-Path $wj)) "exited=$exited"
    }
    if (-not $wp.HasExited) { $wp.Kill() }

    Write-Host '== 多台設備（sync.ps1，用假中繼）=='
    $relayFile = Join-Path $tmp 'relay-url.txt'
    $relay = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\fake-relay.ps1`" -PortFile `"$relayFile`"" -PassThru -WindowStyle Hidden
    for ($i = 0; $i -lt 30 -and -not (Test-Path $relayFile); $i++) { Start-Sleep -Milliseconds 300 }
    $relayUrl = (Get-Content $relayFile -Raw).Trim()
    try {
        # 兩台設備：A＝目前的測試資料夾，B＝另外複製一份（各自的 logs、各自的 sync.json）
        $devA = $tmp; $devB = Join-Path $tmp 'devB'
        New-Item -ItemType Directory (Join-Path $devB 'logs') -Force | Out-Null
        Get-ChildItem $tmp -File | Where-Object { $_.Extension -in '.ps1', '.txt' -or $_.Name -eq 'VERSION' } | Copy-Item -Destination $devB
        foreach ($d in $devA, $devB) { Copy-Item (Join-Path $src 'sync.ps1') $d }
        Get-ChildItem $logs -Filter '*-20*.csv' | Copy-Item -Destination (Join-Path $devB 'logs')
        foreach ($d in $devA, $devB) { Save (Join-Path $d 'sync-url.txt') $relayUrl }
        function SyncCall([string]$dir, [string]$cmd) { @(& powershell -NoProfile -ExecutionPolicy Bypass -Command ". '$dir\sync.ps1'; $cmd" 2>&1 | ForEach-Object { "$_" }) }
        function RelayList([string]$gid) { @((Invoke-WebRequest "$relayUrl/v1/g/$gid" -UseBasicParsing).Content | ConvertFrom-Json | ForEach-Object { $_.devices }) }

        $code = (SyncCall $devA "New-SyncGroup '公司筆電'") -join ''
        Check '建立群組 → 配對碼 16 字（不含 0 o 1 l i）' ($code -match '^[2-9a-hj-km-np-z]{4}(-[2-9a-hj-km-np-z]{4}){3}$') $code
        $sj = [IO.File]::ReadAllText((Join-Path $devA 'logs\sync.json'), [Text.Encoding]::UTF8)
        Check '設定檔裡配對碼有加密（DPAPI），不是明文' (-not $sj.Contains($code) -and -not $sj.Contains(($code -replace '-', ''))) ''
        $gid = (SyncCall $devA "(Get-SyncKeys '$code').Gid") -join ''
        $l1 = @(RelayList $gid)   # 函式回傳一筆時會被拆成單一物件，呼叫端要再包 @()
        Check '中繼上有 A 這台' ($l1.Count -eq 1) ($l1 | ConvertTo-Json -Compress)
        $blob = (Invoke-WebRequest "$relayUrl/v1/g/$gid/$($l1[0].id)" -UseBasicParsing).Content
        $blobText = [Text.Encoding]::UTF8.GetString([byte[]]$blob) + [Text.Encoding]::ASCII.GetString([byte[]]$blob)
        Check '中繼上的資料看不出內容（沒有設備名稱、欄位名）' (-not $blobText.Contains('公司筆電') -and -not $blobText.Contains('CPU_C') -and -not $blobText.Contains('chrome')) ''

        $bad = (SyncCall $devB "try { Join-SyncGroup '$(SyncCall $devB 'New-SyncCode')' 'X' `$true } catch { 'ERR:' + `$_.Exception.Message }") -join ''
        Check '不存在的配對碼 → 說找不到群組' ($bad -match '^ERR:.*找不到') $bad
        $bad = (SyncCall $devB "try { Join-SyncGroup 'abcd-efgh-ijkl-mnop' 'X' `$true } catch { 'ERR:' + `$_.Exception.Message }") -join ''
        Check '配對碼有 i／l／o 等字 → 說格式不對' ($bad -match '^ERR:.*格式') $bad
        Check '加入失敗不會留下設定' (-not (Test-Path (Join-Path $devB 'logs\sync.json'))) ''

        $j = (SyncCall $devB "Join-SyncGroup '$($code.ToUpper() -replace '-', ' ')' 'TUF' `$true") -join ''
        Check 'B 用配對碼加入（大寫、空白也可以）→ 看到 1 台' ($j -eq '1') $j
        $pb = @(Get-ChildItem (Join-Path $devB 'logs\peers') -Filter '*.json')
        $pbText = if ($pb) { [IO.File]::ReadAllText($pb[0].FullName, [Text.Encoding]::UTF8) } else { '' }
        Check 'B 解密後拿到 A 的名稱與歷史資料' ($pbText -match '"name":"公司筆電"' -and $pbText -match '"data":\{"meta":' -and $pbText -match '"CPU_C"') ($pbText.Substring(0, [math]::Min(120, $pbText.Length)))
        $sa = (SyncCall $devA 'Update-SyncPeers 0; Get-SyncStateJson') -join '' | ConvertFrom-Json
        Check 'A 下載後看到 B（雙向）' ($sa.state.joined -and @($sa.peers).Count -eq 1) ($sa | ConvertTo-Json -Compress)
        $bad = (SyncCall $devB "try { Join-SyncGroup '$(SyncCall $devB 'New-SyncCode')' 'X' `$true } catch { 'ERR:' + `$_.Exception.Message }") -join ''
        Check '已在群組裡再加入別的 → 擋下' ($bad -match '^ERR:.*已經在') $bad
        Check '擋下後原本下載的別台資料還在' (@(Get-ChildItem (Join-Path $devB 'logs\peers') -Filter '*.json').Count -eq 1) ''

        # 本機網頁伺服器的設備端點
        $wa = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$devA\web.ps1`" -NoOpen -IdleSeconds 30" -PassThru -WindowStyle Hidden
        $wjA = Join-Path $devA 'logs\web.json'
        for ($i = 0; $i -lt 30 -and -not (Test-Path $wjA); $i++) { Start-Sleep -Milliseconds 500 }
        $wsA = Get-Content $wjA -Raw | ConvertFrom-Json
        $baseA = "http://localhost:$($wsA.Port)/$($wsA.Token)/"
        $r = Get-Code "${baseA}sync"; $sv = $r[1] | ConvertFrom-Json
        Check '網頁 sync：已加入、1 台' ($r[0] -eq 200 -and $sv.state.joined -and @($sv.peers).Count -eq 1) $r[1]
        $r = Get-Code "${baseA}peer/$(@($sv.peers)[0])"; Check '網頁 peer：拿到 B 的資料' ($r[0] -eq 200 -and $r[1] -match '"name":"TUF"') "$($r[0])"
        function Post-Sync([string]$u, [string]$origin) {
            $rq = [Net.WebRequest]::Create($u); $rq.Method = 'POST'; $rq.ContentType = 'application/json'; $rq.Timeout = 60000
            if ($origin) { $rq.Headers['Origin'] = $origin }
            $b = [Text.Encoding]::UTF8.GetBytes('{}'); $rq.ContentLength = $b.Length; $s = $rq.GetRequestStream(); $s.Write($b, 0, $b.Length); $s.Close()
            try { $rs = $rq.GetResponse(); $t = (New-Object IO.StreamReader $rs.GetResponseStream()).ReadToEnd(); $rs.Close(); @(200, $t) }
            catch [Net.WebException] { if ($_.Exception.Response) { @([int]$_.Exception.Response.StatusCode, '') } else { @(0, '') } }
        }
        $r = Post-Sync "${baseA}sync/update" 'http://evil.example'; Check '別的網站送來的按鈕動作 → 403' ($r[0] -eq 403) "$($r[0])"
        $r = Post-Sync "${baseA}sync/update" "http://localhost:$($wsA.Port)"; Check '本機網頁按「立即更新」→ 成功' ($r[0] -eq 200 -and $r[1] -match '"ok":true') $r[1]
        $wa.Kill()

        $before = (RelayList $gid | Where-Object { $_.id -ne $l1[0].id }).updated
        SyncCall $devB 'Invoke-SyncAuto' | Out-Null
        $after = (RelayList $gid | Where-Object { $_.id -ne $l1[0].id }).updated
        Check '剛上傳過 → 背景排程不重傳' ($before -eq $after) "$before / $after"
        SyncCall $devB 'Invoke-SyncAuto -Force' | Out-Null
        $after = (RelayList $gid | Where-Object { $_.id -ne $l1[0].id }).updated
        Check '寫完報告（-Force）→ 重新上傳' ($before -ne $after) "$before / $after"
        SyncCall $devB 'Set-SyncOptions $null $false' | Out-Null
        Check 'B 取消分享 → 中繼上只剩 A' (@(RelayList $gid).Count -eq 1) ''
        Check 'B 取消分享後仍看得到 A' (@(Get-ChildItem (Join-Path $devB 'logs\peers') -Filter '*.json').Count -eq 1) ''
        $ex = (SyncCall $devA 'Exit-SyncGroup') -join ''
        Check 'A 離開 → 中繼刪掉 A、本機設定清掉' ($ex -eq 'True' -and @(RelayList $gid).Count -eq 0 -and -not (Test-Path (Join-Path $devA 'logs\sync.json'))) $ex
        SyncCall $devB 'Update-SyncPeers 0' | Out-Null
        Check 'A 離開後，B 下載時把 A 的資料清掉' (@(Get-ChildItem (Join-Path $devB 'logs\peers') -Filter '*.json').Count -eq 0) ''
    } catch { Check '多台設備測試沒有中途出錯' $false "$_" }   # 沒有這個 catch，出錯時整段會被默默跳過、還顯示全部通過
    finally { if (-not $relay.HasExited) { $relay.Kill() } }
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "通過 $script:pass 項、失敗 $script:fail 項" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
exit [int]($script:fail -gt 0)
