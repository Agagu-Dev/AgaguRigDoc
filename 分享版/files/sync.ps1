# 機醫 RigDoc 多台設備同步（函式庫，給 web.ps1、alert-check.ps1、uninstall.ps1 dot-source）。
# 預設不上傳任何東西；只有在網頁「設備」分頁建立或加入群組後才會上傳。
#
# 運作方式：
#   ・配對碼：16 個字（例 k7mq-x4pd-9rtw-h2fn），不用 0／o／1／l／i 這些容易看錯的字，輸入不分大小寫
#   ・群組 id ＝配對碼的 SHA-256（中繼只看得到這個）；加密金鑰＝配對碼經 PBKDF2 算出，只在使用者電腦上
#   ・上傳的是最近 30 天的記錄摘要（跟歷史分頁同一份資料）：先 gzip、再 AES-256-CBC 加密、再用 HMAC-SHA256 簽章，
#     中繼看不懂、也改不了（改了這邊會驗不過）
#   ・每天在報告時間上傳一次（alert-check.ps1 呼叫 Invoke-SyncAuto），開網頁看設備時才下載別台的
#   ・設定存在 logs\sync.json，配對碼和設備金鑰用 Windows DPAPI 加密（只有這個 Windows 帳號解得開）
# 中繼網址：預設 $SyncDefaultUrl；安裝資料夾放 sync-url.txt 可以改用自己架的（cloud\rigdoc-sync）

$script:SyncDefaultUrl = 'https://rigdoc-sync.agagu.workers.dev'
$script:SyncRoot   = $PSScriptRoot
$script:SyncLogDir = Join-Path $PSScriptRoot 'logs'
$script:SyncFile   = Join-Path $script:SyncLogDir 'sync.json'
$script:PeerDir    = Join-Path $script:SyncLogDir 'peers'
$script:SyncAlpha  = '23456789abcdefghjkmnpqrstuvwxyz'   # 31 個字：去掉 0 o 1 l i
$script:SyncCodeLen = 16                                 # 16 × log2(31) ≈ 79 位元
$script:SyncUploadHours = 20                             # 超過這麼久沒上傳，背景檢查就補傳（報告時間設成 off 的人也會更新）
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
if (-not (Get-Command L -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'lang.ps1') }

function Get-SyncUrl {
    $f = Join-Path $script:SyncRoot 'sync-url.txt'
    $u = if (Test-Path $f) { "$(Get-Content $f -TotalCount 1 -Encoding UTF8)".Trim() } else { '' }
    if (-not $u) { $u = $script:SyncDefaultUrl }
    $u.TrimEnd('/')
}

# ===== 配對碼 =====
function Get-RandomBytes([int]$n) { $b = New-Object byte[] $n; $r = New-Object Security.Cryptography.RNGCryptoServiceProvider; $r.GetBytes($b); $r.Dispose(); , $b }
function ConvertTo-Hex([byte[]]$b) { -join ($b | ForEach-Object { $_.ToString('x2') }) }

# 'k7mq-x4pd-9rtw-h2fn'；用拒絕取樣，每個字出現機率一樣
function New-SyncCode {
    $chars = New-Object Collections.Generic.List[char]
    while ($chars.Count -lt $script:SyncCodeLen) {
        foreach ($b in (Get-RandomBytes 32)) {
            if ($b -lt 248 -and $chars.Count -lt $script:SyncCodeLen) { $chars.Add($script:SyncAlpha[$b % 31]) }
        }
    }
    $s = -join $chars
    ($s.Substring(0, 4), $s.Substring(4, 4), $s.Substring(8, 4), $s.Substring(12, 4)) -join '-'
}

# 使用者輸入的配對碼 → 標準格式；不合法回 $null。大小寫、空白、破折號都不管
function ConvertTo-SyncCode([string]$s) {
    $c = ($s.ToLowerInvariant() -replace '[\s\-_]', '')
    if ($c.Length -ne $script:SyncCodeLen) { return $null }
    foreach ($ch in $c.ToCharArray()) { if ($script:SyncAlpha.IndexOf($ch) -lt 0) { return $null } }
    ($c.Substring(0, 4), $c.Substring(4, 4), $c.Substring(8, 4), $c.Substring(12, 4)) -join '-'
}

