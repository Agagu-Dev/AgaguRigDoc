# 機醫 RigDoc 網頁：把最近 30 天的記錄做成一個本機網頁（logs\report.html），分「現在」「歷史」兩個分頁。
# 平常由 web.ps1（桌面捷徑）呼叫並經本機伺服器提供，「現在」分頁才有即時資料；直接打開這個檔只有「歷史」。
# 網頁不連外網、不載入任何外部檔案，資料只在這台電腦上。不需要系統管理員。
#   -Days   ：要放幾天的資料（預設 30）
#   -NoOpen ：只產生檔案，不打開瀏覽器
param([int]$Days = 30, [switch]$NoOpen)
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'lang.ps1')
$logDir = Join-Path $PSScriptRoot 'logs'
$out    = Join-Path $logDir 'report.html'
$ver    = "$(Get-Content (Join-Path $PSScriptRoot 'VERSION') -TotalCount 1 -Encoding UTF8)".Trim()

function Num($v) { if ("$v" -match '^\s*-?[\d.]+\s*$') { [double]$v } else { $null } }
$since = (Get-Date).AddDays(-$Days)
$rows = @(Get-ChildItem $logDir -Filter 'temps-*.csv' | Sort-Object Name |
          Where-Object { $_.Name -ge ('temps-{0:yyyy-MM}.csv' -f $since) } |
          ForEach-Object { Import-Csv $_.FullName } |
          Where-Object { $_.Time -and [datetime]$_.Time -ge $since })

# 欄式資料（每欄一個陣列），空值用 null；時間用「當地時間當成 UTC」的秒數，網頁端用 UTC 顯示就是當地時間。
# 30 天約 4 萬筆 × 10 欄，ConvertTo-Json 在 PowerShell 5.1 會很慢，所以自己組 JSON
$cols = 'CPU_C', 'GPU_C', 'SSD_C', 'CPU_Load', 'GPU_Load', 'GPU_W', 'CPU_Perf', 'TZ_Limit', 'FreeRAM_MB', 'AC', 'CPU_Core'
$epoch = [datetime]'1970-01-01'
$ts = foreach ($r in $rows) { [long](([datetime]$r.Time) - $epoch).TotalSeconds }
$parts = @('"t":[' + (@($ts) -join ',') + ']')
foreach ($c in $cols) {
    $vals = foreach ($r in $rows) { $v = $r.$c; if ($v -match '^-?\d+(\.\d+)?$') { $v } else { 'null' } }
    $parts += '"' + $c + '":[' + (@($vals) -join ',') + ']'
}
# 誰在吃效能（文字欄）：'chrome:35|Code:12'；記錄器已去掉引號、反斜線、角括號，這裡再保險過濾一次
foreach ($c in 'Top_CPU', 'Top_RAM') {
    $vals = foreach ($r in $rows) { $v = "$($r.$c)" -replace '[^\w .\-+()\[\]#&|:]', ''; if ($v) { '"' + $v + '"' } else { 'null' } }
    $parts += '"' + $c + '":[' + (@($vals) -join ',') + ']'
}
$dataJson = '{' + ($parts -join ',') + '}'

# 每小時所有程式統計（apps-YYYY-MM.csv，1.0.3 起）：程式名稱另存一份清單，每列只放編號，檔案比較小
$appRows = @(Get-ChildItem $logDir -Filter 'apps-*.csv' | Sort-Object Name |
             Where-Object { $_.Name -ge ('apps-{0:yyyy-MM}.csv' -f $since) } |
             ForEach-Object { Import-Csv $_.FullName } |
             Where-Object { $_.Hour -and [datetime]$_.Hour -ge $since.AddHours(-1) })
$nameIdx = @{}; $names = New-Object Collections.Generic.List[string]
$ah = foreach ($r in $appRows) { [long](([datetime]$r.Hour) - $epoch).TotalSeconds }
$aa = foreach ($r in $appRows) {
    $n = "$($r.App)" -replace '[^\w .\-+()\[\]#&]', ''
    if (-not $nameIdx.ContainsKey($n)) { $nameIdx[$n] = $names.Count; $names.Add($n) }
    $nameIdx[$n]
}
$num = { param($col) foreach ($r in $appRows) { $v = $r.$col; if ($v -match '^-?\d+(\.\d+)?$') { $v } else { '0' } } }
$appsJson = '{"names":[' + ((@($names) | ForEach-Object { '"' + $_ + '"' }) -join ',') + '],' +
            '"h":[' + (@($ah) -join ',') + '],"a":[' + (@($aa) -join ',') + '],' +
            '"s":[' + (@(& $num 'Seen') -join ',') + '],"l":[' + (@(& $num 'Logged') -join ',') + '],' +
            '"c":[' + (@(& $num 'CpuAvg') -join ',') + '],"m":[' + (@(& $num 'CpuMax') -join ',') + '],' +
            '"r":[' + (@(& $num 'RamAvgMB') -join ',') + '],"x":[' + (@(& $num 'RamMaxMB') -join ',') + ']}'
$thrFile = Join-Path $logDir 'thresholds.json'
$thr = if (Test-Path $thrFile) { Get-Content $thrFile -Raw -Encoding UTF8 | ConvertFrom-Json }
$meta = [ordered]@{
    lang = $script:RigLang; version = $ver; generated = (Get-Date).ToString('yyyy-MM-dd HH:mm'); days = $Days
    nowLocal = [long]((Get-Date) - [datetime]'1970-01-01').TotalSeconds
    model = $thr.Model
    cpuWarn = if ($thr.CPU_WARN) { $thr.CPU_WARN } else { 95 }
    gpuWarn = if ($thr -and -not $thr.GPU_CHECK) { $null } elseif ($thr.GPU_WARN) { $thr.GPU_WARN } else { 87 }
    ssdWarn = if ($thr.SSD_WARN) { $thr.SSD_WARN } else { 80 }
    ramLow  = if ($thr.RAM_LOW) { $thr.RAM_LOW } else { 500 }
    throttlePerf = if ($thr.THROTTLE_PERF) { $thr.THROTTLE_PERF } else { 50 }
    totalRamMB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1MB)
}
$json = '{"meta":' + (($meta | ConvertTo-Json -Compress) -replace '</', '<\/') + ',"d":' + $dataJson + ',"apps":' + $appsJson + '}'

