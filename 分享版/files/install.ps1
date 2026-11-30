# HWMonitor 安裝：複製到 %USERPROFILE%\HWMonitor，建立排程與桌面捷徑。
param([switch]$Elevated, [string]$User)
$dest = Join-Path $env:USERPROFILE 'HWMonitor'

if (-not $Elevated) {
    Write-Host '== HWMonitor 效能監控 安裝 ==' -ForegroundColor Cyan
    New-Item -ItemType Directory -Force $dest | Out-Null
    if ((Resolve-Path $PSScriptRoot).Path -ne (Resolve-Path $dest).Path) {
        Copy-Item (Join-Path $PSScriptRoot '*') $dest -Recurse -Force
    }
    Get-ChildItem $dest -Recurse -File | Unblock-File
    $result = Join-Path $dest 'install-result.txt'
    Remove-Item $result -ErrorAction SilentlyContinue
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name

    Write-Host '接下來會跳出「是否允許此 App 變更裝置」，請按「是」。'
    try {
        Start-Process powershell -Verb RunAs -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$dest\install.ps1`" -Elevated -User `"$me`""
    } catch { }
    if (-not (Test-Path $result)) {
        Write-Host '安裝沒有完成（可能按了「否」）。請再執行一次「安裝.bat」。' -ForegroundColor Red
        Read-Host '按 Enter 關閉'; return
    }
    Get-Content $result -Encoding UTF8 | Write-Host
    if (Select-String -Path $result -Pattern 'ERROR' -Quiet) { Read-Host '安裝失敗，按 Enter 關閉'; return }

    $ws  = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Desktop')) '即時效能監控.lnk'))
    $lnk.TargetPath       = 'powershell.exe'
    $lnk.Arguments        = "-NoProfile -ExecutionPolicy Bypass -File `"$dest\live-view.ps1`""
    $lnk.WorkingDirectory = $dest
    $lnk.IconLocation     = 'C:\Windows\System32\taskmgr.exe,0'
    $lnk.Save()

    & powershell -NoProfile -ExecutionPolicy Bypass -File "$dest\alert-check.ps1" -Test
    Write-Host ''
    Write-Host '安裝完成！' -ForegroundColor Green
    Write-Host '・桌面多了「即時效能監控」，點兩下就能看即時狀態'
    Write-Host '・背景每分鐘記錄一次；溫度過高或記憶體不足會跳通知'
    Write-Host "・記錄檔在 $dest\logs"
    Write-Host '・右下角應該剛跳出一則「HWMonitor 測試通知」'
    Read-Host '按 Enter 關閉'
    return
}

# ===== 以下以系統管理員執行 =====
$result = Join-Path $PSScriptRoot 'install-result.txt'
try {
    $ErrorActionPreference = 'Stop'
    $logger = Join-Path $PSScriptRoot 'log-temps.ps1'
    $alert  = Join-Path $PSScriptRoot 'alert-check.ps1'
    & powershell -NoProfile -ExecutionPolicy Bypass -File $logger

    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

    # 1) 每分鐘記錄（SYSTEM，才讀得到 SSD 溫度）
    Register-ScheduledTask -TaskName 'HWMonitor-Temps' -Force `
        -Action    (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$logger`"") `
        -Trigger   (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)) `
        -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) `
        -Settings  $set -Description '每分鐘記錄溫度與效能' | Out-Null

    # 2) 每 15 分鐘檢查異常、3) 每天 22:00 報告（以使用者身分，才能跳通知）
    $userP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
    $base  = "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$alert`""
    Register-ScheduledTask -TaskName 'HWMonitor-AlertCheck' -Force `
        -Action (New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "$base -Mode Check") `
        -Trigger (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes 15)) `
        -Principal $userP -Settings $set -Description '每 15 分鐘檢查異常並通知' | Out-Null
    Register-ScheduledTask -TaskName 'HWMonitor-DailyReport' -Force `
        -Action (New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "$base -Mode Daily") `
        -Trigger (New-ScheduledTaskTrigger -Daily -At 22:00) `
        -Principal $userP -Settings $set -Description '每天 22:00 產生每日報告' | Out-Null

    $row = Get-ChildItem (Join-Path $PSScriptRoot 'logs') -Filter 'temps-*.csv' | Select-Object -Last 1 | ForEach-Object { Get-Content $_.FullName -Tail 1 }
    @('排程建立完成：HWMonitor-Temps / AlertCheck / DailyReport', "第一筆記錄：$row") | Out-File $result -Encoding utf8
} catch {
    "ERROR: $($_.Exception.Message)" | Out-File $result -Encoding utf8
}
