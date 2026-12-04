# 機醫 RigDoc 解除安裝：移除排程與桌面捷徑，記錄檔保留。
param([switch]$Elevated, [switch]$RemoveDriver)
. (Join-Path $PSScriptRoot 'lang.ps1')
if (-not $Elevated) {
    $extra = ''
    if (Test-Path (Join-Path $PSScriptRoot 'lhm')) {
        Write-Host (L '有裝精準溫度模組。PawnIO 驅動可能也有其他軟體（例如 FanControl）在用。' 'The precise temperature module is installed. Other software (e.g. FanControl) may also use the PawnIO driver.')
        $ans = Read-Host (L '要一併移除 PawnIO 驅動嗎？輸入 y 移除，直接按 Enter 保留' 'Remove the PawnIO driver too? Type y to remove, or press Enter to keep it')
        if ($ans -match '^\s*[yY]') { $extra = ' -RemoveDriver' }
    }
    Write-Host (L '接下來會跳出「是否允許此 App 變更裝置」，請按「是」。' 'A "Do you want to allow this app to make changes" prompt will appear next: click Yes.')
    try { Start-Process powershell -Verb RunAs -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Elevated$extra" }
    catch { Write-Host (L '已取消。' 'Cancelled.'); Read-Host (L '按 Enter 關閉' 'Press Enter to close'); return }
    $desktop = [Environment]::GetFolderPath('Desktop')
    '機醫 RigDoc.lnk', '機醫 RigDoc 歷史圖表.lnk', 'RigDoc.lnk', 'RigDoc History.lnk' |
        ForEach-Object { Remove-Item (Join-Path $desktop $_) -ErrorAction SilentlyContinue }
    Remove-Item (Join-Path $env:USERPROFILE '.claude\skills\rigdoc') -Recurse -Force -ErrorAction SilentlyContinue   # Claude Code skill
    # 有加入多台設備群組：離開，刪掉雲端（中繼）上這台的資料。配對碼用 DPAPI 存，只有安裝者本人的帳號解得開，所以放在這段（一般權限）做
    if (Test-Path (Join-Path $PSScriptRoot 'logs\sync.json')) {
        . (Join-Path $PSScriptRoot 'sync.ps1')
        if (Exit-SyncGroup) { Write-Host (L '已離開設備群組，雲端上這台的資料已刪除。' 'Left the device group; this PC''s data was deleted from the relay.') }
        else { Write-Host (L '離開設備群組失敗（可能沒網路），雲端上這台的資料 90 天沒更新會自動刪除。' 'Could not leave the device group (no network?); this PC''s data on the relay is deleted automatically after 90 days without updates.') -ForegroundColor Yellow }
    }
    $left = Get-ScheduledTask -TaskName 'RigDoc-*' -ErrorAction SilentlyContinue
    if ($left) { Write-Host (L '還有排程沒移除：' 'Some tasks were not removed: ') ($left.TaskName -join ', ') -ForegroundColor Red }
    else { Write-Host (L '已移除所有排程與桌面捷徑。' 'Removed all scheduled tasks and desktop shortcuts.') -ForegroundColor Green }
    Write-Host (L "記錄檔仍保留在 $PSScriptRoot，不需要的話可以直接刪掉整個資料夾。" "Your records are still in $PSScriptRoot; delete the whole folder if you no longer need them.")
    Read-Host (L '按 Enter 關閉' 'Press Enter to close')
    return
}
'RigDoc-Temps', 'RigDoc-AlertCheck', 'RigDoc-DailyReport' | ForEach-Object {
    Unregister-ScheduledTask -TaskName $_ -Confirm:$false -ErrorAction SilentlyContinue
}
# 排程停了才移除精準溫度模組（不然記錄器可能正載入 DLL）
if (Test-Path (Join-Path $PSScriptRoot 'lhm')) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'precise-temp.ps1'), '-Elevated', '-Uninstall')
    if ($RemoveDriver) { $a += '-RemoveDriver' }
    & powershell @a
}
