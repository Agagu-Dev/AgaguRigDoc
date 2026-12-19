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
| SSD_C / SSD_MaxC | SSD 目前溫度／SSD 回報的 TemperatureMax（多半是內建警告溫度，不是歷史最高溫） |
| CPU_Load | CPU 負載 %（1.0.0 起改用原始計數器 1 秒差值，比舊版準） |
| CPU_Perf | CPU 效能 % = 實際速度 ÷ 基礎時脈（1.0.0 起才有）。正常約 100～175%，被限速常卡在 20～25% |
| TZ_Limit | 主機板降頻程度 %（1.0.0 起才有）。100＝沒限制，低於 100＝主機板正在因溫度壓低 CPU 速度 |
| CPU_C | CPU 溫度（Windows 溫度區，主機板量的 CPU 附近溫度，**不是核心溫度**，可能跟 HWiNFO 差幾度） |
| GPU_C / GPU_Load / GPU_W | 顯卡溫度、負載 %、功耗 W（NVIDIA）。非 NVIDIA 電腦：GPU_C 是晶片溫度、GPU_W 空白 |
| AC / Battery | 1＝插電、0＝用電池；電量 % |
| FreeRAM_MB | 可用記憶體 MB |
| GPU_State | 這一筆顯卡有沒有查（1.0.1 起）：`on`＝NVIDIA 醒著有查、`sleep`＝獨顯休眠沒查、`battery`＝用電池沒查、`igpu`＝沒有 NVIDIA。為了不把休眠的獨顯叫醒（會耗電），sleep／battery 時 GPU 三欄刻意留空 |
| Top_CPU / Top_RAM | 誰在吃效能（1.0.2 起）：那一分鐘最吃 CPU（佔整顆 CPU 的 %）、最吃記憶體（MB，工作集）的前三名，格式 `chrome:35\|Code:12`；同名程序合併。摘要「誰在吃效能」那段已整理好 |
| CPU_Fan / GPU_Fan | 風扇轉速 RPM（1.1.1 起，只有 ASUS 筆電）：ASUS WMI 要管理員才讀得到，所以由 SYSTEM 背景記錄寫；一般權限的對話**讀不到即時轉速，看記錄最後一筆**。0＝停轉（靜音模式常見）。空白＝不是 ASUS 或舊版。摘要「風扇 vs 溫度」那行：很燙時轉速低＝風扇沒認真轉（看 G-Helper 等工具的模式／風扇曲線）；很燙且轉很快＝散熱器不夠力（灰塵、散熱膏） |
| CPU_Core / CPU_TjDist | **精準溫度模組**（可選，`RigDoc\lhm` 存在才有）：CPU 核心真實溫度、離降頻點（TjMax）幾度。有值時以它判斷 CPU 過熱，CPU_C 只當參考；AMD 等讀不到 TjMax 時 CPU_TjDist 空白 |

**每小時所有程式統計**（1.0.3 起）：`logs\apps-YYYY-MM.csv`，一小時一支程式一行，欄位 `Hour,App,Seen,Logged,CpuAvg,CpuMax,RamAvgMB,RamMaxMB`（Seen＝這小時出現幾分鐘、Logged＝記了幾分鐘；CpuAvg 以 Logged 平均、RamAvgMB 以 Seen 平均＝開著時平均吃多少）。只留有份量的程式。不只前三名，長期看「哪支背景程式一直在吃」用這個；摘要「所有程式用量」那段已整理好。本小時還在累計的在 `logs\apps-hour.json`。

同資料夾還有：`alerts.log`（跳過的通知與完整解法）、`daily-report.txt`（定時報告，預設每天 22:00 統計前 24 小時；時間和次數在安裝資料夾的 `settings.txt`，一天兩份就各統計 12 小時，每份開頭標出統計的時段）。

## 3. 判讀重點

通知門檻**依機型自動決定**，這台實際用的數字和依據看摘要「門檻依機型」那行（來源 `logs\thresholds.json`、機型資料 `logs\machine-profile.json`）：
- CPU：主機板設定的降頻點（ACPI Passive），但不超過強制關機點減 10；沒有降頻點就用關機點減 10；都沒有用 95°C；最後限制在 85～100°C
- 顯卡：NVIDIA 用驅動回報的目標溫度；沒有就用降速溫度減 5；都沒有用 87°C。**內顯（Intel Arc／AMD）不另外判斷**：GPU_C 跟 CPU_C 是同一個溫度區，看 CPU 門檻
- SSD 持續 ≥80°C（任一筆 ≥85°C 算危險）、可用記憶體持續 <500 MB：各機型通用
- **被限速**（最直接的「電腦變慢」證據，溫度讀不準時以它為準）：插電，且「CPU 負載 ≥25% 但 CPU_Perf <50%」或「TZ_Limit <100」，累計 5 分鐘就通知。摘要「CPU 效能」那行有分鐘數和時刻
- 有精準溫度模組時：CPU 核心離 TjMax ≤5°C（讀不到 TjMax 時核心 ≥90°C）持續就通知，主機板溫度區不再重複報。模組狀態：`powershell -ExecutionPolicy Bypass -File $env:USERPROFILE\RigDoc\precise-temp.ps1 -Status`；沒裝不要主動幫使用者裝（要下載第三方檔案、裝核心驅動），只說明可以裝
- **找元凶**：使用者問「誰在吃效能／為什麼變慢／RAM 被誰吃掉」時，用摘要「誰在吃效能」那段（CPU 忙時、被限速時、RAM 最少時各是誰）具體點名程式，不要只說 RAM 高。注意 Top_RAM 是工作集加總，會比工作管理員多一點；`MsMpEng`＝Defender 掃描、`SearchIndexer`＝搜尋索引、`TiWorker`＝Windows Update，屬系統行為
- 想固定用自己的數字：安裝資料夾 `alert-check.ps1` 開頭的 `$OVERRIDE`

