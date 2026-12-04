# 測試用假中繼：在本機模擬 cloud\rigdoc-sync（Cloudflare Worker）的網址與規則，資料只放記憶體。
# run-tests.ps1 會在背景開它，跑完就關掉。網址寫到 -PortFile。
param([string]$PortFile)
$probe = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
$probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
$l = New-Object Net.HttpListener; $l.Prefixes.Add("http://127.0.0.1:$port/"); $l.Start()
[IO.File]::WriteAllText($PortFile, "http://127.0.0.1:$port")
$store = @{}   # key → @{ Body; K（設備金鑰雜湊）; U（更新時間） }
$sha = [Security.Cryptography.SHA256]::Create()
function Reply($ctx, [int]$code, [byte[]]$body, [string]$type = 'text/plain') {
    $r = $ctx.Response; $r.StatusCode = $code; $r.ContentType = $type
    if ($body) { $r.ContentLength64 = $body.Length; $r.OutputStream.Write($body, 0, $body.Length) }
    $r.Close()
}
$u8 = [Text.Encoding]::UTF8
while ($l.IsListening) {
    $ctx = $l.GetContext(); $req = $ctx.Request
    try {
        if ($req.Url.AbsolutePath -notmatch '^/v1/g/([0-9a-f]{32})(?:/([0-9a-f]{32}))?$') { Reply $ctx 404 $u8.GetBytes('not found'); continue }
        $gid = $Matches[1]; $did = $Matches[2]
        if (-not $did) {
            $list = @($store.Keys | Where-Object { $_.StartsWith("g/$gid/") } | ForEach-Object { [ordered]@{ id = $_.Substring(35); updated = $store[$_].U; size = $store[$_].Body.Length } })
            Reply $ctx 200 $u8.GetBytes((@{ devices = $list } | ConvertTo-Json -Compress -Depth 4)) 'application/json'; continue
        }
        $key = "g/$gid/$did"
        if ($req.HttpMethod -eq 'GET') { if ($store[$key]) { Reply $ctx 200 $store[$key].Body 'application/octet-stream' } else { Reply $ctx 404 $u8.GetBytes('not found') }; continue }
        $dk = "$($req.Headers['X-Device-Key'])"
        if ($dk -notmatch '^[0-9a-f]{64}$') { Reply $ctx 401 $u8.GetBytes('device key required'); continue }
        $kh = -join ($sha.ComputeHash($u8.GetBytes($dk)) | ForEach-Object { $_.ToString('x2') })
        if ($store[$key] -and $store[$key].K -ne $kh) { Reply $ctx 403 $u8.GetBytes('forbidden'); continue }
        if ($req.HttpMethod -eq 'DELETE') { $store.Remove($key); Reply $ctx 200 $u8.GetBytes('{"ok":true}') 'application/json'; continue }
        $ms = New-Object IO.MemoryStream; $req.InputStream.CopyTo($ms); $b = $ms.ToArray()
        if ($b.Length -lt 67 -or $b[0] -ne 0x52 -or $b[1] -ne 0x44 -or $b[2] -ne 0x31) { Reply $ctx 400 $u8.GetBytes('bad format'); continue }
        $store[$key] = @{ Body = $b; K = $kh; U = (Get-Date).ToString('o') }
        Reply $ctx 200 $u8.GetBytes('{"ok":true}') 'application/json'
    } catch { try { Reply $ctx 500 $u8.GetBytes('error') } catch { } }
}