# 配對碼 → 群組 id（給中繼看）、加密金鑰、簽章金鑰（不離開這台電腦）
function Get-SyncKeys([string]$code) {
    $plain = $code -replace '-', ''
    $sha = [Security.Cryptography.SHA256]::Create()
    $gid = (ConvertTo-Hex $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("rigdoc-group-v1:$plain"))).Substring(0, 32)
    $kdf = New-Object Security.Cryptography.Rfc2898DeriveBytes ([Text.Encoding]::UTF8.GetBytes($plain)), ([Text.Encoding]::UTF8.GetBytes('rigdoc-key-v1')), 100000, ([Security.Cryptography.HashAlgorithmName]::SHA256)
    $k = $kdf.GetBytes(64); $kdf.Dispose()
    @{ Gid = $gid; Enc = [byte[]]$k[0..31]; Mac = [byte[]]$k[32..63] }
}

# ===== 加密格式：'RD1'(3) ＋ IV(16) ＋ AES-256-CBC 密文 ＋ HMAC-SHA256(32，簽前面全部) =====
function Protect-SyncData([byte[]]$plain, $keys) {
    $ms = New-Object IO.MemoryStream
    $gz = New-Object IO.Compression.GZipStream $ms, ([IO.Compression.CompressionMode]::Compress)
    $gz.Write($plain, 0, $plain.Length); $gz.Close()
    $zipped = $ms.ToArray()
    $aes = [Security.Cryptography.Aes]::Create(); $aes.Key = $keys.Enc; $aes.GenerateIV()
    $ct = $aes.CreateEncryptor().TransformFinalBlock($zipped, 0, $zipped.Length)
    # 用 MemoryStream 接起來（PowerShell 的陣列 + 會變成 object[]，又慢型別又不對）
    $out = New-Object IO.MemoryStream
    $out.Write([byte[]](0x52, 0x44, 0x31), 0, 3); $out.Write($aes.IV, 0, 16); $out.Write($ct, 0, $ct.Length)
    $aes.Dispose()
    $h = New-Object Security.Cryptography.HMACSHA256 (, $keys.Mac)
    $mac = $h.ComputeHash($out.GetBuffer(), 0, [int]$out.Length)
    $out.Write($mac, 0, 32)
    , $out.ToArray()
}

# 驗不過（配對碼不對、資料被改過）就丟例外
function Unprotect-SyncData([byte[]]$blob, $keys) {
    if ($blob.Length -lt 3 + 16 + 16 + 32 -or $blob[0] -ne 0x52 -or $blob[1] -ne 0x44 -or $blob[2] -ne 0x31) { throw 'bad format' }
    $n = $blob.Length - 32
    $h = New-Object Security.Cryptography.HMACSHA256 (, $keys.Mac)
    $mac = $h.ComputeHash($blob, 0, $n)
    $diff = 0; for ($i = 0; $i -lt 32; $i++) { $diff = $diff -bor ($mac[$i] -bxor $blob[$n + $i]) }   # 固定時間比對
    if ($diff) { throw 'bad signature' }
    $aes = [Security.Cryptography.Aes]::Create(); $aes.Key = $keys.Enc; $aes.IV = [byte[]]$blob[3..18]
    $zipped = $aes.CreateDecryptor().TransformFinalBlock($blob, 19, $n - 19); $aes.Dispose()
    $gz = New-Object IO.Compression.GZipStream (New-Object IO.MemoryStream (, $zipped)), ([IO.Compression.CompressionMode]::Decompress)
    $out = New-Object IO.MemoryStream; $gz.CopyTo($out); $gz.Close()
    , $out.ToArray()
}

