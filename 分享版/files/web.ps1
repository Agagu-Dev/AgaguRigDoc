# 機醫 RigDoc 主畫面：在本機開一個只給自己用的小網頁伺服器，用預設瀏覽器打開，分頁顯示「現在」和「歷史」。
# 桌面捷徑「機醫 RigDoc」執行這個檔。不需要系統管理員。
#   ・只聽 localhost，網址帶一次性代碼，並檢查 Host 標頭：別台電腦、別的網站都讀不到
#   ・已經開著時再點捷徑：不另開伺服器，直接用瀏覽器打開同一個網址
#   ・網頁關掉 $IdleSeconds 秒（預設 3 分鐘）沒有人來要資料，就自己結束，不會一直留在背景
#   -NoOpen      ：不打開瀏覽器（測試用）
#   -IdleSeconds ：沒人連線多久後結束
param([switch]$NoOpen, [int]$IdleSeconds = 180)
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'lang.ps1')
$logDir = Join-Path $PSScriptRoot 'logs'
New-Item -ItemType Directory -Force $logDir | Out-Null
$stateFile = Join-Path $logDir 'web.json'

# ===== 已經開著：直接打開同一個網址 =====
if (Test-Path $stateFile) {
    $s = Get-Content $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($s.Port -and $s.Token -and (Get-Process -Id $s.Pid -ErrorAction SilentlyContinue)) {
        $url = "http://localhost:$($s.Port)/$($s.Token)/"
        try {
            $r = Invoke-WebRequest "${url}ping" -UseBasicParsing -TimeoutSec 5
            if ($r.Content -eq 'ok') { if (-not $NoOpen) { Start-Process $url }; $url; return }
        } catch { }
    }
}

# ===== 開伺服器：找一個沒人用的埠，只聽 localhost =====
$listener = $null
for ($try = 0; $try -lt 5 -and -not $listener; $try++) {
    $probe = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
    $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
    $l = New-Object Net.HttpListener
    $l.Prefixes.Add("http://localhost:$port/"); $l.Prefixes.Add("http://127.0.0.1:$port/")
    try { $l.Start(); $listener = $l } catch { }
}
if (-not $listener) { Write-Host (L '開不了本機網頁伺服器' 'Could not start the local web server') -ForegroundColor Red; exit 1 }
$token = [guid]::NewGuid().ToString('N')
$url = "http://localhost:$port/$token/"
$json = [ordered]@{ Port = $port; Token = $token; Pid = $PID } | ConvertTo-Json -Compress
[IO.File]::WriteAllText("$stateFile.tmp", $json, (New-Object Text.UTF8Encoding $false))
Move-Item "$stateFile.tmp" $stateFile -Force

