# 機醫 RigDoc 安裝：複製到 %USERPROFILE%\RigDoc，建立排程與桌面捷徑。
# 若裝過舊版（舊名 HWMonitor），會移除舊排程與捷徑，並把舊的記錄檔複製過來。
param([switch]$Elevated, [string]$User, [switch]$RemoveOld)
$dest = Join-Path $env:USERPROFILE 'RigDoc'
$old  = Join-Path $env:USERPROFILE 'HWMonitor'
$oldTasks = 'HWMonitor-Temps', 'HWMonitor-AlertCheck', 'HWMonitor-DailyReport'
. (Join-Path $PSScriptRoot 'lang.ps1')
# 桌面捷徑名稱（兩種語言都列出來，換語言重裝時才清得掉另一種）
$lnkNames = @{ zh = '機醫 RigDoc.lnk', '機醫 RigDoc 歷史圖表.lnk'; en = 'RigDoc.lnk', 'RigDoc History.lnk' }

if (-not $Elevated) {
    Write-Host (L '== 機醫 RigDoc 安裝 ==' '== RigDoc setup ==') -ForegroundColor Cyan
    New-Item -ItemType Directory -Force $dest | Out-Null
    if ((Resolve-Path $PSScriptRoot).Path -ne (Resolve-Path $dest).Path) {
        Copy-Item (Join-Path $PSScriptRoot '*') $dest -Recurse -Force
    }
    Get-ChildItem $dest -Recurse -File | Unblock-File

    # 舊版分享版才有 live-view.ps1（作者自用的 HWMonitor 資料夾沒有，不會被誤動）
    $hadOld = Test-Path (Join-Path $old 'live-view.ps1')
    if ($hadOld -and (Test-Path (Join-Path $old 'logs'))) {
        $newLogs = Join-Path $dest 'logs'
        New-Item -ItemType Directory -Force $newLogs | Out-Null
        Get-ChildItem (Join-Path $old 'logs') -File |
            Where-Object { -not (Test-Path (Join-Path $newLogs $_.Name)) } |
            Copy-Item -Destination $newLogs
        Write-Host (L '已把舊版（HWMonitor）的記錄檔複製過來。' 'Copied the records from the old version (HWMonitor).')
    }

    $result = Join-Path $dest 'install-result.txt'
    Remove-Item $result -ErrorAction SilentlyContinue
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $extra = if ($hadOld) { ' -RemoveOld' } else { '' }

    Write-Host (L '接下來會跳出「是否允許此 App 變更裝置」，請按「是」。' 'A "Do you want to allow this app to make changes" prompt will appear next: click Yes.')
    try {
        Start-Process powershell -Verb RunAs -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$dest\install.ps1`" -Elevated -User `"$me`"$extra"
    } catch { }
    if (-not (Test-Path $result)) {
        Write-Host (L '安裝沒有完成（可能按了「否」）。請再執行一次「安裝.bat」。' 'Setup did not finish (maybe you clicked No). Run Install.bat again.') -ForegroundColor Red
        Read-Host (L '按 Enter 關閉' 'Press Enter to close'); return
    }
    Get-Content $result -Encoding UTF8 | Write-Host
    if (Select-String -Path $result -Pattern 'ERROR' -Quiet) { Read-Host (L '安裝失敗，按 Enter 關閉' 'Setup failed. Press Enter to close'); return }

    $desktop = [Environment]::GetFolderPath('Desktop')
    if ($hadOld) { Remove-Item (Join-Path $desktop '即時效能監控.lnk') -ErrorAction SilentlyContinue }
    $lnkNames.zh + $lnkNames.en | ForEach-Object { Remove-Item (Join-Path $desktop $_) -ErrorAction SilentlyContinue }
    $names = $lnkNames[$script:RigLang]
    $ws  = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path $desktop $names[0]))
    $lnk.TargetPath       = 'powershell.exe'
    $lnk.Arguments        = "-NoProfile -ExecutionPolicy Bypass -File `"$dest\live-view.ps1`""
    $lnk.WorkingDirectory = $dest
    $lnk.IconLocation     = "$dest\icons\rigdoc.ico,0"   # 圖示由 分享版\tools\make-icons.ps1 產生
    $lnk.Save()
    # 歷史圖表：產生本機網頁後用預設瀏覽器打開，視窗隱藏
    $lnk = $ws.CreateShortcut((Join-Path $desktop $names[1]))
    $lnk.TargetPath       = 'powershell.exe'
    $lnk.Arguments        = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dest\report.ps1`""
    $lnk.WorkingDirectory = $dest
    $lnk.IconLocation     = "$dest\icons\rigdoc-history.ico,0"
    $lnk.Save()

    # 有裝 Claude Code（有 %USERPROFILE%\.claude）就順便裝 skill，讓 Claude 被問到效能／溫度時會來查機醫記錄
    $claudeDir = Join-Path $env:USERPROFILE '.claude'
    $skillSrc  = Join-Path $dest 'claude-skill\rigdoc'
    $hasSkill  = $false
    if ((Test-Path $claudeDir) -and (Test-Path $skillSrc)) {
        $skillDst = Join-Path $claudeDir 'skills\rigdoc'
        New-Item -ItemType Directory -Force $skillDst | Out-Null
        Copy-Item (Join-Path $skillSrc '*') $skillDst -Force
        $hasSkill = $true
    }

    # 精準溫度模組（可選，預設不裝）：要下載第三方函式庫並安裝核心驅動，所以一定先問
    $hasPrecise = Test-Path (Join-Path $dest 'lhm\LibreHardwareMonitorLib.dll')
    if (-not $hasPrecise) {
        Write-Host ''
        Write-Host (L '【可選】精準溫度模組：目前 CPU 溫度是主機板量的估計值。加裝後可以讀到 CPU 晶片的核心溫度，' `
                      '[Optional] Precise temperature module: the CPU temperature is currently a motherboard estimate. With this module RigDoc reads') -ForegroundColor Cyan
        Write-Host (L '  需要從 GitHub 下載 LibreHardwareMonitor（約 6.5 MB）並安裝 PawnIO 核心驅動（微軟簽章），少數防毒軟體可能會提醒。' `
                      '  the real CPU core temperature. It downloads LibreHardwareMonitor (~6.5 MB) from GitHub and installs the PawnIO kernel driver (Microsoft-signed); a few antivirus tools may warn about it.')
        Write-Host (L '  不裝也沒關係，「CPU 被限速」通知照樣有效。之後想裝：執行 RigDoc\precise-temp.ps1 -Install' `
                      '  It is optional: throttling notifications work without it. To add it later, run RigDoc\precise-temp.ps1 -Install')
        $ans = Read-Host (L '要加裝嗎？輸入 y 安裝，直接按 Enter 跳過' 'Install it? Type y to install, or press Enter to skip')
        if ($ans -match '^\s*[yY]') { & powershell -NoProfile -ExecutionPolicy Bypass -File "$dest\precise-temp.ps1" -Install }
    }

    & powershell -NoProfile -ExecutionPolicy Bypass -File "$dest\alert-check.ps1" -Test
    Write-Host ''
    $ver = "$(Get-Content (Join-Path $dest 'VERSION') -TotalCount 1 -Encoding UTF8)".Trim()
    Write-Host (L "安裝完成！（版本 $ver）" "Setup complete! (version $ver)") -ForegroundColor Green
    Write-Host (L "・桌面多了「$($names[0] -replace '\.lnk$')」，點兩下就能看即時狀態" "- Desktop shortcut ""$($names[0] -replace '\.lnk$')"": double-click for live status")
    Write-Host (L "・桌面多了「$($names[1] -replace '\.lnk$')」，點兩下用瀏覽器看最近 30 天的圖表" "- Desktop shortcut ""$($names[1] -replace '\.lnk$')"": double-click for 30-day charts in your browser")
    Write-Host (L '・背景每分鐘記錄一次；過熱、CPU 被限速、記憶體不足會跳通知' '- Records every minute in the background; notifies you about overheating, CPU throttling and low memory')
    Write-Host (L "・記錄檔在 $dest\logs" "- Records are in $dest\logs")
    Write-Host (L "・報告時間（預設每天 22:00，可改成一天兩次）在 $dest\settings.txt，用記事本改" "- Report times (default daily at 22:00, can be twice a day) are in $dest\settings.txt; edit with Notepad")
    Write-Host (L '・右下角應該剛跳出一則「機醫 RigDoc 測試通知」' '- A "RigDoc test notification" should have just appeared in the corner')
    if ($hasSkill) { Write-Host (L '・已安裝 Claude Code skill「rigdoc」：問 Claude 電腦效能／溫度時，它會自動查機醫記錄' '- Installed the Claude Code skill "rigdoc": ask Claude about performance or temperatures and it will check these records') }
    if ($hadOld) { Write-Host (L "・舊版已停用，確認沒問題後可以把舊資料夾 $old 刪掉" "- The old version is disabled; once everything works you can delete $old") -ForegroundColor Yellow }
    Read-Host (L '按 Enter 關閉' 'Press Enter to close')
    return
}

# ===== 以下以系統管理員執行 =====
$result = Join-Path $PSScriptRoot 'install-result.txt'
try {
    $ErrorActionPreference = 'Stop'
    if ($RemoveOld) {
        $oldTasks | ForEach-Object { Unregister-ScheduledTask -TaskName $_ -Confirm:$false -ErrorAction SilentlyContinue }
    }
    $logger = Join-Path $PSScriptRoot 'log-temps.ps1'
    $alert  = Join-Path $PSScriptRoot 'alert-check.ps1'
    & powershell -NoProfile -ExecutionPolicy Bypass -File $logger

    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

    # 1) 每分鐘記錄（SYSTEM，才讀得到 SSD 溫度）
    Register-ScheduledTask -TaskName 'RigDoc-Temps' -Force `
        -Action    (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$logger`"") `
        -Trigger   (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)) `
        -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) `
        -Settings  $set -Description '機醫 RigDoc：每分鐘記錄溫度與效能' | Out-Null

    # 2) 每 15 分鐘檢查異常，順便在 settings.txt 設定的時間寫報告（以使用者身分，才能跳通知）。
    #    對齊整點、15、30、45 分，報告才會準時；1.0.4 以前另有固定 22:00 的 RigDoc-DailyReport，改由這裡處理，移除
    $userP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
    $base  = "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$alert`""
    $n = Get-Date; $q = $n.Date.AddHours($n.Hour).AddMinutes(15 * ([math]::Floor($n.Minute / 15) + 1))
    if (($q - $n).TotalMinutes -lt 1) { $q = $q.AddMinutes(15) }
    Register-ScheduledTask -TaskName 'RigDoc-AlertCheck' -Force `
        -Action (New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "$base -Mode Check") `
        -Trigger (New-ScheduledTaskTrigger -Once -At $q -RepetitionInterval (New-TimeSpan -Minutes 15)) `
        -Principal $userP -Settings $set -Description '機醫 RigDoc：每 15 分鐘檢查異常並通知；到了 settings.txt 的報告時間寫報告' | Out-Null
    Unregister-ScheduledTask -TaskName 'RigDoc-DailyReport' -Confirm:$false -ErrorAction SilentlyContinue

    $row = Get-ChildItem (Join-Path $PSScriptRoot 'logs') -Filter 'temps-*.csv' | Sort-Object Name | Select-Object -Last 1 | ForEach-Object { Get-Content $_.FullName -Tail 1 }
    $lines = @((L '排程建立完成：RigDoc-Temps / AlertCheck' 'Scheduled tasks created: RigDoc-Temps / AlertCheck'),
               (L "第一筆記錄：$row" "First record: $row"))
    if ($RemoveOld) { $lines += (L '已移除舊版排程：HWMonitor-Temps / AlertCheck / DailyReport' 'Removed old tasks: HWMonitor-Temps / AlertCheck / DailyReport') }
    $lines | Out-File $result -Encoding utf8
} catch {
    "ERROR: $($_.Exception.Message)" | Out-File $result -Encoding utf8
}
