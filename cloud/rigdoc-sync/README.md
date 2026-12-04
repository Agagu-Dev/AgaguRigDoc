# rigdoc-sync：機醫 RigDoc 多台設備同步中繼

Cloudflare Worker＋KV。只存**已加密**的資料（金鑰由配對碼在使用者電腦上算出，不會送到這裡），所以中繼看不懂內容。
加密、配對碼、上傳下載的實作在 `分享版/files/sync.ps1`；網址格式見 `src/index.js` 開頭。

## 免費額度夠不夠

Workers 免費版每天 10 萬次請求、KV 每天 10 萬次讀取／1000 次寫入、1 GB 儲存。
每台每天上傳 1～2 次（每次寫 2 筆：資料＋群組索引）、開網頁看設備時讀幾次，一台 30 天資料加密後約 30～150 KB；兩百多台都還在免費額度內。

## 為什麼有群組索引 `i/<群組>`

KV 的 list 是最終一致：剛寫的資料要 30～60 秒才列得到（2026-12-04 實測 29 秒）。只靠 list 的話，A 剛按「建立」、B 馬上輸入代碼會說找不到群組。
所以上傳／刪除時順便更新索引（單一 key 在同一個機房寫完就讀得到），列出時索引和 list 合併：兩台同時上傳讓索引漏掉一台時，list 追上後會補回。

## 目前部署

`https://rigdoc-sync.agagu.workers.dev`（作者的 Cloudflare 帳號，KV 命名空間 RIGDOC）。

## 第一次部署

需要 Node.js（`node --version` 有版本就好）。在這個資料夾：

```powershell
npm install
npx wrangler login                          # 開瀏覽器登入 Cloudflare 並授權（要自己按）
npx wrangler kv namespace create RIGDOC     # 會印出 id，貼到 wrangler.toml 的 id = "..."
npx wrangler deploy                         # 印出網址，例 https://rigdoc-sync.<你的子網域>.workers.dev
```

把印出的網址填進 `分享版/files/sync.ps1` 的 `$script:SyncDefaultUrl`。

## 之後改程式

```powershell
node test.mjs          # 單元測試（記憶體假 KV，不用連 Cloudflare）
npx wrangler deploy
```

## 自己架

別人想用自己的中繼：照上面部署，再在 RigDoc 安裝資料夾放 `sync-url.txt`，內容一行寫網址。