# ===== 即時資料（跟上一次要資料時比差值，所以第一次要在開伺服器時先取一份）=====
$smi   = 'C:\Windows\System32\nvidia-smi.exe'
$hasNv = Test-Path $smi
. (Join-Path $PSScriptRoot 'gpu-state.ps1')
. (Join-Path $PSScriptRoot 'top-procs.ps1')
$nvIds   = if ($hasNv) { Get-NvidiaIds } else { @() }
$gpuName = (Get-CimInstance Win32_VideoController | Select-Object -First 1).Name
$baseMHz = (Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed
# CPU 負載與「CPU 效能 %」：讀原始計數器、跟上一次的差值自己算（同 claude-skill\rigdoc\summary.ps1）。
# 效能 % = 實際速度 ÷ 基礎時脈，跟工作管理員「速度」同源，被限速時會卡在 20% 左右
function Get-CpuRaw {
    @{ T = Get-CimInstance Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
       P = Get-CimInstance Win32_PerfRawData_Counters_ProcessorInformation -Filter "Name='_Total'" }
}
$script:prev = Get-CpuRaw; $script:prevProcs = Get-ProcSnapshot; $script:prevGpu = Get-GpuEngineRaw
$script:sw = [Diagnostics.Stopwatch]::StartNew()

function Get-Live {
    $raw = Get-CpuRaw; $p = $script:prev
    $cpu = $null; $perf = $null
    $dt = $raw.T.Timestamp_Sys100NS - $p.T.Timestamp_Sys100NS
    if ($dt -gt 0) { $cpu = [math]::Max(0, [math]::Round(100 * (1 - ($raw.T.PercentProcessorTime - $p.T.PercentProcessorTime) / $dt))) }
    $dB = $raw.P.PercentProcessorPerformance_Base - $p.P.PercentProcessorPerformance_Base
    if ($dB -gt 0) { $perf = [math]::Round(($raw.P.PercentProcessorPerformance - $p.P.PercentProcessorPerformance) / $dB) }
    $script:prev = $raw
    $os   = Get-CimInstance Win32_OperatingSystem
    $tot  = [math]::Round($os.TotalVisibleMemorySize / 1KB); $free = [math]::Round($os.FreePhysicalMemory / 1KB)
    $dk   = Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'"
    # CPU 溫度：Windows 溫度區（主機板量的 CPU 附近溫度），取最高值；主機板降頻：100＝沒限制
    $tzs  = @(Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation)
    $cpuT = ($tzs | ForEach-Object { [int]$_.Temperature - 273 } | Where-Object { $_ -gt 0 -and $_ -lt 125 } | Measure-Object -Maximum).Maximum
    $tzLimit = ($tzs | Where-Object { $_.PercentPassiveLimit -gt 0 } | Measure-Object PercentPassiveLimit -Minimum).Minimum
    # 插電：桌機沒有電池，視為插電（同 log-temps.ps1）
    $bs = Get-CimInstance -Namespace root/wmi BatteryStatus | Select-Object -First 1
    $ac = if ($bs) { [bool]$bs.PowerOnline } else { $true }
    # NVIDIA 獨顯：休眠時不呼叫 nvidia-smi（一呼叫就會把它叫醒、耗電），見 gpu-state.ps1
    $nv = $null
    $nvSleep = [bool]($nvIds.Count -and (Get-NvidiaPower $nvIds) -eq 'sleep')
    if ($hasNv -and -not $nvSleep) {
        $g = & $smi --query-gpu=name,temperature.gpu,utilization.gpu,memory.used,memory.total,power.draw --format=csv,noheader,nounits
        if ($g) {
            $f = @(@($g)[0].Split(',') | ForEach-Object { $_.Trim() })
            $num = { param($v) if ("$v" -match '^-?\d+(\.\d+)?$') { [double]$v } else { $null } }
            $nv = [ordered]@{ name = $f[0]; temp = & $num $f[1]; load = & $num $f[2]; vramUsed = & $num $f[3]; vramTotal = & $num $f[4]; watt = & $num $f[5] }
        }
    }
    # 內顯（或獨顯休眠時正在用的內顯）負載：3D 引擎這段時間的平均
    $curGpu = Get-GpuEngineRaw
    $gU = Get-GpuLoad $script:prevGpu $curGpu; $script:prevGpu = $curGpu
    # SSD 溫度、精準核心溫度：要 SYSTEM／系統管理員才讀得到，取背景記錄的最後一筆
    $ssd = $null; $core = $null; $at = $null
    $csv = Get-ChildItem $logDir -Filter 'temps-*.csv' | Sort-Object Name | Select-Object -Last 1
    if ($csv) {
        $last = (Get-Content $csv.FullName -Tail 1 -Encoding UTF8).Split(',')
        $at = $last[0]
        if ($last[1] -match '^\d+$') { $ssd = [int]$last[1] }
        if ($last.Count -ge 14 -and $last[13] -match '^\d+$') { $core = [int]$last[13] }
    }
    # 誰在吃：跟上一次的程式清單比 CPU 時間差；同名程序合併（瀏覽器分頁等）
    $procs = Get-ProcSnapshot
    $byCpu = Get-CpuByApp $script:prevProcs $procs $script:sw.Elapsed.TotalSeconds
    $byRam = Get-RamByApp $procs
    $script:prevProcs = $procs; $script:sw.Restart()
    # 前 8 名，每筆 [名稱, 數值]；一筆一個陣列輸出，外面再用 @() 收，只有一筆或沒有時 JSON 才仍是陣列
    $top = { param($by, [double]$min) $by.Keys | Where-Object { $by[$_] -ge $min } | Sort-Object { $by[$_] } -Descending |
             Select-Object -First 8 | ForEach-Object { , @($_, $by[$_]) } }
    [ordered]@{
        t = (Get-Date).ToString('HH:mm:ss')
        cpu = $cpu; perf = $perf; baseMHz = $baseMHz; tzLimit = $tzLimit; cpuT = $cpuT; ac = $ac
        memTotal = $tot; memFree = $free
        disk = [math]::Min(100, [double]$dk.PercentDiskTime); diskR = [math]::Round($dk.DiskReadBytesPersec / 1MB, 1); diskW = [math]::Round($dk.DiskWriteBytesPersec / 1MB, 1)
        hasNv = $hasNv; nvSleep = $nvSleep; nv = $nv; gpuName = $gpuName; gpuLoad = $gU
        ssd = $ssd; core = $core; loggedAt = $at
        topCpu = @(& $top $byCpu 0.5); topRam = @(& $top $byRam 50)
    }
}

# ===== 網頁：用 report.ps1 產生（含 30 天歷史資料），1 分鐘內再要就給同一份 =====
$pageFile = Join-Path $logDir 'report.html'
$script:pageAt = [datetime]::MinValue
function Get-Page {
    if (((Get-Date) - $script:pageAt).TotalSeconds -gt 60 -or -not (Test-Path $pageFile)) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'report.ps1') -NoOpen | Out-Null
        $script:pageAt = Get-Date
    }
    [IO.File]::ReadAllBytes($pageFile)
}

