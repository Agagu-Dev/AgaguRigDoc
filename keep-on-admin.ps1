# 保持電腦常開（需以系統管理員執行）— 2026-11-27 建立
# 1) Windows Update：有人登入時不自動重新開機（更新照常下載，重開時機由你決定）
# 2) 關閉休眠（也會關掉「快速啟動」）：避免待命後自動轉休眠、醒來顯卡出錯
# 還原：
#   Remove-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Name NoAutoRebootWithLoggedOnUsers
#   powercfg /h on
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host '沒有系統管理員權限，什麼都沒改。' -ForegroundColor Red
    Write-Host '請在開始功能表的「Windows PowerShell」按右鍵 →「以系統管理員身分執行」，視窗標題會出現「系統管理員」字樣。'
    return
}
$key = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
New-Item -Path $key -Force | Out-Null
Set-ItemProperty -Path $key -Name NoAutoRebootWithLoggedOnUsers -Type DWord -Value 1
powercfg /h off
$v = (Get-ItemProperty $key -ErrorAction SilentlyContinue).NoAutoRebootWithLoggedOnUsers
Write-Host ('更新自動重開：{0}' -f $(if ($v -eq 1) { '已關閉' } else { '設定失敗' })) -ForegroundColor $(if ($v -eq 1) { 'Green' } else { 'Red' })
Write-Host ('休眠：{0}' -f $(if ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power').HibernateEnabled -eq 0) { '已關閉' } else { '仍開啟' })) -ForegroundColor Green
