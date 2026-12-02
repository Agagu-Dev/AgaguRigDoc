# 歷史圖表：把最近 30 天的記錄做成一個本機網頁（logs\report.html）並用預設瀏覽器打開。
# 網頁不連網、不載入任何外部檔案，資料只在這台電腦上。不需要系統管理員。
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
$cols = 'CPU_C', 'GPU_C', 'SSD_C', 'CPU_Load', 'GPU_Load', 'CPU_Perf', 'TZ_Limit', 'FreeRAM_MB', 'AC', 'CPU_Core'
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
$json = '{"meta":' + (($meta | ConvertTo-Json -Compress) -replace '</', '<\/') + ',"d":' + $dataJson + '}'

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
.tip { position:absolute; pointer-events:none; background:var(--fg); color:var(--bg); font-size:12px; padding:6px 8px; border-radius:6px; white-space:nowrap; display:none; z-index:2; }
.empty { color:var(--muted); padding:40px 0; text-align:center; }
footer { color:var(--muted); font-size:12px; margin-top:20px; }
</style>
</head>
<body>
<main>
  <h1 id="h1"></h1>
  <div class="sub" id="sub"></div>
  <div class="bar" id="ranges"></div>
  <div class="tiles" id="tiles"></div>
  <div id="charts"></div>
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
// 內顯電腦：舊記錄沒有 CPU_C，但 GPU_C 就是同一個溫度區，拿來補
if (M.gpuWarn === null) D.CPU_C = D.CPU_C.map((v, i) => v === null ? D.GPU_C[i] : v);

document.title = T('機醫 RigDoc 歷史圖表', 'RigDoc history');
document.getElementById('h1').textContent = T('機醫 RigDoc 歷史圖表', 'RigDoc history');
document.getElementById('sub').textContent =
  (M.model ? M.model + ' · ' : '') + T('產生於 ', 'Generated ') + M.generated + ' · v' + M.version;
document.getElementById('foot').textContent = T(
  '這個網頁只在你的電腦上，不連網、不上傳任何資料。資料來源：RigDoc\\logs\\temps-年-月.csv。灰色斷開處＝關機或睡眠。',
  'This page stays on your PC: no network access, nothing is uploaded. Source: RigDoc\\logs\\temps-YYYY-MM.csv. Gaps = powered off or asleep.');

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
  card.innerHTML = '<h2></h2><div class="note"></div><div class="legend"></div><div class="wrap"><canvas></canvas><div class="tip"></div></div>';
  card.querySelector('h2').textContent = title;
  card.querySelector('.note').textContent = note || '';
  const lg = card.querySelector('.legend');
  series.forEach(s => { const sp = document.createElement('span'); sp.innerHTML = '<i></i>'; sp.firstChild.style.background = css(s.color); sp.append(s.label); lg.appendChild(sp); });
  (opts.lines || []).forEach(l => { const sp = document.createElement('span'); sp.innerHTML = '<i></i>'; sp.firstChild.style.background = css('--bad'); sp.append(l.label); lg.appendChild(sp); });
  document.getElementById('charts').appendChild(card);
  const cv = card.querySelector('canvas'), tip = card.querySelector('.tip');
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
    if (mx < pad.l || r.i1 <= r.i0) { tip.style.display = 'none'; draw(); return; }
    const t = r.start + (mx - pad.l) / (geo.W - pad.l - pad.r) * (r.end - r.start);
    let best = -1, bd = Infinity;
    let lo = r.i0, hi = r.i1 - 1;
    while (lo <= hi) { const m = (lo + hi) >> 1; if (D.t[m] < t) lo = m + 1; else hi = m - 1; }
    [lo - 1, lo].forEach(i => { if (i >= r.i0 && i < r.i1 && Math.abs(D.t[i] - t) < bd) { bd = Math.abs(D.t[i] - t); best = i; } });
    if (best < 0 || bd > 15 * 60) { tip.style.display = 'none'; draw(mx); return; }
    const parts = [fmtTime(D.t[best])];
    series.forEach(s => { let v = D[s.col][best]; if (v !== null && s.scale) v = v * s.scale; parts.push(s.label + ': ' + (v === null ? '-' : (Math.round(v * 10) / 10) + (opts.unit || ''))); });
    if (throttled(best)) parts.push(T('⚠ 被限速', '⚠ throttled'));
    if (opts.top && D[opts.top][best]) {   // 那一分鐘最吃 CPU／記憶體的前三名
      parts.push(opts.top === 'Top_RAM' ? T('最吃記憶體：', 'Top memory:') : T('最吃 CPU：', 'Top CPU:'));
      D[opts.top][best].split('|').forEach(e => { const k = e.lastIndexOf(':'); const v = +e.slice(k + 1);
        parts.push('  ' + e.slice(0, k) + '  ' + (opts.top === 'Top_RAM' ? (v >= 1024 ? (v / 1024).toFixed(1) + ' GB' : v + ' MB') : v + '%')); });
    }
    tip.innerHTML = ''; parts.forEach((p, k) => { if (k) tip.appendChild(document.createElement('br')); tip.append(p); });
    tip.style.display = 'block';
    const tx = Math.min(mx + 12, geo.W - tip.offsetWidth - 4); tip.style.left = Math.max(0, tx) + 'px'; tip.style.top = '6px';
    draw(mx);
  });
  cv.addEventListener('mouseleave', () => { tip.style.display = 'none'; draw(); });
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
  chart(T('可用記憶體', 'Free memory'), T('越低越吃緊；長時間低於警戒線才需要加記憶體。滑鼠移上去可看那一分鐘最吃記憶體的程式。', 'Lower means tighter; only consider more RAM if it stays below the line for long. Hover to see the top memory users at that minute.'),
        [{ col: 'FreeRAM_MB', label: T('可用', 'Free'), color: '--ram', scale: 1 / 1024 }],
        { min: 0, max: Math.max(1, Math.ceil(M.totalRamMB / 1024)), unit: 'G', lines: [{ v: M.ramLow / 1024, label: T('警戒線 ', 'Limit ') + M.ramLow + ' MB' }], top: 'Top_RAM' });
}
render();
</script>
</body>
</html>
'@
$html = $html.Replace('__LANG__', $(if ($script:RigLang -eq 'zh') { 'zh-Hant-TW' } else { 'en' })).
              Replace('__TITLE__', (L '機醫 RigDoc 歷史圖表' 'RigDoc history')).
              Replace('__DATA__', $json)
[IO.File]::WriteAllText($out, $html, (New-Object Text.UTF8Encoding $false))
if (-not $NoOpen) { Start-Process $out }
$out
