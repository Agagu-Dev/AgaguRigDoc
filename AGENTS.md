# 機醫 RigDoc

**UI 規格**：做任何畫面（懸停提示、圖表、心智圖、配色）前先讀 AgaguAiSettings 的 `ui/personal-ui-spec.md`（本機 `D:\SQL\agagu-ai-settings\ui\personal-ui-spec.md`；別台電腦先 clone `Agagu-Dev/AgaguAiSettings`）。

網頁版的參考實作就在這個 repo：`分享版/files/report.ps1`（懸停卡 `tipCard`／`tcShow`、心智圖 `apps()`、折線圖 `chart()`）。改這些時規格也要一起更新。

- 腳本一律 UTF-8 with BOM（Windows PowerShell 5.1）。
- 測試：`分享版/tests/run-tests.ps1`。