# ===== 本機設定（logs\sync.json），配對碼與設備金鑰用 DPAPI 保護 =====
# 直接用 .NET 的 ProtectedData，不用 ConvertTo-SecureString：從 PowerShell 7 開出來的 5.1 會載入錯版本的模組而失敗
Add-Type -AssemblyName System.Security
$script:DpapiEntropy = [Text.Encoding]::UTF8.GetBytes('RigDoc-sync-v1')
function Protect-Local([string]$s) {
    [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($s), $script:DpapiEntropy, 'CurrentUser'))
}
function Unprotect-Local([string]$s) {
    [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($s), $script:DpapiEntropy, 'CurrentUser'))
}
function Get-SyncConfig {
    if (-not (Test-Path $script:SyncFile)) { return $null }
    try {
        $c = Get-Content $script:SyncFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $code = Unprotect-Local $c.Code; $dk = Unprotect-Local $c.DeviceKey
        if (-not (ConvertTo-SyncCode $code) -or $dk -notmatch '^[0-9a-f]{64}$') { return $null }
        [pscustomobject]@{ Code = $code; DeviceId = $c.DeviceId; DeviceKey = $dk; Name = $c.Name; Share = [bool]$c.Share
                           LastUpload = $c.LastUpload; LastPull = $c.LastPull; LastError = $c.LastError }
    } catch { $null }   # 別的 Windows 帳號（DPAPI 解不開）或檔案壞了：當作沒加入
}
function Save-SyncConfig($c) {
    New-Item -ItemType Directory -Force $script:SyncLogDir | Out-Null
    $o = [ordered]@{ Version = 1; Code = (Protect-Local $c.Code); DeviceId = $c.DeviceId; DeviceKey = (Protect-Local $c.DeviceKey)
                     Name = $c.Name; Share = [bool]$c.Share; LastUpload = $c.LastUpload; LastPull = $c.LastPull; LastError = $c.LastError }
    [IO.File]::WriteAllText("$($script:SyncFile).tmp", ($o | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
    Move-Item "$($script:SyncFile).tmp" $script:SyncFile -Force
}
# 設備名稱：去掉控制字元與會破壞 JSON／畫面的字，最長 30 字；空的用電腦名稱
function ConvertTo-DeviceName([string]$n) {
    $n = ($n -replace '[\x00-\x1f"\\<>]', '').Trim()
    if ($n.Length -gt 30) { $n = $n.Substring(0, 30) }
    if (-not $n) { $n = $env:COMPUTERNAME }
    $n
}

# ===== 連中繼 =====
function Invoke-Relay([string]$method, [string]$path, [byte[]]$body, [string]$devKey) {
    $rq = [Net.HttpWebRequest]::Create((Get-SyncUrl) + $path)
    $rq.Method = $method; $rq.Timeout = 30000; $rq.ReadWriteTimeout = 30000
    $rq.UserAgent = 'RigDoc'
    if ($devKey) { $rq.Headers['X-Device-Key'] = $devKey }
    if ($body) { $rq.ContentType = 'application/octet-stream'; $rq.ContentLength = $body.Length; $s = $rq.GetRequestStream(); $s.Write($body, 0, $body.Length); $s.Close() }
    elseif ($method -in 'PUT', 'DELETE') { $rq.ContentLength = 0 }
    try {
        $rs = $rq.GetResponse()
        $ms = New-Object IO.MemoryStream; $rs.GetResponseStream().CopyTo($ms); $rs.Close()
        @{ Status = 200; Body = $ms.ToArray() }
    } catch [Net.WebException] {
        if ($_.Exception.Response) { @{ Status = [int]$_.Exception.Response.StatusCode; Body = $null } }
        else { throw (L "連不到同步中繼：$($_.Exception.Message)" "Cannot reach the sync relay: $($_.Exception.Message)") }
    }
}

# ===== 上傳這台 =====
# 跟歷史分頁同一份資料（report.ps1 -DataOnly），外面包一層設備名稱與時間
function Get-SharePayload($c) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:SyncRoot 'report.ps1') -DataOnly | Out-Null
    $data = [IO.File]::ReadAllText((Join-Path $script:SyncLogDir 'share-data.json'), [Text.Encoding]::UTF8)
    $head = [ordered]@{ v = 1; id = $c.DeviceId; name = $c.Name; updated = (Get-Date).ToString('yyyy-MM-dd HH:mm') } | ConvertTo-Json -Compress
    [Text.Encoding]::UTF8.GetBytes($head.TrimEnd('}') + ',"data":' + $data + '}')
}
function Send-SyncData($c) {
    $keys = Get-SyncKeys $c.Code
    $blob = Protect-SyncData (Get-SharePayload $c) $keys
    $r = Invoke-Relay 'PUT' "/v1/g/$($keys.Gid)/$($c.DeviceId)" $blob $c.DeviceKey
    if ($r.Status -ne 200) { throw (L "上傳失敗（$($r.Status)）" "Upload failed ($($r.Status))") }
    $c.LastUpload = (Get-Date).ToString('s')
    $blob.Length
}

