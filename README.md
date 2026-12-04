# 機醫 RigDoc

**幫你的 Windows 電腦「看診」**：背景記錄溫度與效能，出問題時用白話告訴你原因、是哪個程式造成的、該怎麼解決。

免費、開源（MIT），資料預設只存在你的電腦上（多台設備互看要自己開啟，而且加密）。支援 Windows 10／11，介面中英文自動切換。

[English](#english)

## 功能

| 功能 | 說明 |
|---|---|
| 🔔 異常通知 | CPU／顯卡／SSD 過熱、CPU 被限速、記憶體快用完時跳 Windows 通知，附解決方法 |
| 🐢 限速偵測 | 不靠溫度猜，直接看「CPU 在忙卻跑不快」，溫度讀不準的電腦也抓得到 |
| 🔍 誰在吃效能 | 每分鐘記下最吃 CPU、最吃記憶體的前三名程式，通知直接點名「當時最吃 CPU：chrome 35%」 |
| 📈 歷史圖表 | 24 小時／7 天／30 天的溫度、負載、顯卡、記憶體圖表，滑鼠移上去看那一分鐘是誰在吃 |
| 🗺️ 應用程式地圖 | 每小時統計所有程式用量：類別方塊圖、排行榜、時段熱圖、出事時誰在場、記憶體用量變化 |
| 🖥️ 現在（即時） | 網頁「現在」分頁每 2 秒更新：白話診斷、溫度跟這台電腦平常比、限速、最近 10 分鐘小圖、最吃資源的程式跟它平常比 |
| 🔗 多台設備（可選） | 一台建立群組拿到配對碼，另一台輸入就能互看歷史、並排比較；先用配對碼加密再上傳，每天一次，預設不開 |
| 🎯 依機型判斷 | 警戒線依這台電腦自己回報的降頻溫度自動決定，不用一套數字套所有電腦 |
| 🌡️ 精準溫度（可選） | 加裝後讀 CPU 核心真實溫度（LibreHardwareMonitor＋PawnIO 驅動），預設不裝 |
| 🔋 省電 | 用電池或獨顯休眠時不去喚醒 NVIDIA 顯卡 |
| 🤖 Claude Code | 自動安裝 skill，問 Claude「電腦怎麼變慢」時它會先查記錄再回答 |

## 安裝

1. 按右上角綠色 **Code** → **Download ZIP**，解壓縮
2. 進入 `分享版` 資料夾，點兩下 **`安裝.bat`**（英文：`Install.bat`）
   - 出現「Windows 已保護您的電腦」→「其他資訊」→「仍要執行」
   - 出現「是否允許此 App 變更裝置」→「是」
3. 看到「安裝完成！」和右下角的測試通知就好了

桌面會多出「機醫 RigDoc」捷徑：用瀏覽器打開，分「現在」「歷史」「設備」三個分頁。完整說明見 [`分享版/說明.txt`](分享版/說明.txt)。

### 有 Claude Code 的話

把這段貼給 Claude Code：

```text
幫我安裝「機醫 RigDoc」電腦健康監控（開源，MIT）：https://github.com/Agagu-Dev/AgaguRigDoc

1. 下載 https://github.com/Agagu-Dev/AgaguRigDoc/archive/refs/heads/main.zip，解壓到「下載」資料夾
2. 安裝前先看過「分享版\files」裡的 .ps1，用幾句話告訴我它會做什麼：建哪些排程、存哪些資料、會不會連網
3. 確認沒問題後，用檔案總管打開「分享版」資料夾，讓我自己點兩下「安裝.bat」
   （它會跳系統管理員確認，最後還會問要不要裝精準溫度模組，你不要替我執行）
4. 我裝完後，用 rigdoc skill 幫我看一次電腦狀況
```

## 隱私

- 所有記錄預設只存在 `使用者資料夾\RigDoc\logs`，不上傳任何地方
- 預設的連網只有：每天讀一次 GitHub 上的版本號檔，有新版只提醒、不自動下載
- 多台設備（選用）：只有在網頁「設備」分頁建立或加入群組後，才會把最近 30 天記錄用配對碼加密（AES-256＋HMAC）後放到中繼（Cloudflare），中繼沒有配對碼、看不到內容；離開群組或解除安裝會刪掉中繼上的資料
- 記錄內容：溫度、負載、可用記憶體、電源狀態、硬體型號、每分鐘前三名與每小時各程式用量的**程式名稱**；不記視窗標題、檔案、網址或帳號

## 解除安裝

點兩下 `分享版\解除安裝.bat`（`Uninstall.bat`）→「是」。記錄檔會保留，不要的話刪掉 `RigDoc` 資料夾即可。

---

## English

**A health check for your Windows PC**: RigDoc logs temperatures and performance in the background and tells you, in plain words, what is wrong, which program caused it and how to fix it.

Free and open source (MIT). Your data stays on your PC by default (sharing between your own PCs is opt-in and encrypted). Windows 10/11; the interface follows your Windows language (Chinese or English).

### Features

- **Notifications** for CPU / GPU / SSD overheating, CPU throttling and low memory, with fixes
- **Throttling detection** based on "busy but slow", so it works even where temperature readings are unreliable
- **Who is using it**: the top 3 CPU and memory users are logged every minute and named in notifications
- **History charts** (24 h / 7 days / 30 days) with the top programs at each minute on hover
- **Program map**: hourly usage of all programs as a category treemap, rankings, hour-of-day heatmap, who was running during incidents, and memory growth
- **"Now" tab** in the same page, updated every 2 seconds: a plain-words check-up, temperatures and programs compared with what is usual for this PC, throttling, and the last 10 minutes
- **Your other PCs (optional)**: create a group on one PC, enter its code on another, and they can see each other's history and compare side by side; end-to-end encrypted with the code, uploaded once a day, off by default
- **Per-machine limits** taken from the throttling temperatures your PC reports
- **Optional precise CPU core temperature** (LibreHardwareMonitor + PawnIO driver), off by default
- **Power friendly**: never wakes a sleeping NVIDIA GPU or reads it on battery
- **Claude Code skill**: ask Claude "why is my PC slow" and it checks the records first

### Install

1. Click **Code** → **Download ZIP** and extract it
2. Open the `分享版` folder and double-click **`Install.bat`**
3. Wait for "Setup complete!" and a test notification

See [`分享版/README-en.txt`](分享版/README-en.txt) for the full guide, privacy notes and uninstall steps.

## License

[MIT](LICENSE)
