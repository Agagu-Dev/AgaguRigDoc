# 以系統管理員執行：測試一次記錄並建立每分鐘執行的排程「HWMonitor-Temps」
$script = Join-Path $PSScriptRoot 'log-temps.ps1'
$report = Join-Path $PSScriptRoot 'install-result.txt'

$t = Measure-Command { & powershell -NoProfile -ExecutionPolicy Bypass -File $script }
"TestRunSeconds=$([math]::Round($t.TotalSeconds,2))" | Out-File $report -Encoding utf8

$action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
$trigger   = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'HWMonitor-Temps' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description '每分鐘記錄 SSD/GPU 溫度到 C:\Users\Agagu\HWMonitor\logs' -Force | Out-Null
"TaskState=$((Get-ScheduledTask -TaskName 'HWMonitor-Temps').State)" | Out-File $report -Append -Encoding utf8
