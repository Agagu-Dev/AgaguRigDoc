# 機醫 RigDoc 解除安裝：移除排程與桌面捷徑，記錄檔保留。
param([switch]$Elevated)
if (-not $Elevated) {
    Write-Host '接下來會跳出「是否允許此 App 變更裝置」，請按「是」。'
    try { Start-Process powershell -Verb RunAs -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Elevated" } catch { Write-Host '已取消。'; Read-Host '按 Enter 關閉'; return }
    Remove-Item (Join-Path ([Environment]::GetFolderPath('Desktop')) '機醫 RigDoc.lnk') -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $env:USERPROFILE '.claude\skills\rigdoc') -Recurse -Force -ErrorAction SilentlyContinue   # Claude Code skill
    $left = Get-ScheduledTask -TaskName 'RigDoc-*' -ErrorAction SilentlyContinue
    if ($left) { Write-Host '還有排程沒移除：' ($left.TaskName -join ', ') -ForegroundColor Red }
    else { Write-Host '已移除所有排程與桌面捷徑。' -ForegroundColor Green }
    Write-Host "記錄檔仍保留在 $PSScriptRoot，不需要的話可以直接刪掉整個資料夾。"
    Read-Host '按 Enter 關閉'
    return
}
'RigDoc-Temps', 'RigDoc-AlertCheck', 'RigDoc-DailyReport' | ForEach-Object {
    Unregister-ScheduledTask -TaskName $_ -Confirm:$false -ErrorAction SilentlyContinue
}