# ===== 下載群組裡別台的資料，解密後放 logs\peers\<設備>.json =====
function Receive-SyncData($c) {
    $keys = Get-SyncKeys $c.Code
    $r = Invoke-Relay 'GET' "/v1/g/$($keys.Gid)"
    if ($r.Status -ne 200) { throw (L "讀不到群組（$($r.Status)）" "Cannot read the group ($($r.Status))") }
    $list = @(([Text.Encoding]::UTF8.GetString($r.Body) | ConvertFrom-Json).devices)
    New-Item -ItemType Directory -Force $script:PeerDir | Out-Null
    $seen = @{}; $bad = 0
    foreach ($d in $list) {
        if ($d.id -eq $c.DeviceId -or $d.id -notmatch '^[0-9a-f]{32}$') { continue }
        $f = Join-Path $script:PeerDir "$($d.id).json"
        $seen["$($d.id).json"] = $true
        $stamp = "$f.stamp"   # 中繼上的更新時間沒變就不用再下載
        if ((Test-Path $f) -and (Test-Path $stamp) -and (Get-Content $stamp -Raw) -eq "$($d.updated)") { continue }
        $b = Invoke-Relay 'GET' "/v1/g/$($keys.Gid)/$($d.id)"
        if ($b.Status -eq 404) { $seen.Remove("$($d.id).json"); continue }   # 剛離開（中繼列表還沒更新）→ 本機也當它離開
        if ($b.Status -ne 200) { continue }
        try { $plain = Unprotect-SyncData $b.Body $keys } catch { $bad++; continue }   # 驗不過：不是用同一組配對碼加密的，或被改過
        [IO.File]::WriteAllBytes($f, $plain)
        [IO.File]::WriteAllText($stamp, "$($d.updated)")
    }
    # 已經離開群組（或 90 天沒更新被中繼刪掉）的設備，本機也清掉
    Get-ChildItem $script:PeerDir -Filter '*.json' | Where-Object { -not $seen[$_.Name] } | ForEach-Object { Remove-Item $_.FullName, "$($_.FullName).stamp" -ErrorAction SilentlyContinue }
    $c.LastPull = (Get-Date).ToString('s')
    if ($bad) { $c.LastError = (L "有 $bad 台的資料驗證不過，已略過" "Skipped $bad device(s) whose data failed verification") }
    $list.Count
}