$html = @'
<!doctype html>
<html lang="__LANG__">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>__TITLE__</title>
<style>
:root { --bg:#f7f7f5; --card:#fff; --fg:#1d1d1f; --muted:#6b6b70; --grid:#e6e6e3; --line:#d0d0cc;
        --cpu:#d9480f; --gpu:#7048e8; --ssd:#1c7ed6; --load:#0ca678; --perf:#e67700; --ram:#1971c2; --bad:#e03131; }
@media (prefers-color-scheme: dark) {
  :root { --bg:#141416; --card:#1e1e21; --fg:#ececef; --muted:#9a9aa2; --grid:#2c2c31; --line:#3a3a40;
          --cpu:#ff8a4c; --gpu:#a78bfa; --ssd:#4dabf7; --load:#38d9a9; --perf:#ffc078; --ram:#74c0fc; --bad:#ff6b6b; }
}
* { box-sizing:border-box; }
body { margin:0; background:var(--bg); color:var(--fg); font:15px/1.5 "Segoe UI","Microsoft JhengHei",system-ui,sans-serif; }
main { max-width:1100px; margin:0 auto; padding:20px 16px 40px; }
h1 { font-size:22px; margin:0 0 4px; }
.sub { color:var(--muted); font-size:13px; margin-bottom:16px; }
.bar { display:flex; gap:8px; flex-wrap:wrap; margin-bottom:16px; }
.bar button { border:1px solid var(--line); background:var(--card); color:var(--fg); border-radius:8px; padding:6px 14px; font:inherit; cursor:pointer; }
.bar button.on { background:var(--fg); color:var(--bg); border-color:var(--fg); }
.tiles { display:grid; grid-template-columns:repeat(auto-fit,minmax(170px,1fr)); gap:10px; margin-bottom:16px; }
.tile { background:var(--card); border:1px solid var(--grid); border-radius:10px; padding:10px 14px; }
.tile .k { color:var(--muted); font-size:12px; }
.tile .v { font-size:22px; font-weight:600; }
.tile .v.bad { color:var(--bad); }
.card { background:var(--card); border:1px solid var(--grid); border-radius:12px; padding:14px 14px 8px; margin-bottom:14px; }
.card h2 { font-size:15px; margin:0 0 2px; }
.card .note { color:var(--muted); font-size:12px; margin-bottom:6px; }
.legend { display:flex; gap:14px; flex-wrap:wrap; font-size:12px; color:var(--muted); margin-bottom:4px; }
.legend i { display:inline-block; width:10px; height:3px; border-radius:2px; margin-right:5px; vertical-align:middle; }
.wrap { position:relative; }
canvas { width:100%; height:200px; display:block; }
/* 懸停卡：照 web-shared DetailTooltipCard（AMNL-463 統一懸停格式）的樣式：圓角卡片、細框、陰影、12px，
   不放大標題，直接「欄名／內容」兩欄，所有段落共用同一組欄寬（subgrid）讓值上下對齊 */
.tc { position:fixed; left:0; top:0; z-index:50; width:max-content; max-width:min(28rem, calc(100vw - 2rem)); max-height:min(32rem, calc(100vh - 2rem));
      overflow:hidden auto; background:var(--card); color:var(--fg); border:1px solid var(--line); border-radius:12px; padding:4px 12px;
      box-shadow:0 20px 25px -5px rgba(0,0,0,.1), 0 8px 10px -6px rgba(0,0,0,.1); font-size:12px; line-height:20px;
      pointer-events:none; visibility:hidden; opacity:0; transform:scale(.95); transition:opacity .15s, transform .15s, visibility .15s; }
.tc.on { visibility:visible; opacity:1; transform:none; }
.tc .c { max-width:24rem; padding:6px 0; color:var(--fg); opacity:.9; overflow-wrap:anywhere; white-space:pre-line; }
.tc .w { padding:10px 0; border-bottom:1px solid var(--grid); color:#b45309; }
.tc .g { display:grid; grid-template-columns:max-content minmax(0,1fr); column-gap:20px; }
.tc .s { grid-column:span 2; display:grid; grid-template-columns:subgrid; padding:6px 0; border-bottom:1px solid var(--grid); }
.tc .s:last-child { border-bottom:0; }
.tc .s b { font-weight:600; }
.tc .s ul { margin:0; padding:0; list-style:none; min-width:0; }
.tc .s li { overflow-wrap:anywhere; opacity:.9; }
.tc .s li + li { margin-top:4px; }
.tc .s .e { color:var(--muted); }
@media (prefers-color-scheme: dark) { .tc { box-shadow:0 20px 25px -5px rgba(0,0,0,.45), 0 8px 10px -6px rgba(0,0,0,.4); } .tc .w { color:#fbbf24; } }
.empty { color:var(--muted); padding:40px 0; text-align:center; }
footer { color:var(--muted); font-size:12px; margin-top:20px; }
/* 應用程式區：類別色（深淺模式都看得清楚的中等彩度） */
:root { --k0:#4c6ef5; --k1:#12b886; --k2:#f59f00; --k3:#e64980; --k4:#7950f2; --k5:#fa5252; --k6:#868e96; --k7:#15aabf; }
h2.sec { font-size:17px; margin:26px 0 10px; }
.src { color:var(--muted); font-size:12px; margin:-6px 0 10px; }
.seg { display:inline-flex; border:1px solid var(--line); border-radius:8px; overflow:hidden; margin-bottom:8px; }
.seg button { border:0; background:var(--card); color:var(--fg); padding:4px 12px; font:inherit; font-size:13px; cursor:pointer; }
.seg button.on { background:var(--fg); color:var(--bg); }
.mm { overflow-x:auto; }
.mm svg { display:block; font-family:inherit; }
.mm .mm-root { fill:var(--fg); }
.mm .mm-rt { fill:var(--bg); font-size:13px; font-weight:600; }
.mm .mm-rv { fill:var(--bg); font-size:12px; opacity:.8; }
.mm .mm-cat { fill:#fff; font-size:13px; font-weight:600; }
.mm .mm-app { fill:var(--fg); font-size:13px; }
.mm .mm-more { fill:var(--muted); font-size:13px; font-style:italic; }
.mm .mm-val { fill:var(--muted); font-size:12px; font-variant-numeric:tabular-nums; }
.mm g:hover text { font-weight:600; }.cols2 { display:grid; grid-template-columns:repeat(auto-fit,minmax(300px,1fr)); gap:14px; }
.rank { display:grid; grid-template-columns:minmax(80px,30%) 1fr auto; gap:4px 8px; align-items:center; font-size:13px; }
.rank .n { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.rank .b { height:10px; border-radius:5px; background:var(--grid); overflow:hidden; }
.rank .b i { display:block; height:100%; border-radius:5px; }
.rank .v { color:var(--muted); font-variant-numeric:tabular-nums; text-align:right; }
.heat { overflow-x:auto; }
.heat table { border-collapse:separate; border-spacing:2px; font-size:11px; }
.heat td { width:22px; height:20px; text-align:center; border-radius:3px; color:var(--fg); }
.heat td.n { width:auto; text-align:right; padding-right:6px; white-space:nowrap; font-size:12px; }
.heat th { font-weight:normal; color:var(--muted); font-size:10px; }
.inc h3 { font-size:13px; margin:8px 0 4px; }
.inc .none { color:var(--muted); font-size:13px; }
/* 頂部分頁：現在／歷史（分段按鈕） */
.tabs { display:inline-flex; border:1px solid var(--line); border-radius:10px; overflow:hidden; margin-bottom:18px; }
.tabs button { border:0; background:var(--card); color:var(--fg); padding:7px 22px; font:inherit; cursor:pointer; }
.tabs button + button { border-left:1px solid var(--line); }
.tabs button.on { background:var(--fg); color:var(--bg); }
/* 「現在」分頁 */
:root { --ok:#2b8a3e; --warn:#b45309; }
@media (prefers-color-scheme: dark) { :root { --ok:#69db7c; --warn:#fbbf24; } }
.diag { background:var(--card); border:1px solid var(--grid); border-left:4px solid var(--ok); border-radius:12px; padding:10px 14px; margin-bottom:14px; }
.diag.warn { border-left-color:var(--warn); } .diag.bad { border-left-color:var(--bad); }
.diag h2 { font-size:16px; margin:0 0 2px; }
.diag ul { margin:4px 0 0; padding-left:18px; font-size:14px; }
.diag li + li { margin-top:2px; }
.diag .t { color:var(--muted); font-size:12px; }
.ntile { background:var(--card); border:1px solid var(--grid); border-radius:10px; padding:10px 14px; outline:none; }
.ntile:focus-visible { border-color:var(--fg); }
.ntile .k { color:var(--muted); font-size:12px; }
.ntile .v { font-size:24px; font-weight:600; font-variant-numeric:tabular-nums; }
.ntile .v small { font-size:13px; font-weight:400; color:var(--muted); margin-left:4px; }
.ntile .d { color:var(--muted); font-size:12px; min-height:18px; }
.ntile.warn .v { color:var(--warn); } .ntile.bad .v { color:var(--bad); } .ntile.off .v { color:var(--muted); font-size:18px; }
.rank .u { color:var(--muted); font-size:12px; font-variant-numeric:tabular-nums; text-align:right; white-space:nowrap; }
.rank.r4 { grid-template-columns:minmax(80px,30%) 1fr auto auto; }
.rank .v.hi { color:var(--warn); font-weight:600; }
.stopped { background:var(--card); border:1px solid var(--bad); border-radius:12px; padding:10px 14px; margin-bottom:14px; }
</style>
</head>
<body>
<main>
  <h1 id="h1"></h1>
  <div class="sub" id="sub"></div>
  <div class="tabs" id="tabs" role="tablist"></div>
  <section id="pg-now" hidden></section>
  <section id="pg-hist" hidden>
    <div class="bar" id="ranges"></div>
    <div class="tiles" id="tiles"></div>
    <div id="charts"></div>
  </section>
  <footer id="foot"></footer>
</main>
<script>
const RAW = __DATA__;
const M = RAW.meta, D = RAW.d;
const zh = M.lang === 'zh';
const T = (a, b) => zh ? a : b;
const css = n => getComputedStyle(document.documentElement).getPropertyValue(n).trim();
// 時間是「當地時間當成 UTC」的秒數，所以一律用 UTC 顯示，就是記錄當下的牆上時間
const fmtTime = s => { const d = new Date(s * 1000); return d.toLocaleString(zh ? 'zh-TW' : 'en-US', { timeZone:'UTC', month:'2-digit', day:'2-digit', hour:'2-digit', minute:'2-digit', hour12:false }); };
const NOW = M.nowLocal;
const GAP = 20 * 60;  // 兩筆相隔超過 20 分鐘＝關機或睡眠，線要斷開

// ===== 懸停卡（同 web-shared DetailTooltipCard 的用法）=====
// 資料格式：{ content: '單純文字' } 或 { sections: [{ label, values: [..], emptyText }], warning: '黃色提醒' }
// 一律用這個，不用 HTML／SVG 原生 title。整頁共用一張卡，滑鼠停 150ms 才出現，預設在元素上方、靠左對齊。
const TC = document.createElement('div'); TC.className = 'tc'; TC.setAttribute('role', 'tooltip'); document.body.appendChild(TC);
function tcFill(d) {
  TC.textContent = '';
  if (d.warning) { const w = document.createElement('p'); w.className = 'w'; w.style.margin = 0; w.textContent = d.warning; TC.appendChild(w); }
  if (d.content) { const c = document.createElement('div'); c.className = 'c'; c.textContent = d.content; TC.appendChild(c); }
  if (d.sections && d.sections.length) {
    const g = document.createElement('div'); g.className = 'g';
    d.sections.forEach(s => {
      const sec = document.createElement('section'); sec.className = 's';
      const b = document.createElement('b'); b.textContent = s.label; sec.appendChild(b);
      const vals = (s.values || []).filter(v => v !== null && v !== undefined && v !== '');
      if (vals.length) { const ul = document.createElement('ul'); vals.forEach(v => { const li = document.createElement('li'); li.textContent = v; ul.appendChild(li); }); sec.appendChild(ul); }
      else { const e = document.createElement('span'); e.className = 'e'; e.textContent = s.emptyText || '—'; sec.appendChild(e); }
      g.appendChild(sec);
    });
    TC.appendChild(g);
  }
}
// rect＝要對齊的元素範圍；side＝放哪一邊（放不下自動換到對面），align＝start 靠左／上
function tcShow(d, rect, side = 'top', align = 'start', off = 8) {
  if (!d || (!d.content && !d.warning && !(d.sections && d.sections.length))) { tcHide(); return; }
  tcFill(d);
  const w = TC.offsetWidth, h = TC.offsetHeight, vw = window.innerWidth, vh = window.innerHeight, m = 8;
  if (side === 'top' && rect.top - off - h < m) side = 'bottom'; else if (side === 'bottom' && rect.bottom + off + h > vh - m) side = 'top';
  if (side === 'right' && rect.right + off + w > vw - m) side = 'left'; else if (side === 'left' && rect.left - off - w < m) side = 'right';
  let x, y;
  if (side === 'top' || side === 'bottom') { y = side === 'top' ? rect.top - off - h : rect.bottom + off; x = align === 'start' ? rect.left : align === 'end' ? rect.right - w : rect.left + (rect.width - w) / 2; }
  else { x = side === 'left' ? rect.left - off - w : rect.right + off; y = align === 'start' ? rect.top : align === 'end' ? rect.bottom - h : rect.top + (rect.height - h) / 2; }
  x = Math.max(m, Math.min(x, vw - w - m)); y = Math.max(m, Math.min(y, vh - h - m));
  TC.style.transformOrigin = { top: 'bottom left', bottom: 'top left', left: 'right top', right: 'left top' }[side];
  TC.style.left = Math.round(x) + 'px'; TC.style.top = Math.round(y) + 'px'; TC.classList.add('on');
}
function tcHide() { TC.classList.remove('on'); }
// 掛在一般元素（含 SVG）上：data 可以是物件或回傳物件的函式（畫面切換後才算的內容）
function tipCard(el, data, side = 'top', align = 'start') {
  let timer = null;
  const open = () => { clearTimeout(timer); timer = setTimeout(() => tcShow(typeof data === 'function' ? data() : data, el.getBoundingClientRect(), side, align), 150); };
  const close = () => { clearTimeout(timer); tcHide(); };
  el.addEventListener('mouseenter', open); el.addEventListener('mouseleave', close);
  el.addEventListener('focus', open); el.addEventListener('blur', close);
}
window.addEventListener('scroll', tcHide, { passive: true });
// 圖表上跟著滑鼠：卡片放在游標右邊（放不下就左邊），上緣對齊圖表上緣，不擋住正在看的那條線
const tcAtCursor = (d, e, cv, padTop) => tcShow(d, { left: e.clientX, right: e.clientX, top: cv.getBoundingClientRect().top + padTop, bottom: cv.getBoundingClientRect().top + padTop, width: 0, height: 0 }, 'right', 'start', 14);
// 內顯電腦：舊記錄沒有 CPU_C，但 GPU_C 就是同一個溫度區，拿來補
if (M.gpuWarn === null) D.CPU_C = D.CPU_C.map((v, i) => v === null ? D.GPU_C[i] : v);

// 從桌面捷徑（web.ps1 本機伺服器）打開才有即時資料；直接開 report.html 檔案只有歷史
const LIVE = location.protocol === 'http:';
document.title = T('機醫 RigDoc', 'RigDoc');
document.getElementById('h1').textContent = T('機醫 RigDoc', 'RigDoc');
document.getElementById('sub').textContent =
  (M.model ? M.model + ' · ' : '') + T('歷史資料產生於 ', 'History generated ') + M.generated + (LIVE ? T('（按 F5 更新）', ' (F5 to refresh)') : '') + ' · v' + M.version;
document.getElementById('foot').textContent = T(
  '這個網頁只在你的電腦上（本機 localhost），不連外網、不上傳任何資料。歷史資料來源：RigDoc\\logs\\temps-年-月.csv。圖上斷開處＝關機或睡眠。',
  'This page stays on your PC (localhost): no internet access, nothing is uploaded. History source: RigDoc\\logs\\temps-YYYY-MM.csv. Gaps = powered off or asleep.');

const ranges = [[1, T('24 小時', '24 h')], [7, T('7 天', '7 days')], [30, T('30 天', '30 days')]];
let days = Math.min(7, M.days);
const rb = document.getElementById('ranges');
ranges.filter(r => r[0] <= M.days).forEach(([d, label]) => {
  const b = document.createElement('button'); b.textContent = label; b.dataset.d = d;
  b.onclick = () => { days = d; render(); }; rb.appendChild(b);
});

const throttled = i => D.AC[i] === 1 && ((D.CPU_Load[i] >= 25 && D.CPU_Perf[i] !== null && D.CPU_Perf[i] < M.throttlePerf) || (D.TZ_Limit[i] !== null && D.TZ_Limit[i] < 100));

function idxRange() {
  const end = D.t.length ? Math.max(D.t[D.t.length - 1], NOW) : NOW;
  const start = end - days * 86400;
  let i0 = D.t.findIndex(t => t >= start); if (i0 < 0) i0 = D.t.length;
  return { i0, i1: D.t.length, start, end };
}

function stat(col, i0, i1) {
  let mx = null, sum = 0, n = 0;
  for (let i = i0; i < i1; i++) { const v = D[col][i]; if (v === null) continue; if (mx === null || v > mx) mx = v; sum += v; n++; }
  return { max: mx, avg: n ? sum / n : null, n };
}

function tiles(r) {
  const el = document.getElementById('tiles'); el.innerHTML = '';
  const n = r.i1 - r.i0;
  let thr = 0, hot = 0, low = 0;
  for (let i = r.i0; i < r.i1; i++) {
    if (throttled(i)) thr++;
    if (D.CPU_C[i] !== null && D.CPU_C[i] >= M.cpuWarn) hot++;
    if (D.FreeRAM_MB[i] !== null && D.FreeRAM_MB[i] < M.ramLow) low++;
  }
  const c = stat('CPU_C', r.i0, r.i1), s = stat('SSD_C', r.i0, r.i1);
  let minRam = null; for (let i = r.i0; i < r.i1; i++) { const v = D.FreeRAM_MB[i]; if (v !== null && (minRam === null || v < minRam)) minRam = v; }
  const add = (k, v, bad) => { const d = document.createElement('div'); d.className = 'tile';
    d.innerHTML = '<div class="k"></div><div class="v' + (bad ? ' bad' : '') + '"></div>';
    d.children[0].textContent = k; d.children[1].textContent = v; el.appendChild(d); };
  add(T('開機時間', 'Powered on'), (n / 60).toFixed(1) + T(' 小時', ' h'));
  add(T('被限速', 'Throttled'), thr + T(' 分鐘', ' min'), thr >= 5);
  add(T('CPU 最高溫', 'CPU max temp'), c.max === null ? '-' : c.max + '°C', hot >= 3);
  add(T('SSD 最高溫', 'SSD max temp'), s.max === null ? '-' : s.max + '°C', s.max !== null && s.max >= M.ssdWarn);
  add(T('可用記憶體最低', 'Lowest free RAM'), minRam === null ? '-' : (minRam / 1024).toFixed(1) + ' GB', low >= 5);
}

// 一張折線圖：series=[{col,label,color,scale}]，lines=[{v,label,color}]
function chart(title, note, series, opts) {
  const card = document.createElement('div'); card.className = 'card';
  card.innerHTML = '<h2></h2><div class="note"></div><div class="legend"></div><div class="wrap"><canvas></canvas></div>';
  card.querySelector('h2').textContent = title;
  card.querySelector('.note').textContent = note || '';
  const lg = card.querySelector('.legend');
  series.forEach(s => { const sp = document.createElement('span'); sp.innerHTML = '<i></i>'; sp.firstChild.style.background = css(s.color); sp.append(s.label); lg.appendChild(sp); });
  (opts.lines || []).forEach(l => { const sp = document.createElement('span'); sp.innerHTML = '<i></i>'; sp.firstChild.style.background = css('--bad'); sp.append(l.label); lg.appendChild(sp); });
  document.getElementById('charts').appendChild(card);
  const cv = card.querySelector('canvas');
  const r = idxRange();
  const pad = { l: 44, r: 10, t: 8, b: 22 };
  let geo = null;
  function draw(hx) {
    const dpr = window.devicePixelRatio || 1, W = cv.clientWidth, H = cv.clientHeight;
    cv.width = W * dpr; cv.height = H * dpr;
    const g = cv.getContext('2d'); g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, W, H);
    const x = t => pad.l + (t - r.start) / (r.end - r.start) * (W - pad.l - pad.r);
    const y = v => pad.t + (1 - (v - opts.min) / (opts.max - opts.min)) * (H - pad.t - pad.b);
    geo = { x, y, W, H };
    g.font = '11px Segoe UI, sans-serif'; g.fillStyle = css('--muted'); g.strokeStyle = css('--grid'); g.lineWidth = 1;
    for (let k = 0; k <= 4; k++) {
      const v = opts.min + (opts.max - opts.min) * k / 4, yy = Math.round(y(v)) + .5;
      g.beginPath(); g.moveTo(pad.l, yy); g.lineTo(W - pad.r, yy); g.stroke();
      g.textAlign = 'right'; g.fillText(Math.round(v) + (opts.unit || ''), pad.l - 6, yy + 4);
    }
    const ticks = days <= 1 ? 6 : days <= 7 ? days : 6;
    g.textAlign = 'center';
    for (let k = 0; k <= ticks; k++) {
      const t = r.start + (r.end - r.start) * k / ticks, d = new Date(t * 1000);
      const lab = days <= 1 ? d.getUTCHours().toString().padStart(2, '0') + ':' + d.getUTCMinutes().toString().padStart(2, '0')
                            : (d.getUTCMonth() + 1) + '/' + d.getUTCDate();
      g.fillText(lab, Math.min(Math.max(x(t), pad.l + 14), W - pad.r - 14), H - 6);
    }
    if (opts.shadeThrottle) {   // 被限速的時段畫淡紅底
      g.fillStyle = css('--bad'); g.globalAlpha = .15;
      for (let i = r.i0; i < r.i1; i++) if (throttled(i)) { const xx = x(D.t[i]); g.fillRect(xx - 1, pad.t, Math.max(2, x(D.t[i] + 60) - xx), H - pad.t - pad.b); }
      g.globalAlpha = 1;
    }
    (opts.lines || []).forEach(l => {
      if (l.v === null || l.v === undefined) return;
      g.strokeStyle = css('--bad'); g.setLineDash([4, 4]); const yy = y(l.v);
      g.beginPath(); g.moveTo(pad.l, yy); g.lineTo(W - pad.r, yy); g.stroke(); g.setLineDash([]);
    });
    series.forEach(s => {
      g.strokeStyle = css(s.color); g.lineWidth = 1.5; g.beginPath();
      let on = false, prevT = null;
      // 點太多時每個像素只畫一個點（取該段最大值，尖峰才不會被抹掉）
      const step = Math.max(1, Math.floor((r.i1 - r.i0) / (W * 1.5)));
      for (let i = r.i0; i < r.i1; i += step) {
        let v = null, t = D.t[i];
        for (let j = i; j < Math.min(i + step, r.i1); j++) { const w = D[s.col][j]; if (w !== null && (v === null || w > v)) v = w; }
        if (v !== null && s.scale) v = v * s.scale;
        if (v === null || (prevT !== null && t - prevT > GAP)) { on = false; }
        if (v !== null) { const xx = x(t), yy = y(Math.min(opts.max, Math.max(opts.min, v))); on ? g.lineTo(xx, yy) : g.moveTo(xx, yy); on = true; }
        prevT = t;
      }
      g.stroke();
    });
    if (hx !== undefined) { g.strokeStyle = css('--muted'); g.beginPath(); g.moveTo(hx + .5, pad.t); g.lineTo(hx + .5, H - pad.b); g.stroke(); }
  }
  draw();
  cv.addEventListener('mousemove', e => {
    const rect = cv.getBoundingClientRect(), mx = e.clientX - rect.left;
    if (mx < pad.l || r.i1 <= r.i0) { tcHide(); draw(); return; }
    const t = r.start + (mx - pad.l) / (geo.W - pad.l - pad.r) * (r.end - r.start);
    let best = -1, bd = Infinity;
    let lo = r.i0, hi = r.i1 - 1;
    while (lo <= hi) { const m = (lo + hi) >> 1; if (D.t[m] < t) lo = m + 1; else hi = m - 1; }
    [lo - 1, lo].forEach(i => { if (i >= r.i0 && i < r.i1 && Math.abs(D.t[i] - t) < bd) { bd = Math.abs(D.t[i] - t); best = i; } });
    if (best < 0 || bd > 15 * 60) { tcHide(); draw(mx); return; }
    // 懸停卡：時間、每條線的值、那一分鐘最吃 CPU／記憶體的前三名；被限速用黃色提醒
    const sections = [{ label: T('時間', 'Time'), values: [fmtTime(D.t[best])] }];
    series.forEach(s => { let v = D[s.col][best]; if (v !== null && s.scale) v = v * s.scale;
      sections.push({ label: s.label, values: v === null ? [] : [(Math.round(v * 10) / 10) + (s.unit !== undefined ? s.unit : (opts.unit || ''))], emptyText: T('沒有記錄', 'not recorded') }); });
    if (opts.top && D[opts.top][best]) {
      sections.push({ label: opts.top === 'Top_RAM' ? T('最吃記憶體', 'Top memory') : T('最吃 CPU', 'Top CPU'),
        values: parseTop(D[opts.top][best]).map(([n, v]) => n + '　' + (opts.top === 'Top_RAM' ? fmtMB(v) : v + '%')) });
    }
    tcAtCursor({ sections, warning: throttled(best) ? T('⚠ 這一分鐘 CPU 被限速', '⚠ CPU throttled at this minute') : undefined }, e, cv, pad.t);
    draw(mx);
  });
  cv.addEventListener('mouseleave', () => { tcHide(); draw(); });
  window.addEventListener('resize', () => draw());
}

function render() {
  [...rb.children].forEach(b => b.classList.toggle('on', +b.dataset.d === days));
  document.getElementById('charts').innerHTML = '';
  const r = idxRange();
  tiles(r);
  if (r.i1 - r.i0 === 0) {
    document.getElementById('charts').innerHTML = '<div class="empty"></div>';
    document.querySelector('.empty').textContent = T('這段時間沒有記錄（電腦關機或睡眠）。', 'No records in this period (PC was off or asleep).');
    return;
  }
  const tempSeries = [{ col: 'CPU_C', label: T('CPU 溫度', 'CPU temp'), color: '--cpu' }];
  if (D.CPU_Core.some(v => v !== null)) tempSeries.unshift({ col: 'CPU_Core', label: T('CPU 核心（精準）', 'CPU cores (precise)'), color: '--bad' });
  if (M.gpuWarn !== null) tempSeries.push({ col: 'GPU_C', label: T('顯卡溫度', 'GPU temp'), color: '--gpu' });
  tempSeries.push({ col: 'SSD_C', label: T('SSD 溫度', 'SSD temp'), color: '--ssd' });
  const lines = [{ v: M.cpuWarn, label: T('CPU 警戒線 ', 'CPU limit ') + M.cpuWarn + '°C' }];
  chart(T('溫度', 'Temperature'),
        M.gpuWarn === null ? T('內顯跟 CPU 同一顆晶片，只畫 CPU。CPU 溫度是主機板溫度區，不是核心溫度。', 'Integrated GPU shares the CPU die, so only the CPU is shown. CPU temp comes from the firmware thermal zone, not the core sensor.')
                           : T('CPU 溫度是主機板溫度區，不是核心溫度。', 'CPU temp comes from the firmware thermal zone, not the core sensor.'),
        tempSeries, { min: 20, max: 110, unit: '°', lines });
  chart(T('CPU 負載與效能', 'CPU load and performance'),
        T('效能 % = 實際速度 ÷ 基礎時脈。CPU 在忙、效能卻很低＝被限速（淡紅底）。滑鼠移上去可看那一分鐘最吃 CPU 的程式。', 'Performance % = actual speed ÷ base clock. Busy but low performance = throttled (red shading). Hover to see the top CPU users at that minute.'),
        [{ col: 'CPU_Load', label: T('負載', 'Load'), color: '--load' }, { col: 'CPU_Perf', label: T('效能', 'Performance'), color: '--perf' }],
        { min: 0, max: 200, unit: '%', shadeThrottle: true, lines: [], top: 'Top_CPU' });
  // 顯卡：內顯只畫負載（溫度跟 CPU 同一顆晶片，看上面的溫度圖）；NVIDIA 加畫功耗
  const gpuS = [{ col: 'GPU_Load', label: T('顯卡負載', 'GPU load'), color: '--gpu', unit: '%' }];
  if (M.gpuWarn !== null && D.GPU_W.some(v => v !== null)) gpuS.push({ col: 'GPU_W', label: T('功耗（W）', 'Power (W)'), color: '--perf', unit: ' W' });
  chart(T('顯卡', 'GPU'),
        M.gpuWarn === null ? T('內顯負載（3D 引擎）。內顯溫度跟 CPU 同一顆晶片，看上面的溫度圖。', 'Integrated GPU load (3D engine). Its temperature is the CPU temperature above.')
                           : T('NVIDIA 獨顯負載與功耗；溫度在上面的溫度圖。用電池或獨顯休眠時刻意不讀（線會斷開），避免把它叫醒耗電。', 'NVIDIA GPU load and power; its temperature is in the temperature chart. Not read on battery or while the GPU sleeps (gaps), to avoid waking it.'),
        gpuS, { min: 0, max: Math.max(100, Math.ceil(D.GPU_W.reduce((a, v) => v !== null && v > a ? v : a, 0) / 50) * 50), unit: gpuS.length > 1 ? '' : '%', lines: [] });
  chart(T('可用記憶體', 'Free memory'), T('越低越吃緊；長時間低於警戒線才需要加記憶體。滑鼠移上去可看那一分鐘最吃記憶體的程式。', 'Lower means tighter; only consider more RAM if it stays below the line for long. Hover to see the top memory users at that minute.'),
        [{ col: 'FreeRAM_MB', label: T('可用', 'Free'), color: '--ram', scale: 1 / 1024 }],
        { min: 0, max: Math.max(1, Math.ceil(M.totalRamMB / 1024)), unit: 'G', lines: [{ v: M.ramLow / 1024, label: T('警戒線 ', 'Limit ') + M.ramLow + ' MB' }], top: 'Top_RAM' });
  apps(r);
}

// ================= 應用程式 =================
// 資料來源：優先用每小時所有程式統計（RAW.apps，1.0.3 起）；這段時間還沒有就退回每分鐘前三名（Top_CPU／Top_RAM），會低估排第四名以後的程式
const A = RAW.apps;
const CATS = [
  [T('瀏覽器', 'Browsers'), /^(chrome|msedge|firefox|brave|opera|opera_gx|vivaldi|arc|iexplore|whale)$/i],
  [T('開發工具', 'Dev tools'), /^(code|cursor|windsurf|devenv|node|pwsh|powershell|powershell_ise|windowsterminal|openconsole|git|git-remote-https|dotnet|java|javaw|python|pythonw|claude|codex|rider64|idea64|pycharm64|webstorm64|ssms|sqlservr|docker.*|com\.docker.*|vmmem.*|wsl.*|wslhost|msbuild|vbcscompiler|conhost|cmd|bash|tsc|esbuild|uv)$/i],
  [T('通訊', 'Communication'), /^(teams|ms-teams|msteams|line|discord|slack|telegram|wechat|weixin|zoom|skype|whatsapp|signal|outlook|olk|thunderbird|messenger)$/i],
  [T('辦公文書', 'Office'), /^(winword|excel|powerpnt|onenote|onenotem|acrobat|acrord32|wps|et|wpp|notepad|notepad\+\+|obsidian|notion|xmind)$/i],
  [T('影音遊戲', 'Media & games'), /^(spotify|vlc|potplayer.*|linemediaplayer|steam.*|epicgameslauncher|battle\.net|riotclient.*|leagueclient.*|obs64|mpc-hc64|wmplayer|music\.ui|video\.ui|mumuplayer.*|mumuvmmheadless|hd-player|ldplayer.*|nemuheadless)$/i],
  [T('防毒安全', 'Security'), /^(msmpeng|nissrv|mpdefendercoreservice|securityhealth.*|smartscreen|mbam.*|avp|ekrn|mcshield|ccsvchst)$/i],
  [T('Windows 系統', 'Windows'), /^(system|svchost|explorer|dwm|csrss|lsass|services|wininit|winlogon|smss|spoolsv|search.*|tiworker|trustedinstaller|wmiprvse|runtimebroker|shellexperiencehost|startmenuexperiencehost|taskmgr|audiodg|ctfmon|sihost|fontdrvhost|textinputhost|dllhost|taskhostw|widgets|widgetservice|phoneexperiencehost|applicationframehost|lockapp|backgroundtaskhost|compattelrunner|msedgewebview2|workloadssessionhost|onedrive|wudfhost|usocoreworker|mousocoreworker|sgrmbroker|systemsettings|gamebar.*|nvcontainer|nvdisplay.*|igfx.*|intel.*|amd.*|rtk.*|ngciso|lsaiso|unsecapp|wlanext|memcompression|crossdeviceservice)$/i],
];
const OTHER = T('其他', 'Other');
const catOf = n => { for (const [c, re] of CATS) if (re.test(n)) return c; return OTHER; };
const catColor = c => { const i = CATS.findIndex(x => x[0] === c); return css('--k' + (i < 0 ? 6 : i)); };
const fmtMB = v => v >= 1024 ? (v / 1024).toFixed(1) + ' GB' : Math.round(v) + ' MB';
const parseTop = s => s ? s.split('|').map(e => { const k = e.lastIndexOf(':'); return [e.slice(0, k), +e.slice(k + 1)]; }) : [];

// 回傳 { list:[{name, cpu(平均佔整顆 CPU %), cpuMax, ram(整段平均 MB), ramMax, seen}], mins, src:'hour'|'top3' }
function appAgg(r) {
  const m = new Map(), get = n => { if (!m.has(n)) m.set(n, { name: n, cpuSum: 0, cpuMax: 0, ramSum: 0, ramMax: 0, seen: 0 }); return m.get(n); };
  let mins = 0, src = 'hour';
  const idx = []; for (let i = 0; i < A.h.length; i++) if (A.h[i] >= r.start - 3599 && A.h[i] <= r.end) idx.push(i);
  if (idx.length) {
    const hours = new Map();
    idx.forEach(i => { hours.set(A.h[i], A.l[i]); const o = get(A.names[A.a[i]]);
      o.cpuSum += A.c[i] * A.l[i]; o.cpuMax = Math.max(o.cpuMax, A.m[i]); o.ramSum += A.r[i] * A.s[i]; o.ramMax = Math.max(o.ramMax, A.x[i]); o.seen += A.s[i]; });
    hours.forEach(l => mins += l);
  } else {
    src = 'top3';
    for (let i = r.i0; i < r.i1; i++) {
      if (!D.Top_RAM[i]) continue; mins++;
      parseTop(D.Top_CPU[i]).forEach(([n, v]) => { const o = get(n); o.cpuSum += v; o.cpuMax = Math.max(o.cpuMax, v); });
      parseTop(D.Top_RAM[i]).forEach(([n, v]) => { const o = get(n); o.ramSum += v; o.ramMax = Math.max(o.ramMax, v); o.seen++; });
    }
  }
  const list = [...m.values()].map(o => ({ name: o.name, cat: catOf(o.name), cpu: mins ? o.cpuSum / mins : 0, cpuMax: o.cpuMax,
    ram: mins ? o.ramSum / mins : 0, ramMax: o.ramMax, seen: o.seen }));
  return { list, mins, src };
}

function card(title, note) {
  const c = document.createElement('div'); c.className = 'card';
  c.innerHTML = '<h2></h2><div class="note"></div>';
  c.querySelector('h2').textContent = title; c.querySelector('.note').textContent = note || '';
  document.getElementById('charts').appendChild(c); return c;
}

let tmMode = 'cpu';
function apps(r) {
  const ag = appAgg(r);
  const h = document.createElement('h2'); h.className = 'sec'; h.textContent = T('應用程式', 'Programs');
  document.getElementById('charts').appendChild(h);
  const src = document.createElement('div'); src.className = 'src';
  src.textContent = ag.src === 'hour'
    ? T('資料：每小時所有程式統計（同名程序合併；CPU % 是佔整顆 CPU）。', 'Source: hourly stats of all programs (same-name processes combined; CPU % is the share of the whole CPU).')
    : T('資料：每分鐘前三名（還沒有每小時統計，裝新版滿一小時後會更完整；排第四名以後的程式會被低估）。', 'Source: per-minute top 3 (hourly stats appear an hour after updating; programs below 3rd place are under-counted).');
  document.getElementById('charts').appendChild(src);
  if (!ag.list.length) { const e = document.createElement('div'); e.className = 'empty';
    e.textContent = T('這段時間還沒有程式用量記錄（1.0.2 之前的記錄沒有這項）。', 'No program usage recorded in this period (records before 1.0.2 do not have it).');
    document.getElementById('charts').appendChild(e); return; }

  // 1) 應用程式地圖（樹狀心智圖）：這台電腦 → 類別 → 程式，線越粗吃越多
  const c1 = card(T('應用程式地圖', 'Program map'),
    T('左邊是整台電腦，往右分成類別、再分成程式；線越粗＝吃越多。每類只列前 4 名，其餘合成「其他 N 個」，滑鼠移上去看是哪些。',
      'The whole PC on the left, split into categories, then programs; thicker line = more usage. Top 4 per category, the rest grouped as "N more" (hover to see them).'));
  const seg = document.createElement('div'); seg.className = 'seg';
  [['cpu', 'CPU'], ['ram', T('記憶體', 'Memory')]].forEach(([k, lab]) => { const b = document.createElement('button'); b.textContent = lab; b.className = tmMode === k ? 'on' : '';
    b.onclick = () => { tmMode = k; const sy = window.scrollY; render(); window.scrollTo(0, sy); }; seg.appendChild(b); });
  c1.appendChild(seg);
  const mm = document.createElement('div'); mm.className = 'mm'; c1.appendChild(mm);
  const val = o => tmMode === 'cpu' ? o.cpu : o.ram;
  const fmtN = v => tmMode === 'cpu' ? v.toFixed(1) + '%' : fmtMB(v);
  const cats = new Map();
  ag.list.filter(o => val(o) > 0).forEach(o => { if (!cats.has(o.cat)) cats.set(o.cat, []); cats.get(o.cat).push(o); });
  const total = ag.list.reduce((s, o) => s + val(o), 0);
  const groups = [...cats.entries()].map(([c, l]) => {
    l.sort((a, b) => val(b) - val(a));
    const kids = l.slice(0, 4).map(o => ({ name: o.name, v: val(o), tip: { sections: [
      { label: T('程式', 'Program'), values: [o.name] }, { label: T('類別', 'Category'), values: [c] },
      { label: T('平均', 'Average'), values: [fmtN(val(o))] },
      { label: T('最高', 'Peak'), values: [tmMode === 'cpu' ? o.cpuMax + '%' : fmtMB(o.ramMax)] }] } }));
    const rest = l.slice(4);
    if (rest.length) kids.push({ name: T('其他 ' + rest.length + ' 個', rest.length + ' more'), v: rest.reduce((s, o) => s + val(o), 0), more: true,
      tip: { sections: [{ label: T('其他 ' + rest.length + ' 個', rest.length + ' more'), values: rest.map(o => o.name + '　' + fmtN(val(o))) }] } });
    return { c, v: l.reduce((s, o) => s + val(o), 0), kids, n: l.length };
  }).sort((a, b) => b.v - a.v);
  requestAnimationFrame(() => {
    const W = Math.max(560, mm.clientWidth), rowH = 30, padY = 8;
    const leaves = groups.reduce((s, g) => s + g.kids.length, 0) + (groups.length - 1) * 0.4;   // 類別之間多留一點空
    const H = Math.max(120, Math.round(leaves * rowH + padY * 2));
    const rootW = 120, catX = Math.round(W * 0.27), catW = 150, appX = Math.round(W * 0.58);
    const lw = v => Math.max(1.5, Math.min(30, v / total * 34));
    // 程式名稱後面接數字和一條小長條（長度跟最大的那支比），右邊空間才不會空著
    const valX = appX + 230, barW = W - valX - 20, maxLeaf = Math.max(...groups.flatMap(g => g.kids.map(k => k.v)));
    const esc = s => String(s).replace(/[&<>"]/g, ch => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[ch]);
    const curve = (x1, y1, x2, y2, w, col) => { const mx = (x1 + x2) / 2;
      return '<path d="M' + x1 + ' ' + y1 + 'C' + mx + ' ' + y1 + ' ' + mx + ' ' + y2 + ' ' + x2 + ' ' + y2 + '" stroke="' + col + '" stroke-width="' + w.toFixed(1) + '" fill="none" stroke-opacity=".45" stroke-linecap="round"/>'; };
    let links = '', nodes = '', y = padY;
    const tips = [], tipAt = d => ' data-k="' + (tips.push(d) - 1) + '" tabindex="0"';   // 每個節點的懸停卡內容，畫完再掛上
    const rootY = H / 2;
    groups.forEach(g => {
      const col = catColor(g.c), y0 = y;
      g.kids.forEach(k => {
        const ky = y + rowH / 2; k.y = ky;
        nodes += '<g' + tipAt(k.tip) + '><circle cx="' + appX + '" cy="' + ky + '" r="4.5" fill="' + col + '"' + (k.more ? ' fill-opacity=".45"' : '') + '/>' +
          '<text x="' + (appX + 12) + '" y="' + (ky + 4.5) + '" class="' + (k.more ? 'mm-more' : 'mm-app') + '">' + esc(k.name) + '</text>' +
          '<text x="' + valX + '" y="' + (ky + 4.5) + '" class="mm-val" text-anchor="end">' + fmtN(k.v) + '</text>' +
          (barW > 30 ? '<rect x="' + (valX + 10) + '" y="' + (ky - 4) + '" width="' + Math.max(2, k.v / maxLeaf * barW).toFixed(1) + '" height="8" rx="4" fill="' + col + '" fill-opacity=".55"/>' : '') + '</g>';
        y += rowH;
      });
      g.y = (y0 + y) / 2; y += rowH * 0.4;
      g.kids.forEach(k => { links += curve(catX + catW, g.y, appX - 6, k.y, lw(k.v), col); });
      links += curve(rootW, rootY, catX, g.y, lw(g.v), col);
      nodes += '<g' + tipAt({ sections: [{ label: T('類別', 'Category'), values: [g.c] }, { label: T('合計', 'Total'), values: [fmtN(g.v)] },
        { label: T('佔全部', 'Share'), values: [Math.round(g.v / total * 100) + '%'] }, { label: T('程式', 'Programs'), values: [g.n + T(' 個', '')] }] }) + '>' +
        '<rect x="' + catX + '" y="' + (g.y - 14) + '" width="' + catW + '" height="28" rx="14" fill="' + col + '"/>' +
        '<text x="' + (catX + 12) + '" y="' + (g.y + 4.5) + '" class="mm-cat">' + esc(g.c) + '</text>' +
        '<text x="' + (catX + catW - 12) + '" y="' + (g.y + 4.5) + '" class="mm-cat" text-anchor="end">' + Math.round(g.v / total * 100) + '%</text></g>';
    });
    nodes += '<g' + tipAt({ sections: [{ label: T('所有程式合計', 'All programs'), values: [fmtN(total)] }, { label: T('統計', 'Period'), values: [(ag.src === 'hour' ? T('每小時統計，', 'hourly stats, ') : T('每分鐘前三名，', 'per-minute top 3, ')) + Math.round(ag.mins / 60) + T(' 小時', ' h')] }] }) + '><rect x="0" y="' + (rootY - 22) + '" width="' + rootW + '" height="44" rx="12" class="mm-root"/>' +
      '<text x="' + (rootW / 2) + '" y="' + (rootY - 3) + '" class="mm-rt" text-anchor="middle">' + T('這台電腦', 'This PC') + '</text>' +
      '<text x="' + (rootW / 2) + '" y="' + (rootY + 14) + '" class="mm-rv" text-anchor="middle">' + fmtN(total) + '</text></g>';
    mm.innerHTML = '<svg width="' + W + '" height="' + H + '" viewBox="0 0 ' + W + ' ' + H + '">' + links + nodes + '</svg>';
    mm.querySelectorAll('g[data-k]').forEach(el => tipCard(el, tips[+el.dataset.k]));
  });
  // 2) 排行榜
  const c2 = card(T('排行榜', 'Rankings'), T('這段時間平均：CPU 是佔整顆 CPU 的 %，記憶體是平均佔用（沒開的時候算 0）。', 'Average over the period: CPU is the share of the whole CPU, memory is average use (0 while not running).'));
  const g2 = document.createElement('div'); g2.className = 'cols2'; c2.appendChild(g2);
  [['cpu', T('最吃 CPU', 'Top CPU'), o => o.cpu.toFixed(1) + '%'], ['ram', T('最吃記憶體', 'Top memory'), o => fmtMB(o.ram)]].forEach(([k, title, f]) => {
    const box = document.createElement('div'); const hh = document.createElement('h3'); hh.textContent = title; hh.style.cssText = 'font-size:13px;margin:4px 0 8px'; box.appendChild(hh);
    const top = ag.list.filter(o => o[k] > 0).sort((a, b) => b[k] - a[k]).slice(0, 10), mx = top.length ? top[0][k] : 1;
    const g = document.createElement('div'); g.className = 'rank';
    top.forEach(o => { const n = document.createElement('div'); n.className = 'n'; n.textContent = o.name;
      tipCard(n, { sections: [{ label: T('程式', 'Program'), values: [o.name] }, { label: T('類別', 'Category'), values: [o.cat] },
        { label: T('平均', 'Average'), values: [f(o)] }, { label: T('最高', 'Peak'), values: [k === 'cpu' ? o.cpuMax + '%' : fmtMB(o.ramMax)] }] });
      const b = document.createElement('div'); b.className = 'b'; const i = document.createElement('i'); i.style.width = (o[k] / mx * 100) + '%'; i.style.background = catColor(o.cat); b.appendChild(i);
      const v = document.createElement('div'); v.className = 'v'; v.textContent = f(o); g.append(n, b, v); });
    box.appendChild(g); g2.appendChild(box);
  });

  // 3) 時段熱圖：前 8 名程式 × 一天 24 小時，格子越深＝那個時段平均越吃 CPU
  const c3 = card(T('什麼時段誰在吃 CPU', 'When each program uses the CPU'), T('每格是那個鐘點的平均 CPU %（整段時間合起來看），顏色越深越吃。', 'Each cell is the average CPU % at that hour of day across the period; darker means more.'));
  const topApps = ag.list.filter(o => o.cpu > 0).sort((a, b) => b.cpu - a.cpu).slice(0, 8).map(o => o.name);
  const hodMin = new Array(24).fill(0), cell = new Map(topApps.map(n => [n, new Array(24).fill(0)]));
  if (ag.src === 'hour') {
    const seenHour = new Set();
    for (let i = 0; i < A.h.length; i++) { if (A.h[i] < r.start - 3599 || A.h[i] > r.end) continue;
      const hod = new Date(A.h[i] * 1000).getUTCHours(); if (!seenHour.has(A.h[i])) { seenHour.add(A.h[i]); hodMin[hod] += A.l[i]; }
      const n = A.names[A.a[i]]; if (cell.has(n)) cell.get(n)[hod] += A.c[i] * A.l[i]; }
  } else {
    for (let i = r.i0; i < r.i1; i++) { if (!D.Top_RAM[i]) continue; const hod = new Date(D.t[i] * 1000).getUTCHours(); hodMin[hod]++;
      parseTop(D.Top_CPU[i]).forEach(([n, v]) => { if (cell.has(n)) cell.get(n)[hod] += v; }); }
  }
  let hmax = 0; cell.forEach(arr => arr.forEach((v, h) => { if (hodMin[h]) hmax = Math.max(hmax, v / hodMin[h]); }));
  const hw = document.createElement('div'); hw.className = 'heat';
  const tb = document.createElement('table'); const hr = document.createElement('tr'); hr.appendChild(document.createElement('th'));
  for (let h = 0; h < 24; h++) { const th = document.createElement('th'); th.textContent = h; hr.appendChild(th); }
  tb.appendChild(hr);
  const cpuC = css('--cpu');
  topApps.forEach(n => { const tr = document.createElement('tr'); const td0 = document.createElement('td'); td0.className = 'n'; td0.textContent = n; tr.appendChild(td0);
    cell.get(n).forEach((v, h) => { const td = document.createElement('td'); const avg = hodMin[h] ? v / hodMin[h] : null;
      if (avg === null) { td.style.background = 'transparent'; tipCard(td, { sections: [{ label: T('時段', 'Hour'), values: [h + ':00–' + (h + 1) + ':00'] }, { label: T('記錄', 'Records'), values: [], emptyText: T('這個時段沒開機', 'PC was off at this hour') }] }); }
      else { td.style.background = cpuC; td.style.opacity = (0.08 + 0.92 * (hmax ? avg / hmax : 0)).toFixed(2); tipCard(td, { sections: [{ label: T('程式', 'Program'), values: [n] }, { label: T('時段', 'Hour'), values: [h + ':00–' + (h + 1) + ':00'] }, { label: T('平均 CPU', 'Avg CPU'), values: [avg.toFixed(1) + '%'] }] }); }
      tr.appendChild(td); });
    tb.appendChild(tr); });
  hw.appendChild(tb); c3.appendChild(hw);

  // 4) 出事時誰在場：過熱、被限速、記憶體不足的那幾分鐘，前三名出現最多的程式
  const c4 = card(T('出事時誰在場', 'Who was running when things went wrong'), T('過熱、被限速、記憶體不足的那幾分鐘裡，最常排進前三名的程式。', 'Programs most often in the top 3 during overheating, throttling or low-memory minutes.'));
  const inc = document.createElement('div'); inc.className = 'inc cols2'; c4.appendChild(inc);
  const hot = i => (D.CPU_C[i] !== null && D.CPU_C[i] >= M.cpuWarn);
  const low = i => (D.FreeRAM_MB[i] !== null && D.FreeRAM_MB[i] < M.ramLow);
  let anyInc = false;
  [[T('被限速', 'Throttled'), throttled, 'Top_CPU', '%'], [T('CPU 過熱', 'CPU overheating'), hot, 'Top_CPU', '%'], [T('記憶體不足', 'Low memory'), low, 'Top_RAM', 'MB']].forEach(([title, test, col, unit]) => {
    const cnt = new Map(); let n = 0;
    for (let i = r.i0; i < r.i1; i++) { if (!D[col][i] || !test(i)) continue; n++;
      parseTop(D[col][i]).forEach(([a, v]) => { const o = cnt.get(a) || { c: 0, s: 0 }; o.c++; o.s += v; cnt.set(a, o); }); }
    if (!n) return; anyInc = true;
    const box = document.createElement('div'); const h3 = document.createElement('h3'); h3.textContent = title + T('（' + n + ' 分鐘）', ' (' + n + ' min)'); box.appendChild(h3);
    const g = document.createElement('div'); g.className = 'rank';
    [...cnt.entries()].sort((a, b) => b[1].c - a[1].c).slice(0, 5).forEach(([a, o]) => {
      const nm = document.createElement('div'); nm.className = 'n'; nm.textContent = a;
      const b = document.createElement('div'); b.className = 'b'; const i = document.createElement('i'); i.style.width = (o.c / n * 100) + '%'; i.style.background = css('--bad'); b.appendChild(i);
      const v = document.createElement('div'); v.className = 'v'; v.textContent = o.c + T(' 次・平均 ', '× · avg ') + (unit === 'MB' ? fmtMB(o.s / o.c) : Math.round(o.s / o.c) + '%');
      g.append(nm, b, v); });
    box.appendChild(g); inc.appendChild(box);
  });
  if (!anyInc) { const e = document.createElement('div'); e.className = 'none'; e.textContent = T('這段時間沒有過熱、被限速或記憶體不足 👍', 'No overheating, throttling or low memory in this period 👍'); inc.appendChild(e); }

  // 5) 記憶體成長：前 5 名吃記憶體的程式，用量隨時間的變化；一路往上爬可能是記憶體洩漏
  const c5 = card(T('記憶體用量變化', 'Memory use over time'), T('最吃記憶體的 5 個程式（開著的時候平均用量）。一直往上爬、重開才降下來，多半是程式有記憶體洩漏，可以定期重開它。', 'The 5 biggest memory users (average while running). A line that keeps climbing until a restart usually means a memory leak; restart that program now and then.'));
  const top5 = ag.list.filter(o => o.ram > 0).sort((a, b) => b.ram - a.ram).slice(0, 5);
  const ser = top5.map((o, k) => ({ label: o.name, color: '--k' + k, pts: [] }));
  if (ag.src === 'hour') {
    for (let i = 0; i < A.h.length; i++) { if (A.h[i] < r.start - 3599 || A.h[i] > r.end) continue; const k = top5.findIndex(o => o.name === A.names[A.a[i]]); if (k >= 0) ser[k].pts.push([A.h[i] + 1800, A.r[i]]); }
  } else {
    for (let i = r.i0; i < r.i1; i++) parseTop(D.Top_RAM[i]).forEach(([n, v]) => { const k = top5.findIndex(o => o.name === n); if (k >= 0) ser[k].pts.push([D.t[i], v]); });
  }
  lineChart(c5, ser, r, ag.src === 'hour' ? 2 * 3600 : GAP);
}

// 簡單折線圖（點自己帶時間）：ser=[{label,color,pts:[[t,MB]]}]
function lineChart(card, ser, r, gap) {
  const lg = document.createElement('div'); lg.className = 'legend';
  ser.forEach(s => { const sp = document.createElement('span'); sp.innerHTML = '<i></i>'; sp.firstChild.style.background = css(s.color); sp.append(s.label); lg.appendChild(sp); });
  card.appendChild(lg);
  const wrap = document.createElement('div'); wrap.className = 'wrap'; const cv = document.createElement('canvas');
  wrap.append(cv); card.appendChild(wrap);
  ser.forEach(s => s.pts.sort((a, b) => a[0] - b[0]));
  const vmax = Math.max(1024, ...ser.map(s => s.pts.reduce((a, p) => Math.max(a, p[1]), 0)));
  const ymax = Math.ceil(vmax / 1024) * 1024, pad = { l: 44, r: 10, t: 8, b: 22 };
  let geo;
  function draw(hx) {
    const dpr = window.devicePixelRatio || 1, W = cv.clientWidth, H = cv.clientHeight;
    cv.width = W * dpr; cv.height = H * dpr; const g = cv.getContext('2d'); g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, W, H);
    const x = t => pad.l + (t - r.start) / (r.end - r.start) * (W - pad.l - pad.r), y = v => pad.t + (1 - v / ymax) * (H - pad.t - pad.b);
    geo = { W, x };
    g.font = '11px Segoe UI, sans-serif'; g.fillStyle = css('--muted'); g.strokeStyle = css('--grid'); g.lineWidth = 1;
    for (let k = 0; k <= 4; k++) { const v = ymax * k / 4, yy = Math.round(y(v)) + .5; g.beginPath(); g.moveTo(pad.l, yy); g.lineTo(W - pad.r, yy); g.stroke(); g.textAlign = 'right'; g.fillText((v / 1024).toFixed(v % 1024 ? 1 : 0) + 'G', pad.l - 6, yy + 4); }
    g.textAlign = 'center';
    for (let k = 0; k <= 6; k++) { const t = r.start + (r.end - r.start) * k / 6, d = new Date(t * 1000);
      g.fillText(days <= 1 ? String(d.getUTCHours()).padStart(2, '0') + ':00' : (d.getUTCMonth() + 1) + '/' + d.getUTCDate(), Math.min(Math.max(x(t), pad.l + 14), W - pad.r - 14), H - 6); }
    ser.forEach(s => { g.strokeStyle = css(s.color); g.lineWidth = 1.8; g.beginPath(); let prev = null;
      s.pts.forEach(([t, v]) => { const xx = x(t), yy = y(v); if (prev === null || t - prev > gap) g.moveTo(xx, yy); else g.lineTo(xx, yy); prev = t; });
      g.stroke(); });
    if (hx !== undefined) { g.strokeStyle = css('--muted'); g.beginPath(); g.moveTo(hx + .5, pad.t); g.lineTo(hx + .5, H - pad.b); g.stroke(); }
  }
  draw();
  cv.addEventListener('mousemove', e => {
    const mx = e.clientX - cv.getBoundingClientRect().left; if (mx < pad.l) { tcHide(); draw(); return; }
    const t = r.start + (mx - pad.l) / (geo.W - pad.l - pad.r) * (r.end - r.start);
    const sections = [{ label: T('時間', 'Time'), values: [fmtTime(t)] }];
    ser.forEach(s => { let best = null, bd = gap; s.pts.forEach(p => { const d = Math.abs(p[0] - t); if (d < bd) { bd = d; best = p; } });
      sections.push({ label: s.label, values: best ? [fmtMB(best[1])] : [], emptyText: T('沒在跑', 'not running') }); });
    tcAtCursor({ sections }, e, cv, pad.t); draw(mx);
  });
  cv.addEventListener('mouseleave', () => { tcHide(); draw(); });
  window.addEventListener('resize', () => draw());
}

// ================= 現在（即時）=================
// 資料：每 2 秒向本機伺服器（web.ps1）要一次 live；工作管理員看不到的才放：溫度、限速、跟這台電腦平常比、程式平常吃多少。
// 「平常」＝過去 7 天開機時的中位數（中位數不會被偶爾的尖峰拉高）；程式的平常＝每小時統計的 7 天平均
const BASE_DAYS = 7, KEEP = 10 * 60 * 1000;
const baseFrom = (() => { const s = NOW - BASE_DAYS * 86400, i = D.t.findIndex(t => t >= s); return i < 0 ? D.t.length : i; })();
function base(col) {
  const v = []; for (let i = baseFrom; i < D.t.length; i++) if (D[col][i] !== null) v.push(D[col][i]);
  if (v.length < 30) return null;   // 不到半小時的記錄，不拿來當「平常」
  v.sort((a, b) => a - b);
  return { med: v[Math.floor(v.length / 2)], max: v[v.length - 1], min: v[0] };
}
const BASE = {}; ['CPU_C', 'CPU_Core', 'GPU_C', 'SSD_C', 'FreeRAM_MB', 'CPU_Load'].forEach(c => BASE[c] = base(c));
const APPBASE = new Map();
{ const ag = appAgg({ i0: baseFrom, i1: D.t.length, start: NOW - BASE_DAYS * 86400, end: NOW });
  ag.list.forEach(o => APPBASE.set(o.name, { cpu: o.cpu, cpuMax: o.cpuMax, ram: o.seen ? o.ram * ag.mins / o.seen : null, ramMax: o.ramMax })); }
const HIST = [];   // 最近 10 分鐘的即時資料，畫小圖用
let L = null, fails = 0, tab = 'now', nowBuilt = false;
const pgNow = document.getElementById('pg-now'), pgHist = document.getElementById('pg-hist');
const isThrottled = L => L.ac && L.perf !== null && L.cpu >= 25 && L.perf < M.throttlePerf;
const usual = v => T('平常 ', 'usual ') + v;
const notEnough = T('記錄還不夠（要開機滿半小時）', 'not enough records yet (needs 30 min)');
// 程式現在吃得比平常多很多：CPU ≥15% 且 ≥ 平常 3 倍＋5；記憶體 ≥1 GB 且 ≥ 平常 2 倍
const cpuHi = (n, v) => { const b = APPBASE.get(n); return v >= 15 && (!b || v >= b.cpu * 3 + 5); };
const ramHi = (n, v) => { const b = APPBASE.get(n); return !!(b && b.ram !== null && v >= 1024 && v >= b.ram * 2); };

// 白話診斷：bad＝有狀況、warn＝要注意、info＝順便告訴你
function diagnose(L) {
  const out = [], add = (lvl, text) => out.push({ lvl, text });
  if (isThrottled(L)) add('bad', T('CPU 在忙卻跑不快（效能只有 ' + L.perf + '%）：硬體正在限速。常見原因：過熱、顯卡搶功耗、蓋著螢幕用。',
                                   'The CPU is busy but slow (performance ' + L.perf + '%): the hardware is throttling. Usual causes: heat, the GPU taking the power budget, lid closed.'));
  if (L.tzLimit && L.tzLimit < 100) add('bad', T('主機板因為溫度正在壓低 CPU 速度（只剩 ' + L.tzLimit + '%）。', 'The firmware is slowing the CPU because of heat (down to ' + L.tzLimit + '%).'));
  if (L.cpuT !== null) {
    if (L.cpuT >= M.cpuWarn) add('bad', T('CPU 過熱（' + L.cpuT + '°C，警戒線 ' + M.cpuWarn + '°C）。', 'CPU overheating (' + L.cpuT + '°C, limit ' + M.cpuWarn + '°C).'));
    else if (L.cpuT >= M.cpuWarn - 10) add('warn', T('CPU 偏熱（' + L.cpuT + '°C）。', 'CPU running hot (' + L.cpuT + '°C).'));
    else if (BASE.CPU_C && L.cpuT - BASE.CPU_C.med >= 15) add('info', T('CPU 溫度比平常高 ' + Math.round(L.cpuT - BASE.CPU_C.med) + '°C（平常約 ' + Math.round(BASE.CPU_C.med) + '°C），還沒到警戒線。',
                                                                         'CPU is ' + Math.round(L.cpuT - BASE.CPU_C.med) + '°C warmer than usual (usually ~' + Math.round(BASE.CPU_C.med) + '°C), still below the limit.'));
  }
  if (L.nv && L.nv.temp !== null && M.gpuWarn !== null) {
    if (L.nv.temp >= M.gpuWarn) add('bad', T('顯卡過熱（' + L.nv.temp + '°C，警戒線 ' + M.gpuWarn + '°C）。', 'GPU overheating (' + L.nv.temp + '°C, limit ' + M.gpuWarn + '°C).'));
    else if (L.nv.temp >= M.gpuWarn - 7) add('warn', T('顯卡偏熱（' + L.nv.temp + '°C）。', 'GPU running hot (' + L.nv.temp + '°C).'));
  }
  if (L.ssd !== null && L.ssd >= M.ssdWarn) add('bad', T('SSD 過熱（' + L.ssd + '°C）。', 'SSD overheating (' + L.ssd + '°C).'));
  const topRam = L.topRam[0];
  if (L.memFree < M.ramLow) add('bad', T('記憶體快用完（剩 ' + L.memFree + ' MB）', 'Almost out of memory (' + L.memFree + ' MB free)') + (topRam ? T('，最吃的是 ' + topRam[0] + ' ' + fmtMB(topRam[1]) + '。', '; biggest user: ' + topRam[0] + ' ' + fmtMB(topRam[1]) + '.') : ''));
  else if ((L.memTotal - L.memFree) / L.memTotal >= 0.92) add('warn', T('記憶體用了 9 成以上。', 'Over 90% of memory in use.'));
  L.topCpu.filter(([n, v]) => cpuHi(n, v)).slice(0, 2).forEach(([n, v]) => { const b = APPBASE.get(n);
    add('info', b ? T(n + ' 現在吃 ' + v.toFixed(1) + '% CPU，平常約 ' + b.cpu.toFixed(1) + '%。', n + ' is using ' + v.toFixed(1) + '% CPU now; usually ~' + b.cpu.toFixed(1) + '%.')
                  : T(n + ' 現在吃 ' + v.toFixed(1) + '% CPU（過去 7 天沒看過它這麼忙）。', n + ' is using ' + v.toFixed(1) + '% CPU (not seen this busy in the past 7 days).')); });
  L.topRam.filter(([n, v]) => ramHi(n, v)).slice(0, 2).forEach(([n, v]) =>
    add('info', T(n + ' 現在用 ' + fmtMB(v) + ' 記憶體，平常約 ' + fmtMB(APPBASE.get(n).ram) + '；一直變多的話重開它就會釋放。',
                  n + ' is using ' + fmtMB(v) + ' of memory, usually ~' + fmtMB(APPBASE.get(n).ram) + '; if it keeps growing, restarting it frees the memory.')));
  return out;
}

// 溫度格：現在、平常、7 天最高、警戒線
function tempTile(k, label, v, warn, crit, b, note, about) {
  return { k, label, v: v === null ? '—' : v, unit: v === null ? '' : '°C', cls: v === null ? 'off' : v >= crit ? 'bad' : v >= warn ? 'warn' : '',
    d: [b ? usual(Math.round(b.med) + '°C') : '', note].filter(Boolean).join(' · '),
    tip: { sections: [
      { label: T('現在', 'Now'), values: v === null ? [] : [v + '°C'], emptyText: T('讀不到', 'unavailable') },
      { label: T('平常', 'Usual'), values: b ? [Math.round(b.med) + '°C' + T('（過去 7 天中位數）', ' (7-day median)')] : [], emptyText: notEnough },
      { label: T('7 天最高', '7-day max'), values: b ? [b.max + '°C'] : [], emptyText: notEnough },
      { label: T('警戒線', 'Limit'), values: [crit + '°C'] },
      ...(about ? [{ label: T('說明', 'About'), values: [about] }] : [])] } };
}
function nowTiles(L) {
  const t = [], ghz = L.perf !== null && L.baseMHz ? (L.baseMHz * L.perf / 100000).toFixed(1) : null, thr = isThrottled(L);
  t.push({ k: 'cpu', label: 'CPU', v: L.cpu === null ? '—' : L.cpu, unit: '%', cls: thr ? 'bad' : '',
    d: L.perf === null ? '' : T('效能 ', 'perf ') + L.perf + '%' + (ghz ? T('（約 ' + ghz + ' GHz）', ' (~' + ghz + ' GHz)') : ''),
    tip: { warning: thr ? T('⚠ 在忙卻跑不快：硬體正在限速', '⚠ Busy but slow: the hardware is throttling') : undefined, sections: [
      { label: T('負載', 'Load'), values: [L.cpu + '%'] },
      { label: T('效能', 'Performance'), values: L.perf === null ? [] : [L.perf + '%' + (ghz ? '（' + ghz + ' GHz）' : '')], emptyText: T('讀不到', 'unavailable') },
      { label: T('平常負載', 'Usual load'), values: BASE.CPU_Load ? [Math.round(BASE.CPU_Load.med) + '%'] : [], emptyText: notEnough },
      { label: T('說明', 'About'), values: [T('效能 % ＝實際速度 ÷ 基礎時脈。閒著時低是正常省電；插電、在忙（負載 ≥25%）卻低於 ' + M.throttlePerf + '%＝被限速。',
                                                'Performance % = actual speed ÷ base clock. Low while idle is normal power saving; plugged in, busy (load ≥25%) and below ' + M.throttlePerf + '% = throttled.')] }] } });
  t.push(tempTile('cpuT', T('CPU 溫度', 'CPU temp'), L.cpuT, M.cpuWarn - 10, M.cpuWarn, BASE.CPU_C, L.cpuT === null ? T('這台電腦沒提供', 'not reported by this PC') : '',
    T('主機板溫度區（CPU 附近），不是核心溫度。', 'Firmware thermal zone near the CPU, not the core sensor.') + (L.hasNv ? '' : T('內顯跟 CPU 同一顆晶片，這也是顯卡溫度。', ' The integrated GPU shares the die, so this is its temperature too.'))));
  if (L.core !== null) t.push(tempTile('core', T('CPU 核心（精準）', 'CPU cores (precise)'), L.core, 85, 95, BASE.CPU_Core,
    L.loggedAt ? L.loggedAt.slice(11, 16) + T(' 的記錄', ' record') : '', T('精準溫度模組讀的晶片核心溫度；要系統管理員才讀得到，所以取背景每分鐘的記錄。', 'Core temperature from the precise module; it needs admin rights, so this is the latest per-minute record.')));
  const used = L.memTotal - L.memFree, usedP = Math.round(used * 100 / L.memTotal);
  t.push({ k: 'mem', label: T('記憶體', 'Memory'), v: usedP, unit: '%', cls: L.memFree < M.ramLow || usedP >= 92 ? 'bad' : usedP >= 80 ? 'warn' : '',
    d: T('已用 ', 'used ') + (used / 1024).toFixed(1) + ' / ' + (L.memTotal / 1024).toFixed(1) + ' GB' + (BASE.FreeRAM_MB ? ' · ' + T('平常剩 ', 'usually ') + (BASE.FreeRAM_MB.med / 1024).toFixed(1) + T(' GB', ' GB free') : ''),
    tip: { sections: [
      { label: T('已用', 'Used'), values: [fmtMB(used) + '（' + usedP + '%）'] }, { label: T('可用', 'Free'), values: [fmtMB(L.memFree)] },
      { label: T('平常可用', 'Usually free'), values: BASE.FreeRAM_MB ? [fmtMB(BASE.FreeRAM_MB.med)] : [], emptyText: notEnough },
      { label: T('7 天最少', '7-day lowest'), values: BASE.FreeRAM_MB ? [fmtMB(BASE.FreeRAM_MB.min)] : [], emptyText: notEnough },
      { label: T('警戒線', 'Limit'), values: [T('可用低於 ', 'free below ') + M.ramLow + ' MB'] }] } });
  if (L.nv) {
    t.push({ k: 'gpu', label: T('顯卡', 'GPU'), v: L.nv.load === null ? '—' : L.nv.load, unit: '%', cls: '',
      d: [L.nv.watt !== null ? L.nv.watt + ' W' : '', L.nv.vramUsed !== null ? T('顯示記憶體 ', 'VRAM ') + L.nv.vramUsed + '/' + L.nv.vramTotal + ' MB' : ''].filter(Boolean).join(' · '),
      tip: { sections: [{ label: T('顯卡', 'GPU'), values: [L.nv.name] }, { label: T('負載', 'Load'), values: [L.nv.load + '%'] },
        { label: T('功耗', 'Power'), values: L.nv.watt !== null ? [L.nv.watt + ' W'] : [], emptyText: T('讀不到', 'unavailable') },
        { label: T('顯示記憶體', 'VRAM'), values: [L.nv.vramUsed + ' / ' + L.nv.vramTotal + ' MB'] }] } });
    t.push(tempTile('gpuT', T('顯卡溫度', 'GPU temp'), L.nv.temp, M.gpuWarn - 7, M.gpuWarn, BASE.GPU_C, '', ''));
  } else {
    if (L.nvSleep) t.push({ k: 'nv', label: T('獨顯', 'dGPU'), v: T('休眠中', 'Sleeping'), unit: '', cls: 'off', d: T('沒有程式在用，不叫醒它（省電）', 'Nothing is using it; not waking it (saves power)'),
      tip: { content: T('NVIDIA 獨顯沒在用時會休眠省電。去讀它的溫度會把它叫醒、多耗電，所以休眠時刻意不讀。', 'The NVIDIA GPU sleeps when unused. Reading it would wake it up and use power, so RigDoc does not read it while it sleeps.') } });
    t.push({ k: 'igpu', label: L.nvSleep ? T('內顯', 'iGPU') : T('顯卡', 'GPU'), v: L.gpuLoad === null ? '—' : L.gpuLoad, unit: '%', cls: '', d: L.gpuName || '',
      tip: { sections: [{ label: T('顯卡', 'GPU'), values: [L.gpuName] }, { label: T('負載', 'Load'), values: L.gpuLoad === null ? [] : [L.gpuLoad + '%'], emptyText: T('讀不到', 'unavailable') },
        { label: T('說明', 'About'), values: [T('3D 引擎這 2 秒的平均負載。溫度跟 CPU 同一顆晶片，看「CPU 溫度」。', 'Average 3D engine load over the last 2 s. Its temperature is the CPU temperature.')] }] } });
  }
  t.push(tempTile('ssd', T('SSD 溫度', 'SSD temp'), L.ssd, M.ssdWarn - 10, M.ssdWarn, BASE.SSD_C,
    L.ssd === null ? T('還沒有記錄', 'no record yet') : L.loggedAt ? L.loggedAt.slice(11, 16) + T(' 的記錄', ' record') : '',
    T('讀 SSD 溫度要系統管理員權限，所以取背景每分鐘的記錄；有多顆硬碟時是最熱的那顆。', 'Reading the SSD temperature needs admin rights, so this is the latest per-minute record; with several drives it is the hottest one.')));
  t.push({ k: 'disk', label: T('硬碟', 'Disk'), v: Math.round(L.disk), unit: '%', cls: L.disk >= 95 ? 'warn' : '',
    d: T('讀 ', 'read ') + L.diskR + ' MB/s · ' + T('寫 ', 'write ') + L.diskW + ' MB/s',
    tip: { content: T('硬碟忙碌程度。長時間接近 100% 會讓開程式、存檔變慢。', 'How busy the disks are. Staying near 100% makes opening programs and saving slow.') } });
  return t;
}

// 最近 10 分鐘的小圖（同歷史圖表的畫法：斷線、警戒線、懸停卡跟著游標）
function liveChart(parent, title, note, series, opts) {
  const card = document.createElement('div'); card.className = 'card';
  card.innerHTML = '<h2></h2><div class="note"></div><div class="legend"></div><div class="wrap"><canvas style="height:160px"></canvas></div>';
  card.querySelector('h2').textContent = title; card.querySelector('.note').textContent = note;
  const lg = card.querySelector('.legend');
  series.forEach(s => { const sp = document.createElement('span'); sp.innerHTML = '<i></i>'; sp.firstChild.style.background = css(s.color); sp.append(s.label); lg.appendChild(sp); });
  (opts.lines || []).forEach(l => { const sp = document.createElement('span'); sp.innerHTML = '<i></i>'; sp.firstChild.style.background = css('--bad'); sp.append(l.label); lg.appendChild(sp); });
  parent.appendChild(card);
  const cv = card.querySelector('canvas'), pad = { l: 44, r: 10, t: 8, b: 22 };
  let geo = null, hx;
  function draw() {
    const dpr = window.devicePixelRatio || 1, W = cv.clientWidth, H = cv.clientHeight;
    if (!W) return;
    cv.width = W * dpr; cv.height = H * dpr;
    const g = cv.getContext('2d'); g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, W, H);
    const end = Date.now(), start = end - KEEP, max = typeof opts.max === 'function' ? opts.max() : opts.max;
    const x = ts => pad.l + (ts - start) / KEEP * (W - pad.l - pad.r);
    const y = v => pad.t + (1 - (v - opts.min) / (max - opts.min)) * (H - pad.t - pad.b);
    geo = { W, start };
    g.font = '11px Segoe UI, sans-serif'; g.fillStyle = css('--muted'); g.strokeStyle = css('--grid'); g.lineWidth = 1;
    for (let k = 0; k <= 4; k++) { const v = opts.min + (max - opts.min) * k / 4, yy = Math.round(y(v)) + .5;
      g.beginPath(); g.moveTo(pad.l, yy); g.lineTo(W - pad.r, yy); g.stroke(); g.textAlign = 'right'; g.fillText(Math.round(v) + opts.unit, pad.l - 6, yy + 4); }
    g.textAlign = 'center';
    for (let m = 10; m >= 0; m -= 2) g.fillText(m ? T(m + ' 分前', m + ' min ago') : T('現在', 'now'), x(end - m * 60000), H - 6);
    (opts.lines || []).forEach(l => { g.strokeStyle = css('--bad'); g.setLineDash([4, 4]); const yy = Math.round(y(l.v)) + .5;
      g.beginPath(); g.moveTo(pad.l, yy); g.lineTo(W - pad.r, yy); g.stroke(); g.setLineDash([]); });
    series.forEach(s => {
      g.strokeStyle = css(s.color); g.lineWidth = 1.5; g.beginPath();
      let on = false, prev = null;
      HIST.forEach(h => { const v = h[s.key];
        if (v === null || v === undefined || (prev !== null && h.ts - prev > 10000)) on = false;   // 斷線：沒資料或中間停超過 10 秒
        if (v !== null && v !== undefined) { const xx = x(h.ts), yy = y(Math.min(max, Math.max(opts.min, v))); on ? g.lineTo(xx, yy) : g.moveTo(xx, yy); on = true; }
        prev = h.ts; });
      g.stroke();
    });
    if (hx !== undefined) { g.strokeStyle = css('--muted'); g.beginPath(); g.moveTo(hx + .5, pad.t); g.lineTo(hx + .5, H - pad.b); g.stroke(); }
  }
  cv.addEventListener('mousemove', e => {
    const mx = e.clientX - cv.getBoundingClientRect().left;
    if (!geo || mx < pad.l || !HIST.length) { hx = undefined; tcHide(); draw(); return; }
    const ts = geo.start + (mx - pad.l) / (geo.W - pad.l - pad.r) * KEEP;
    let best = null; HIST.forEach(h => { if (!best || Math.abs(h.ts - ts) < Math.abs(best.ts - ts)) best = h; });
    hx = mx; draw();
    if (!best || Math.abs(best.ts - ts) > 10000) { tcHide(); return; }
    const sections = [{ label: T('時間', 'Time'), values: [new Date(best.ts).toLocaleTimeString(zh ? 'zh-TW' : 'en-US', { hour12: false })] }];
    series.forEach(s => sections.push({ label: s.label, values: best[s.key] === null || best[s.key] === undefined ? [] : [best[s.key] + (s.unit || opts.unit)], emptyText: T('沒有記錄', 'not recorded') }));
    tcAtCursor({ sections }, e, cv, pad.t);
  });
  cv.addEventListener('mouseleave', () => { hx = undefined; tcHide(); draw(); });
  return draw;
}

// 程式排行（現在）：名稱｜長條｜現在｜平常；比平常多很多的數字標琥珀色。列固定 8 列、原地更新，懸停卡才不會被重畫打斷
function rankCard(parent, title, note, kind) {
  const c = document.createElement('div'); c.className = 'card';
  c.innerHTML = '<h2></h2><div class="note"></div><div class="rank r4"></div><div class="empty" style="padding:12px 0" hidden></div>';
  c.querySelector('h2').textContent = title; c.querySelector('.note').textContent = note;
  const box = c.querySelector('.rank'), empty = c.querySelector('.empty');
  empty.textContent = kind === 'cpu' ? T('都很閒，沒有程式超過 0.5%', 'All idle: nothing above 0.5%') : T('讀不到程式清單', 'Could not read the program list');
  const fmt = v => kind === 'cpu' ? v.toFixed(1) + '%' : fmtMB(v);
  const rows = [];
  for (let i = 0; i < 8; i++) {
    const cells = ['n', 'b', 'v', 'u'].map(k => { const d = document.createElement('div'); d.className = k; box.appendChild(d); return d; });
    cells[1].appendChild(document.createElement('i'));
    const row = { cells, tip: null }; cells.forEach(d => tipCard(d, () => row.tip)); rows.push(row);
  }
  parent.appendChild(c);
  return list => {
    empty.hidden = list.length > 0;
    const max = Math.max(1e-9, ...list.map(x => x[1]));
    rows.forEach((row, i) => {
      const it = list[i]; row.cells.forEach(d => d.style.display = it ? '' : 'none');
      if (!it) { row.tip = null; return; }
      const [n, v] = it, b = APPBASE.get(n), u = b ? (kind === 'cpu' ? b.cpu : b.ram) : null, cat = catOf(n), hi = kind === 'cpu' ? cpuHi(n, v) : ramHi(n, v);
      row.cells[0].textContent = n;
      row.cells[1].firstChild.style.width = (v / max * 100) + '%'; row.cells[1].firstChild.style.background = catColor(cat);
      row.cells[2].textContent = fmt(v); row.cells[2].classList.toggle('hi', hi);
      row.cells[3].textContent = u === null ? '' : usual(fmt(u));
      row.tip = { warning: hi ? T('⚠ 比平常多很多', '⚠ Much more than usual') : undefined, sections: [
        { label: T('程式', 'Program'), values: [n] }, { label: T('類別', 'Category'), values: [cat] }, { label: T('現在', 'Now'), values: [fmt(v)] },
        { label: T('平常', 'Usual'), values: u === null ? [] : [fmt(u) + T('（過去 7 天平均）', ' (7-day average)')], emptyText: T('過去 7 天沒記到它', 'not recorded in the past 7 days') },
        { label: T('7 天最高', '7-day max'), values: b ? [fmt(kind === 'cpu' ? b.cpuMax : b.ramMax)] : [], emptyText: '—' }] };
    });
  };
}

let drawTemp = null, drawLoad = null, setCpuRank = null, setRamRank = null;
function buildNow() {
  nowBuilt = true; pgNow.textContent = '';
  if (!LIVE) {
    const c = document.createElement('div'); c.className = 'card'; c.style.padding = '14px';
    c.textContent = T('這是存下來的網頁檔，只有歷史。要看「現在」，請點桌面的「機醫 RigDoc」捷徑。', 'This is a saved copy with history only. For the live view, open the "RigDoc" desktop shortcut.');
    pgNow.appendChild(c); return;
  }
  pgNow.innerHTML = '<div class="stopped" hidden></div><div class="diag"><h2></h2><ul></ul><div class="t"></div></div><div class="tiles" id="ntiles"></div><div id="ncharts"></div><div class="cols2" id="nranks"></div>';
  pgNow.querySelector('.stopped').textContent = T('即時資料停了：太久沒人看時會自動結束。再點一次桌面的「機醫 RigDoc」就好。', 'Live data stopped: it ends by itself after a while unwatched. Open the "RigDoc" desktop shortcut again.');
  pgNow.querySelector('.diag h2').textContent = T('讀取中…', 'Loading…');
  const nc = pgNow.querySelector('#ncharts'), nr = pgNow.querySelector('#nranks');
  const tempS = [{ key: 'cpuT', label: T('CPU 溫度', 'CPU temp'), color: '--cpu' }];
  if (D.CPU_Core.some(v => v !== null)) tempS.unshift({ key: 'core', label: T('CPU 核心（精準，每分鐘）', 'CPU cores (precise, per minute)'), color: '--bad' });
  if (M.gpuWarn !== null) tempS.push({ key: 'gpuT', label: T('顯卡溫度', 'GPU temp'), color: '--gpu' });
  drawTemp = liveChart(nc, T('最近 10 分鐘：溫度', 'Last 10 minutes: temperature'), T('開著這一頁時才有；關掉再開會重新累積。', 'Collected while this page is open; starts over when reopened.'),
    tempS, { min: 0, max: 120, unit: '°', lines: [{ v: M.cpuWarn, label: T('CPU 警戒線 ', 'CPU limit ') + M.cpuWarn + '°C' }] });
  drawLoad = liveChart(nc, T('最近 10 分鐘：負載', 'Last 10 minutes: load'), T('效能 % 超過 100＝正在加速（Turbo）；在忙時掉很低＝被限速。', 'Performance above 100% = turbo boost; dropping low while busy = throttled.'),
    [{ key: 'cpu', label: T('CPU 負載', 'CPU load'), color: '--load' }, { key: 'perf', label: T('CPU 效能', 'CPU perf'), color: '--perf' },
     { key: 'gpu', label: T('顯卡負載', 'GPU load'), color: '--gpu' }, { key: 'mem', label: T('記憶體已用', 'Memory used'), color: '--ram' }],
    { min: 0, max: () => Math.max(100, Math.ceil(HIST.reduce((a, h) => Math.max(a, h.perf || 0), 0) / 100) * 100), unit: '%' });   // 刻度才會是整數（0、50、100…）
  setCpuRank = rankCard(nr, T('現在最吃 CPU', 'Top CPU now'), T('佔整顆 CPU 的 %，同名程序合併；「平常」是過去 7 天平均，琥珀色＝比平常多很多。', 'Share of the whole CPU, same-name processes combined. "Usual" = 7-day average; amber = much more than usual.'), 'cpu');
  setRamRank = rankCard(nr, T('現在最吃記憶體', 'Top memory now'), T('同名程序合併；「平常」是過去 7 天開著時的平均，琥珀色＝比平常多很多（可能越吃越多）。', 'Same-name processes combined. "Usual" = 7-day average while running; amber = much more than usual (may be growing).'), 'ram');
}

function renderNow() {
  if (!nowBuilt) buildNow();
  if (!LIVE || !L) return;
  // 診斷
  const dg = diagnose(L), lvl = dg.some(x => x.lvl === 'bad') ? 'bad' : dg.some(x => x.lvl === 'warn') ? 'warn' : '';
  const box = pgNow.querySelector('.diag'); box.className = 'diag' + (lvl ? ' ' + lvl : '');
  box.querySelector('h2').textContent = lvl === 'bad' ? T('⚠ 有狀況', '⚠ Something is wrong') : lvl === 'warn' ? T('要注意', 'Keep an eye on it') : T('✓ 一切正常', '✓ All good');
  const ul = box.querySelector('ul'); ul.textContent = '';
  dg.forEach(x => { const li = document.createElement('li'); li.textContent = x.text; ul.appendChild(li); });
  ul.hidden = !dg.length;
  box.querySelector('.t').textContent = L.t + T(' 更新 · 每 2 秒 · ', ' · every 2 s · ') + (L.ac ? T('插電', 'plugged in') : T('用電池（效能低是正常省電，不算限速）', 'on battery (low performance is normal power saving)'));
  // 數字格：格子組成變了（例如獨顯醒來）才重建，平常原地更新
  const el = pgNow.querySelector('#ntiles'), ts = nowTiles(L);
  if (el.dataset.keys !== ts.map(x => x.k).join()) {
    el.textContent = ''; el.dataset.keys = ts.map(x => x.k).join();
    ts.forEach(x => { const d = document.createElement('div'); d.className = 'ntile'; d.tabIndex = 0; d.dataset.k = x.k;
      d.innerHTML = '<div class="k"></div><div class="v"></div><div class="d"></div>'; tipCard(d, () => d._tip); el.appendChild(d); });
  }
  ts.forEach((x, i) => { const d = el.children[i]; d.className = 'ntile' + (x.cls ? ' ' + x.cls : ''); d._tip = x.tip;
    d.children[0].textContent = x.label; d.children[1].textContent = x.v;
    if (x.unit) { const s = document.createElement('small'); s.textContent = x.unit; d.children[1].appendChild(s); }
    d.children[2].textContent = x.d; });
  drawTemp(); drawLoad();
  setCpuRank(L.topCpu); setRamRank(L.topRam);
}

// 每 2 秒要一次；在「歷史」分頁或視窗看不到時改 30 秒一次（只是讓伺服器知道網頁還開著）
let pollTimer = null, polling = false;
async function poll() {
  clearTimeout(pollTimer); if (polling) return; polling = true;
  try {
    const r = await fetch('live', { cache: 'no-store' });
    if (!r.ok) throw new Error(r.status);
    L = await r.json(); fails = 0;
    const used = Math.round((L.memTotal - L.memFree) * 100 / L.memTotal);
    HIST.push({ ts: Date.now(), cpu: L.cpu, perf: L.perf, cpuT: L.cpuT, core: L.core, gpuT: L.nv ? L.nv.temp : null, gpu: L.nv ? L.nv.load : L.gpuLoad, mem: used });
    while (HIST.length && HIST[0].ts < Date.now() - KEEP) HIST.shift();
    if (nowBuilt) pgNow.querySelector('.stopped').hidden = true;
    if (tab === 'now') renderNow();
  } catch (e) {
    if (++fails >= 3 && nowBuilt) pgNow.querySelector('.stopped').hidden = false;
  }
  polling = false;
  pollTimer = setTimeout(poll, tab === 'now' && !document.hidden ? 2000 : 30000);
}
document.addEventListener('visibilitychange', () => { if (!document.hidden && tab === 'now' && LIVE) poll(); });
window.addEventListener('resize', () => { if (tab === 'now' && drawTemp) { drawTemp(); drawLoad(); } });

// ================= 分頁 =================
const tabsEl = document.getElementById('tabs');
[['now', T('現在', 'Now')], ['hist', T('歷史', 'History')]].forEach(([k, lab]) => {
  const b = document.createElement('button'); b.textContent = lab; b.dataset.k = k; b.setAttribute('role', 'tab');
  b.onclick = () => setTab(k); tabsEl.appendChild(b); });
function setTab(k) {
  tab = k; tcHide();
  [...tabsEl.children].forEach(b => { b.classList.toggle('on', b.dataset.k === k); b.setAttribute('aria-selected', b.dataset.k === k); });
  pgNow.hidden = k !== 'now'; pgHist.hidden = k !== 'hist';
  history.replaceState(null, '', k === 'hist' ? '#history' : '#now');
  if (k === 'hist') render();   // 藏起來時畫布寬度是 0，切過來才畫
  else { renderNow(); if (LIVE) poll(); }
}
// 從捷徑打開預設「現在」；直接開存下來的檔案預設「歷史」；網址帶 #history／#now 就照它
setTab(location.hash === '#history' ? 'hist' : location.hash === '#now' ? 'now' : LIVE ? 'now' : 'hist');
</script>
</body>
</html>
'@
$html = $html.Replace('__LANG__', $(if ($script:RigLang -eq 'zh') { 'zh-Hant-TW' } else { 'en' })).
              Replace('__TITLE__', (L '機醫 RigDoc' 'RigDoc')).
              Replace('__DATA__', $json)
[IO.File]::WriteAllText($out, $html, (New-Object Text.UTF8Encoding $false))
if (-not $NoOpen) { Start-Process $out }
$out
