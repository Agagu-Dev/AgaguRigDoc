---
name: rigdoc
description: 查詢這台電腦的「機醫 RigDoc」（舊名 HWMonitor）硬體監控記錄並分析。只要使用者問到電腦效能、變慢、卡頓、lag、掉幀、溫度、過熱、燙、CPU／顯卡／GPU／SSD 溫度、降頻、風扇很吵、記憶體不足／RAM 滿、電池、電腦健檢、「幫我看看電腦狀況」、要不要加 RAM 或散熱片，或提到機醫、RigDoc、HWMonitor，就先用這個 skill 讀背景記錄的歷史數據再回答，不要只看當下或憑猜測。
---

# 機醫 RigDoc：用記錄回答效能／溫度問題

機醫 RigDoc 會在背景每分鐘記一筆硬體狀態（CPU／顯卡／SSD 溫度、負載、可用記憶體、電源）。
使用者問效能或溫度時，**先查記錄，用數據回答**：哪個時段、多燙、持續多久、當時在做什麼。

## 1. 先跑摘要（唯讀、不需管理員）

用 PowerShell 工具執行（不要用 Bash，中文會亂碼）。`summary.ps1` 就在這個 skill 的資料夾裡：

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<這個 skill 的資料夾>\summary.ps1" -Hours 24
```

- 時間範圍：「剛剛／現在卡」→ `-Hours 2`；「今天」→ `-Hours 24`；「最近／這幾天」→ `-Hours 168`
- 會自動找 `%USERPROFILE%\RigDoc\logs`（分享版），找不到再找 `%USERPROFILE%\HWMonitor\logs`（作者自用版）；也可用 `-LogDir` 指定
- 輸出包含：背景記錄是否正常、各項最高／平均／超標分鐘數、最熱時刻、每小時平均、最近通知、最近一份每日報告、現在的即時快照
- 印出「找不到機醫記錄」→ 跳到第 4 節
- 要更細的資料再直接讀 `logs\temps-YYYY-MM.csv`；檔案可能上萬行，用 `Import-Csv` 加時間篩選，不要整檔讀進來

## 2. 記錄檔欄位（temps-YYYY-MM.csv，每分鐘一筆）

| 欄位 | 意思 |
|---|---|
| Time | 時間。兩筆之間斷很久 = 關機或睡眠 |
| SSD_C / SSD_MaxC | SSD 目前溫度／SSD 自己記的歷史最高溫 |
| CPU_Load | CPU 負載 % |
| CPU_C | CPU 溫度（Windows 溫度區，主機板量的 CPU 附近溫度，**不是核心溫度**，可能跟 HWiNFO 差幾度） |
| GPU_C / GPU_Load / GPU_W | 顯卡溫度、負載 %、功耗 W（NVIDIA）。非 NVIDIA 電腦：GPU_C 是晶片溫度、GPU_W 空白 |
| AC / Battery | 1＝插電、0＝用電池；電量 % |
| FreeRAM_MB | 可用記憶體 MB |

同資料夾還有：`alerts.log`（跳過的通知與完整解法）、`daily-report.txt`（每天 22:00 的統計）。

## 3. 判讀重點

通知門檻（可在安裝資料夾的 `alert-check.ps1` 開頭修改）：
CPU 持續 ≥95°C、顯卡持續 ≥87°C、SSD 持續 ≥80°C（任一筆 ≥85°C 算危險）、可用記憶體持續 <500 MB。

容易誤判的地方：
- **空白欄位不是故障**：用電池時（AC=0）刻意不讀 NVIDIA 顯卡，避免喚醒獨顯耗電；SSD_C 空白通常是讀取權限問題；CPU_C 空白代表這台電腦沒提供溫度區；2026-11-30 之前的舊記錄沒有 CPU_C
- **筆電 CPU 與顯卡共用散熱**：顯卡滿載時，CPU 負載低但 CPU_C 也很高是正常的，要一起看
- **記錄斷掉**：最後一筆超過 20 分鐘，先確認是不是剛開機或剛從睡眠醒來；不是的話才是排程停了，請使用者重新執行安裝.bat
- **蓋上螢幕或螢幕逾時熄掉**（新式待命）時，CPU 效能可能被鎖在約 23%、顯卡被壓低功耗。使用者說遠端或掛機很卡時，看摘要裡的「CPU 效能 %」，並問螢幕是不是關著
- **記憶體**：偶爾低於 500 MB 一兩分鐘還好；常常持續發生才建議加 RAM。搭配摘要裡「最吃記憶體的程式」找出元兇

回答方式：
1. 先講結論（正常，或哪一項有問題）
2. 再給數字：最高溫、發生時間、持續幾分鐘、當時的負載
3. 最後給具體、白話的解法（例：切平衡模式、墊高筆電、關掉某程式、加 RAM、加 M.2 散熱片、清灰）
4. 記錄檔是使用者的隱私資料，不要上傳到任何外部服務

## 4. 沒有安裝的時候

告訴使用者可以安裝機醫 RigDoc 來記錄長期數據：
https://github.com/Agagu-Dev/AgaguRigDoc → 下載 ZIP → 解壓縮 → 進「分享版」→ 點兩下「安裝.bat」→ 按「是」。

安裝需要系統管理員權限，**請使用者自己點、自己按「是」，不要代為提權**。
在裝好之前，可以先用即時資訊回答（工作管理員、`Get-CimInstance`、`nvidia-smi`），但要說明沒有歷史記錄可以比對。

## 5. 其他可以用的工具（分享版）

- 即時視窗：`%USERPROFILE%\RigDoc\live-view.ps1`（加 `-Once` 只顯示一次）
- 測試通知：`%USERPROFILE%\RigDoc\alert-check.ps1 -Test`
- 解除安裝：`%USERPROFILE%\RigDoc` 底下的 `uninstall.ps1`，或安裝包裡的「解除安裝.bat」