# ===== 給網頁和排程用的動作 =====
function New-SyncGroup([string]$name, [bool]$share = $true) {
    if (Get-SyncConfig) { throw (L '這台已經在一個群組裡：要換群組請先按「離開群組」' 'This PC is already in a group: leave it first to join another') }
    $c =[pscustomobject]@{ Code = New-SyncCode; DeviceId = ConvertTo-Hex (Get-RandomBytes 16); DeviceKey = ConvertTo-Hex (Get-RandomBytes 32)
                            Name = ConvertTo-DeviceName $name; Share = $share; LastUpload = $null; LastPull = $null; LastError = $null }
    if ($share) { Send-SyncData $c | Out-Null }
    Save-SyncConfig $c
    $c.Code
}
function Join-SyncGroup([string]$code, [string]$name, [bool]$share = $true) {
    $norm = ConvertTo-SyncCode $code
    if (-not $norm) { throw (L '配對碼格式不對：應該是 16 個英文字母和數字（例 k7mq-x4pd-9rtw-h2fn）' 'Invalid code: it should be 16 letters and digits (e.g. k7mq-x4pd-9rtw-h2fn)') }
    if (Get-SyncConfig) { throw (L '這台已經在一個群組裡：要換群組請先按「離開群組」' 'This PC is already in a group: leave it first to join another') }
    $c = [pscustomobject]@{ Code = $norm; DeviceId = ConvertTo-Hex (Get-RandomBytes 16); DeviceKey = ConvertTo-Hex (Get-RandomBytes 32)
                            Name = ConvertTo-DeviceName $name; Share = $share; LastUpload = $null; LastPull = $null; LastError = $null }
    # 先確認群組存在才動本機資料（Receive-SyncData 會清掉不在群組裡的別台資料）
    $r = Invoke-Relay 'GET' "/v1/g/$((Get-SyncKeys $norm).Gid)"
    $cnt = if ($r.Status -eq 200) { @(([Text.Encoding]::UTF8.GetString($r.Body) | ConvertFrom-Json).devices).Count } else { 0 }
    if ($cnt -eq 0) { throw (L '找不到這個配對碼的群組：請確認代碼，或請對方先在他的電腦按「建立」' 'No group found for this code: check it, or create the group on the other PC first') }
    $n = Receive-SyncData $c
    if ($share) { Send-SyncData $c | Out-Null }
    Save-SyncConfig $c
    $n
}
# 改名或改「要不要分享這台」；不分享時順便刪掉中繼上這台的資料
function Set-SyncOptions([string]$name, $share) {
    $c = Get-SyncConfig; if (-not $c) { throw (L '還沒加入群組' 'Not in a group') }
    if ($name) { $c.Name = ConvertTo-DeviceName $name }
    if ($null -ne $share) {
        $c.Share = [bool]$share
        if (-not $c.Share) { $keys = Get-SyncKeys $c.Code; Invoke-Relay 'DELETE' "/v1/g/$($keys.Gid)/$($c.DeviceId)" $null $c.DeviceKey | Out-Null; $c.LastUpload = $null }
    }
    if ($c.Share) { Send-SyncData $c | Out-Null }
    Save-SyncConfig $c
}
# 離開：刪掉中繼上這台的資料、本機的設定和別台的資料。回傳中繼上有沒有刪成功（沒網路時本機照樣清掉，中繼上的 90 天後自動刪）
function Exit-SyncGroup {
    $c = Get-SyncConfig; $ok = $true
    if ($c -and $c.Share) {
        $keys = Get-SyncKeys $c.Code
        try { $ok = (Invoke-Relay 'DELETE' "/v1/g/$($keys.Gid)/$($c.DeviceId)" $null $c.DeviceKey).Status -eq 200 } catch { $ok = $false }
    }
    Remove-Item $script:SyncFile -ErrorAction SilentlyContinue
    Remove-Item $script:PeerDir -Recurse -Force -ErrorAction SilentlyContinue
    $ok
}
# 手動「立即更新」：上傳（有分享的話）＋下載
function Update-SyncNow {
    $c = Get-SyncConfig; if (-not $c) { throw (L '還沒加入群組' 'Not in a group') }
    $c.LastError = $null
    try { if ($c.Share) { Send-SyncData $c | Out-Null }; Receive-SyncData $c | Out-Null }
    catch { $c.LastError = "$($_.Exception.Message)"; Save-SyncConfig $c; throw }
    Save-SyncConfig $c
}
# 開網頁看設備時：超過 $maxAgeMin 分鐘沒下載才下載。失敗不丟例外（用上次下載的），錯誤記在 LastError
function Update-SyncPeers([int]$maxAgeMin = 10) {
    $c = Get-SyncConfig; if (-not $c) { return }
    $last = $c.LastPull -as [datetime]
    if ($last -and ((Get-Date) - $last).TotalMinutes -lt $maxAgeMin) { return }
    try { Receive-SyncData $c | Out-Null; $c.LastError = $null } catch { $c.LastError = "$($_.Exception.Message)" }
    Save-SyncConfig $c
}
# 背景排程（alert-check.ps1）：剛寫完報告（-Force）或超過 $SyncUploadHours 小時沒上傳就上傳
function Invoke-SyncAuto([switch]$Force) {
    $c = Get-SyncConfig; if (-not $c -or -not $c.Share) { return }
    $last = $c.LastUpload -as [datetime]
    if (-not $Force -and $last -and ((Get-Date) - $last).TotalHours -lt $script:SyncUploadHours) { return }
    try { Send-SyncData $c | Out-Null; $c.LastError = $null } catch { $c.LastError = "$($_.Exception.Message)" }
    Save-SyncConfig $c
}
# 網頁用：目前狀態＋別台的 id 清單。每台的資料另外用 Get-PeerJson 一台一台拿，某一台的檔案壞了不會拖累整頁
function Get-SyncStateJson {
    $c = Get-SyncConfig
    $st = if ($c) { [ordered]@{ joined = $true; code = $c.Code; name = $c.Name; share = $c.Share; lastUpload = $c.LastUpload; lastPull = $c.LastPull; lastError = $c.LastError } }
          else { [ordered]@{ joined = $false; defaultName = $env:COMPUTERNAME } }
    $ids = @()
    if ($c -and (Test-Path $script:PeerDir)) { $ids = @(Get-ChildItem $script:PeerDir -Filter '*.json' | ForEach-Object { $_.BaseName } | Where-Object { $_ -match '^[0-9a-f]{32}$' }) }
    '{"state":' + ($st | ConvertTo-Json -Compress) + ',"peers":[' + (($ids | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']}'
}
# 某一台的資料（解密後的 JSON 原文）；沒有回 $null
function Get-PeerBytes([string]$id) {
    if ($id -notmatch '^[0-9a-f]{32}$') { return $null }
    $f = Join-Path $script:PeerDir "$id.json"
    if (Test-Path $f) { , [IO.File]::ReadAllBytes($f) } else { $null }
}
