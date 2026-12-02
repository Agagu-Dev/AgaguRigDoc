HWMonitor — 筆電溫度監看（2026-11-17 建立）
==================================================

【這是什麼】
Windows 排程「HWMonitor-Temps」以 SYSTEM 身分每分鐘執行一次 log-temps.ps1，
在背景記錄硬體狀態，用來判斷 SSD 是否常超過 80°C、需不需要加散熱片。
消耗：每分鐘約 2～5 秒的輕量程式，平時不佔記憶體，一個月約 3MB。

【記錄檔】
logs\temps-YYYY-MM.csv（每月一個檔）
欄位：Time, SSD_C, SSD_MaxC, CPU_Load, GPU_C, GPU_Load, GPU_W, AC, Battery, FreeRAM_MB, CPU_C
  - 用電池時 GPU 欄位會空白（刻意不喚醒獨顯）
  - CPU_C（2026-11-30 加入）：Windows 溫度區 \_TZ.THRM 的值，是主機板量的 CPU 附近溫度，
    不是晶片核心溫度；實測會隨負載升降（75→85°C）。加入前的舊記錄此欄為空。
  - SSD_MaxC 是 SSD 自己記錄的歷史最高溫（建立時已是 84°C）

【異常提醒】（2026-11-17 加入，alert-check.ps1，以你的帳號執行，不需管理員）
- 排程 HWMonitor-AlertCheck：每 15 分鐘檢查最近 15 分鐘，有異常就跳 Windows 通知
  （同一種問題 3 小時內不重複提醒；點通知可開啟 logs\alerts.log 看完整解決方案）
- 排程 HWMonitor-DailyReport：每天 22:00 統計當天，寫入 logs\daily-report.txt；
  有異常才跳通知，正常就安靜記錄
- 偵測項目與門檻（可在 alert-check.ps1 開頭修改）：
    SSD 持續 ≥80°C 警告、任一筆 ≥85°C 危險
    CPU 持續 ≥95°C（溫度區數值，接近降頻）
    GPU 持續 ≥87°C（降頻溫度）
    可用記憶體持續 <500MB
    溫度記錄超過 20 分鐘沒更新（監看停了）
- 測試通知：powershell -ExecutionPolicy Bypass -File C:\Users\Agagu\HWMonitor\alert-check.ps1 -Test
- 停用提醒（一般 PowerShell 即可）：
    Unregister-ScheduledTask -TaskName HWMonitor-AlertCheck,HWMonitor-DailyReport -Confirm:$false

【保持常開設定】（2026-11-27，為了讓 Discord／遠端一直在線）
- 插電時螢幕永不關閉（powercfg /change monitor-timeout-ac 0）；睡眠、休眠逾時都是「永不」
- ⚠ 不要把螢幕蓋上，也不要讓螢幕逾時熄掉（2026-12-01 實測）：
  兩者都會進入新式待命，CPU 效能被鎖在約 23%（正常 165～173%），顯卡也被壓在約 24W，
  整台變慢、遠端很卡；而且從遠端／滑鼠叫醒後 CPU 不一定恢復，實際打開螢幕才恢復。
  要長時間掛著：螢幕打開、永不關閉，亮度調到最低。
- 已停用排程 Arknights-Night-Sleep（明日方舟專案每晚 00:20 讓電腦睡眠的那個）
  恢復：Enable-ScheduledTask -TaskName Arknights-Night-Sleep
- keep-on-admin.ps1（系統管理員執行）：更新不自動重開、關閉休眠；檔案內有還原指令
- 睡眠時網路會斷（新式待命，斷網版本），Discord／遠端都會離線

【之後要做的事】
用 1～2 週（涵蓋遊戲、MuMu、AI 生成）後，跟 Claude 說：
  「幫我分析 C:\Users\Agagu\HWMonitor 的溫度記錄」

【停用 / 移除】（以系統管理員開 PowerShell）
  Unregister-ScheduledTask -TaskName HWMonitor-Temps -Confirm:$false
重新安裝：
  powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\Agagu\HWMonitor\install-task.ps1
