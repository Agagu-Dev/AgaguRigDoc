# 機醫 RigDoc 安裝：複製到 %USERPROFILE%\RigDoc，建立排程與桌面捷徑。
# 若裝過舊版（舊名 HWMonitor），會移除舊排程與捷徑，並把舊的記錄檔複製過來。
param([switch]$Elevated, [string]$User, [switch]$RemoveOld)
$dest = Join-Path $env:USERPROFILE 'RigDoc'
$old  = Join-Path $env:USERPROFILE 'HWMonitor'
$oldTasks = 'HWMonitor-Temps', 'HWMonitor-AlertCheck', 'HWMonitor-DailyReport'

if (-not $Elevated) {
    Write-Host '== 機醫 RigDoc 安裝 ==' -ForegroundColor Cyan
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
        Write-Host '已把舊版（HWMonitor）的記錄檔複製過來。'
    }

    $result = Join-Path $dest 'install-result.txt'
    Remove-Item $result -ErrorAction SilentlyContinue
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $extra = if ($hadOld) { ' -RemoveOld' } else { '' }

    Write-Host '接下來會跳出「是否允許此 App 變更裝置」，請按「是」。'
    try {
        Start-Process powershell -Verb RunAs -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$dest\install.ps1`" -Elevated -User `"$me`"$extra"
    } catch { }
    if (-not (Test-Path $result)) {
        Write-Host '安裝沒有完成（可能按了「否」）。請再執行一次「安裝.bat」。' -ForegroundColor Red
        Read-Host '按 Enter 關閉'; return
    }
    Get-Content $result -Encoding UTF8 | Write-Host
    if (Select-String -Path $result -Pattern 'ERROR' -Quiet) { Read-Host '安裝失敗，按 Enter 關閉'; return }

    $desktop = [Environment]::GetFolderPath('Desktop')
    if ($hadOld) { Remove-Item (Join-Path $desktop '即時效能監控.lnk') -ErrorAction SilentlyContinue }
    $ws  = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path $desktop '機醫 RigDoc.lnk'))
    $lnk.TargetPath       = 'powershell.exe'
    $lnk.Arguments        = "-NoProfile -ExecutionPolicy Bypass -File `"$dest\live-view.ps1`""
    $lnk.WorkingDirectory = $dest
    $lnk.IconLocation     = 'C:\Windows\System32\taskmgr.exe,0'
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

    & powershell -NoProfile -ExecutionPolicy Bypass -File "$dest\alert-check.ps1" -Test
    Write-Host ''
    Write-Host '安裝完成！' -ForegroundColor Green
    Write-Host '・桌面多了「機醫 RigDoc」，點兩下就能看即時狀態'
    Write-Host '・背景每分鐘記錄一次；CPU／顯卡／SSD 過熱或記憶體不足會跳通知'
    Write-Host "・記錄檔在 $dest\logs"
    Write-Host '・右下角應該剛跳出一則「機醫 RigDoc 測試通知」'
    if ($hasSkill) { Write-Host '・已安裝 Claude Code skill「rigdoc」：問 Claude 電腦效能／溫度時，它會自動查機醫記錄' }
    if ($hadOld) { Write-Host "・舊版已停用，確認沒問題後可以把舊資料夾 $old 刪掉" -ForegroundColor Yellow }
    Read-Host '按 Enter 關閉'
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

    # 2) 每 15 分鐘檢查異常、3) 每天 22:00 報告（以使用者身分，才能跳通知）
    $userP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
    $base  = "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$alert`""
    Register-ScheduledTask -TaskName 'RigDoc-AlertCheck' -Force `
        -Action (New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "$base -Mode Check") `
        -Trigger (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes 15)) `
        -Principal $userP -Settings $set -Description '機醫 RigDoc：每 15 分鐘檢查異常並通知' | Out-Null
    Register-ScheduledTask -TaskName 'RigDoc-DailyReport' -Force `
        -Action (New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "$base -Mode Daily") `
        -Trigger (New-ScheduledTaskTrigger -Daily -At 22:00) `
        -Principal $userP -Settings $set -Description '機醫 RigDoc：每天 22:00 產生每日報告' | Out-Null

    $row = Get-ChildItem (Join-Path $PSScriptRoot 'logs') -Filter 'temps-*.csv' | Sort-Object Name | Select-Object -Last 1 | ForEach-Object { Get-Content $_.FullName -Tail 1 }
    $lines = @('排程建立完成：RigDoc-Temps / AlertCheck / DailyReport', "第一筆記錄：$row")
    if ($RemoveOld) { $lines += '已移除舊版排程：HWMonitor-Temps / AlertCheck / DailyReport' }
    $lines | Out-File $result -Encoding utf8
} catch {
    "ERROR: $($_.Exception.Message)" | Out-File $result -Encoding utf8
}