function Send($ctx, [int]$code, [string]$type, [byte[]]$body) {
    try {
        $res = $ctx.Response
        $res.StatusCode = $code; $res.ContentType = $type
        $res.Headers['Cache-Control'] = 'no-store'; $res.Headers['X-Content-Type-Options'] = 'nosniff'
        $res.Headers['Referrer-Policy'] = 'no-referrer'
        $res.ContentLength64 = $body.Length
        $res.OutputStream.Write($body, 0, $body.Length)
        $res.Close()
    } catch { }   # 瀏覽器中途關掉連線，不用管
}
$utf8 = New-Object Text.UTF8Encoding $false
$okHosts = "localhost:$port", "127.0.0.1:$port"
$okOrigins = "http://localhost:$port", "http://127.0.0.1:$port"

# ===== 多台設備（「設備」分頁）：見 sync.ps1。網頁按按鈕才會連中繼，沒加入群組就完全不連網 =====
. (Join-Path $PSScriptRoot 'sync.ps1')
function Send-Json($ctx, $obj) { Send $ctx 200 'application/json; charset=utf-8' $utf8.GetBytes(($obj | ConvertTo-Json -Compress)) }
function Invoke-SyncPost($ctx, [string]$action) {
    # 只收同一個網頁送來的（Origin 一定要是本機這個埠），擋掉別的網站偷送表單
    if ($okOrigins -notcontains $ctx.Request.Headers['Origin']) { Send $ctx 403 'text/plain' $utf8.GetBytes('forbidden'); return }
    if ($ctx.Request.ContentLength64 -gt 10KB) { Send $ctx 413 'text/plain' $utf8.GetBytes('too large'); return }
    $body = (New-Object IO.StreamReader $ctx.Request.InputStream, $utf8).ReadToEnd()
    $in = try { $body | ConvertFrom-Json } catch { $null }
    try {
        $res = switch ($action) {
            'create'  { @{ ok = $true; code = (New-SyncGroup $in.name) } }
            'join'    { @{ ok = $true; devices = (Join-SyncGroup $in.code $in.name ([bool]$in.share)) } }
            'options' { Set-SyncOptions $in.name $(if ($null -ne $in.share) { [bool]$in.share } else { $null }); @{ ok = $true } }
            'update'  { Update-SyncNow; @{ ok = $true } }
            'leave'   { @{ ok = $true; relayDeleted = (Exit-SyncGroup) } }
            default   { @{ ok = $false; error = 'unknown action' } }
        }
        Send-Json $ctx $res
    } catch { Send-Json $ctx @{ ok = $false; error = "$($_.Exception.Message)" } }
}

if (-not $NoOpen) { Start-Process $url }
$url
$last = Get-Date
try {
    while ($true) {
        $task = $listener.GetContextAsync()
        while (-not $task.Wait(1000)) {
            if (((Get-Date) - $last).TotalSeconds -gt $IdleSeconds) { return }
        }
        $ctx = $task.Result
        $req = $ctx.Request
        $path = $req.Url.AbsolutePath
        # 只回應帶對代碼、Host 是本機的請求（擋掉 DNS rebinding 和其他網站）；POST 只有設備分頁的按鈕用
        if ($req.HttpMethod -notin 'GET', 'POST' -or $okHosts -notcontains $req.Headers['Host'] -or -not $path.StartsWith("/$token")) {
            Send $ctx 404 'text/plain' $utf8.GetBytes('not found'); continue
        }
        $last = Get-Date
        $sub = $path.Substring($token.Length + 1)
        if ($req.HttpMethod -eq 'POST') {
            if ($sub -match '^/sync/(\w+)$') { Invoke-SyncPost $ctx $Matches[1] } else { Send $ctx 404 'text/plain' $utf8.GetBytes('not found') }
            continue
        }
        switch -regex ($sub) {
            '^$'      { $ctx.Response.Redirect($url); $ctx.Response.Close(); break }
            '^/$'     { Send $ctx 200 'text/html; charset=utf-8' (Get-Page); break }
            '^/live$' { Send $ctx 200 'application/json; charset=utf-8' $utf8.GetBytes((Get-Live | ConvertTo-Json -Compress -Depth 4)); break }
            '^/ping$' { Send $ctx 200 'text/plain' $utf8.GetBytes('ok'); break }
            # 設備：狀態＋別台清單（超過 10 分鐘沒下載才連中繼；?refresh=1 強制）
            '^/sync$' { Update-SyncPeers $(if ($req.QueryString['refresh']) { 0 } else { 10 }); Send $ctx 200 'application/json; charset=utf-8' $utf8.GetBytes((Get-SyncStateJson)); break }
            '^/peer/([0-9a-f]{32})$' {
                $b = Get-PeerBytes $Matches[1]
                if ($b) { Send $ctx 200 'application/json; charset=utf-8' $b } else { Send $ctx 404 'text/plain' $utf8.GetBytes('not found') }
                break }
            default   { Send $ctx 404 'text/plain' $utf8.GetBytes('not found') }
        }
    }
} finally {
    $listener.Stop(); $listener.Close()
    $s = Get-Content $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($s.Token -eq $token) { Remove-Item $stateFile -ErrorAction SilentlyContinue }
}