**SSD_MaxC 不是歷史最高溫**：Windows 的 TemperatureMax 在 NVMe 上多半是 SSD 內建的警告溫度，從第一筆起就固定不變。不要說 SSD「曾經到過」這個溫度。

容易誤判的地方：
- **空白欄位不是故障**：用電池時、或插電但獨顯在休眠時，刻意不讀 NVIDIA 顯卡，避免喚醒獨顯耗電（看 GPU_State 是 battery／sleep）；即時摘要說「獨顯休眠中」也是同一個原因；SSD_C 空白通常是讀取權限問題；CPU_C 空白代表這台電腦沒提供溫度區；2026-11-30 之前的舊記錄沒有 CPU_C
- **筆電 CPU 與顯卡共用散熱**：顯卡滿載時，CPU 負載低但 CPU_C 也很高是正常的，要一起看
- **記錄斷掉**：最後一筆超過 20 分鐘，先確認是不是剛開機或剛從睡眠醒來；不是的話才是排程停了，請使用者重新執行安裝.bat
- **CPU 效能 %**（摘要的即時快照）= 實際速度 ÷ 基礎時脈，跟工作管理員的「速度」同一個來源，加速時會超過 100%（正常負載下約 150～175%）
  - 只有「**CPU 在忙（負載 ≥25%）卻 <80%**」才算被限速；CPU 很閒時數字低是正常的省電降頻，不能當證據
  - 被限速時常見固定在約 20～25% 不動，負載再高也不會升上去。常見原因：CPU 過熱、顯卡長時間滿載搶走散熱和功耗額度、蓋上螢幕或螢幕逾時熄掉（新式待命）
  - 不要用「Processor Frequency」或 `Win32_Processor` 的時脈來判斷：前者是 Windows 要求的時脈、後者是固定的基礎時脈，被限速時仍會顯示 2 GHz 以上
  - 可以請使用者打開「工作管理員 → 效能 → CPU」看「速度」互相對照：被限速時會只有 0.5 GHz 左右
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

- 歷史圖表：桌面「機醫 RigDoc」網頁的「歷史」分頁（`report.ps1 -NoOpen` 只產生 `logs\report.html`，直接打開檔案只有歷史）；使用者想「看圖」「看趨勢」「哪些程式最吃」時建議這個（有溫度、CPU、顯卡、記憶體圖，以及應用程式地圖、排行榜、時段熱圖、出事時誰在場、記憶體用量變化）
- 語言：介面跟著 Windows 顯示語言（中文／英文），安裝資料夾放 `lang.txt`（zh 或 en）可固定；本摘要固定中文，回答時用使用者的語言
- 版本：安裝資料夾的 `VERSION`（摘要開頭會印）；每天第一次背景檢查時會查 GitHub 有沒有新版並通知，更新方式是重新下載 ZIP、再點一次「安裝.bat」，記錄會保留
- 記錄只保留 6 個月（`alert-check.ps1` 的 `$KEEP_MONTHS`）

- 即時狀態：桌面「機醫 RigDoc」（`%USERPROFILE%\RigDoc\web.ps1`）打開網頁的「現在」分頁，每 2 秒更新，有白話診斷、溫度和程式用量跟平常比；1.0.6 以前的即時小黑窗 `live-view.ps1` 已併入
- 多台設備（1.1.0 起，可選）：網頁「設備」分頁建立／加入群組後，別台的資料解密存在 `logs\peers\<設備id>.json`（格式 `{v,id,name,updated,data}`，`data` 跟歷史分頁同格式：`meta`、`d` 每分鐘欄位、`apps` 每小時統計）。使用者問「另一台電腦怎樣」「兩台比較」時可以讀這些檔；資料每天才更新一次，回答時說明「資料到 updated」
- 測試通知：`%USERPROFILE%\RigDoc\alert-check.ps1 -Test`
- 解除安裝：`%USERPROFILE%\RigDoc` 底下的 `uninstall.ps1`，或安裝包裡的「解除安裝.bat」