注意：排程以 SYSTEM 建立，一般權限的 PowerShell 用 Get-ScheduledTask 會看不到，屬正常。
注意：.ps1 含中文，必須存成 UTF-8「含 BOM」，否則 Windows PowerShell 5.1 會讀錯而漏記欄位。

【Claude Code skill：rigdoc】（2026-12-01 加入）
原始檔在「分享版/files/claude-skill/rigdoc」（SKILL.md + summary.ps1），裝在 %USERPROFILE%\.claude\skills\rigdoc。
任何對話問到效能、變慢、溫度、過熱、記憶體不足、要不要加 RAM 等，Claude 會先跑 summary.ps1 讀記錄再回答。
summary.ps1 會自動找 RigDoc\logs 或 HWMonitor\logs，所以這台自用版也能用。
分享版安裝.bat 偵測到 %USERPROFILE%\.claude 會自動裝 skill，解除安裝會一起移除。
改了 skill 原始檔後，這台要手動同步：
  Copy-Item C:\Users\Agagu\HWMonitor\分享版\files\claude-skill\rigdoc\* $env:USERPROFILE\.claude\skills\rigdoc -Force

【在其他電腦使用】
分享版的產品名稱是「機醫 RigDoc」（2026-11-30 改名，避開 CPUID 的 HWMonitor 商標）：
裝在 %USERPROFILE%\RigDoc，排程叫 RigDoc-Temps / AlertCheck / DailyReport，桌面捷徑「機醫 RigDoc」。
這台筆電自用的根目錄版本仍沿用 HWMonitor-* 排程名稱，不受影響。

儲存庫：https://github.com/Agagu-Dev/AgaguRigDoc（公開）
⚠ 一定要用「分享版」資料夾。根目錄的腳本是寫死這台筆電路徑（C:\Users\Agagu）的版本。

● 有 Claude Code 的電腦 — 安裝時貼這段：
---------------------------------------------------------------
幫我安裝這個效能監控工具：https://github.com/Agagu-Dev/AgaguRigDoc

1. 用 git clone 下載到使用者資料夾底下的 AgaguRigDoc-src
2. 只用裡面「分享版」資料夾的版本（根目錄的腳本是寫死另一台電腦路徑的，不要用）
3. 先讀「分享版/說明.txt」和 files 裡的腳本，看懂再安裝
4. 安裝需要系統管理員權限，請叫我自己去點「分享版/安裝.bat」並按「是」，不要自己提權
5. 我安裝完後，幫我確認三個排程 RigDoc-Temps / AlertCheck / DailyReport 都存在、logs 資料夾有開始記錄
6. 跟我說這台電腦的顯卡溫度、SSD 溫度能不能讀到
---------------------------------------------------------------

● 用一陣子後想看分析 — 貼這段：
---------------------------------------------------------------
幫我分析 %USERPROFILE%\RigDoc\logs 裡的溫度和效能記錄（temps-*.csv、alerts.log、daily-report.txt），
告訴我 CPU／顯卡／SSD 溫度、記憶體有沒有異常，以及要怎麼改善。
---------------------------------------------------------------

● 沒有 Claude 的電腦（不用登入 GitHub）：
  1. 打開上面的網址 → 綠色「Code」→「Download ZIP」
  2. 解壓縮 → 進「分享版」→ 點兩下「安裝.bat」→ 按「是」
  3. 看到「安裝完成！」與測試通知即可；桌面會多一個「機醫 RigDoc」

● 注意：非 NVIDIA 顯卡讀不到顯卡溫度，屬正常；其他功能照常。

【當時的健檢結論（2026-11-17）】
機型：ASUS TUF Gaming A16 FA608PP / Ryzen 9 8940HX / RTX 5070 Laptop 8GB / WD SN5000S 512GB
- RAM：只有 1 條 16GB（Samsung M425R2GA3EB0-CWM, DDR5-5600），單通道且常滿載
  → 建議補同型號 16GB 成雙通道 32GB；若要玩 AI 影片則建議直接換 2×32GB = 64GB
- 電池：健康度約 98%，G-Helper 已設充電上限 80%
- SSD：磨耗 0%，目前約 44°C，歷史最高 84°C
- 顯卡：筆電無法升級；AI 影片 8GB VRAM 可用 ComfyUI + GGUF/FP8 量化模型 + offload
