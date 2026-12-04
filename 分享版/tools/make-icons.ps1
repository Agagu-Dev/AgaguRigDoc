# 產生機醫 RigDoc 的桌面捷徑圖示（files\icons\*.ico）。改了設計重跑這支即可，不需要其他軟體。
# 執行：powershell -NoProfile -ExecutionPolicy Bypass -File 分享版\tools\make-icons.ps1
#   rigdoc.ico         桌面捷徑「機醫 RigDoc」：藍綠漸層圓角方塊＋白色心電圖（機醫＝幫電腦看診）
#   rigdoc-history.ico 1.0.6 以前的「歷史圖表」捷徑（1.0.7 起沒用到，保留給舊版）：藍紫漸層圓角方塊＋長條圖與趨勢線
# 每個 .ico 內含 16／24／32／48／64／128／256 七種尺寸（PNG 壓縮），每種尺寸各自重畫，小圖才不會糊
param([string]$OutDir = (Join-Path (Split-Path $PSScriptRoot) 'files\icons'), [switch]$Preview)
Add-Type -AssemblyName System.Drawing
New-Item -ItemType Directory $OutDir -Force | Out-Null

function New-RoundRect([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90); $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90); $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure(); $p
}

# 畫一張 $s×$s 的圖示；$kind = live／history
function New-IconBitmap([int]$s, [string]$kind) {
    $bmp = New-Object Drawing.Bitmap $s, $s, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.PixelOffsetMode = 'HighQuality'; $g.Clear([Drawing.Color]::Transparent)
    $m = [single]([math]::Max(0.5, $s * 0.04))        # 外框留白
    $box = New-RoundRect $m $m ($s - 2 * $m) ($s - 2 * $m) ([single]($s * 0.22))
    if ($kind -eq 'live') { $c1 = [Drawing.Color]::FromArgb(255, 20, 184, 166); $c2 = [Drawing.Color]::FromArgb(255, 37, 99, 235) }
    else                  { $c1 = [Drawing.Color]::FromArgb(255, 99, 102, 241); $c2 = [Drawing.Color]::FromArgb(255, 147, 51, 234) }
    $grad = New-Object Drawing.Drawing2D.LinearGradientBrush ([Drawing.PointF]::new(0, 0)), ([Drawing.PointF]::new($s, $s)), $c1, $c2
    $g.FillPath($grad, $box)
    # 上半部淡淡的高光，讓圖示有立體感
    if ($s -ge 32) {
        $g.SetClip($box)
        $hl = New-Object Drawing.Drawing2D.LinearGradientBrush ([Drawing.PointF]::new(0, 0)), ([Drawing.PointF]::new(0, $s * 0.55)),
              ([Drawing.Color]::FromArgb(70, 255, 255, 255)), ([Drawing.Color]::FromArgb(0, 255, 255, 255))
        $g.FillRectangle($hl, 0, 0, $s, [single]($s * 0.55)); $g.ResetClip()
    }
    $white = [Drawing.Color]::White
    $lw = [single]([math]::Max(1.6, $s * 0.075))
    $pen = New-Object Drawing.Pen $white, $lw
    $pen.LineJoin = 'Round'; $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    $P = { param($x, $y) [Drawing.PointF]::new([single]($s * $x), [single]($s * $y)) }
    if ($kind -eq 'live') {
        # 心電圖：平線 → 小波 → 大尖峰 → 回落 → 平線
        $pts = @((& $P 0.16 0.55), (& $P 0.34 0.55), (& $P 0.40 0.47), (& $P 0.46 0.55), (& $P 0.52 0.55),
                 (& $P 0.58 0.26), (& $P 0.65 0.76), (& $P 0.71 0.55), (& $P 0.84 0.55))
        if ($s -le 24) { $pts = @((& $P 0.14 0.56), (& $P 0.42 0.56), (& $P 0.53 0.24), (& $P 0.64 0.80), (& $P 0.72 0.56), (& $P 0.86 0.56)) }
        $g.DrawLines($pen, [Drawing.PointF[]]$pts)
        # 尖峰頂端一顆亮點
        if ($s -ge 48) { $r = $s * 0.045; $g.FillEllipse((New-Object Drawing.SolidBrush $white), [single]($s * 0.58 - $r), [single]($s * 0.26 - $r), [single](2 * $r), [single](2 * $r)) }
    } else {
        # 長條圖（半透明）＋趨勢線（白）
        $bar = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(110, 255, 255, 255))
        $bw = $s * 0.12; $base = $s * 0.80
        foreach ($b in @(@(0.20, 0.52), @(0.38, 0.40), @(0.56, 0.58), @(0.74, 0.30))) {
            $x = $s * $b[0]; $top = $s * $b[1]
            $rr = New-RoundRect ([single]$x) ([single]$top) ([single]$bw) ([single]($base - $top)) ([single]([math]::Max(0.5, $bw * 0.3)))
            $g.FillPath($bar, $rr)
        }
        $pts = @((& $P 0.20 0.62), (& $P 0.44 0.44), (& $P 0.60 0.52), (& $P 0.84 0.22))
        $g.DrawLines($pen, [Drawing.PointF[]]$pts)
        if ($s -ge 48) { $r = $s * 0.05; $g.FillEllipse((New-Object Drawing.SolidBrush $white), [single]($s * 0.84 - $r), [single]($s * 0.22 - $r), [single](2 * $r), [single](2 * $r)) }
    }
    $g.Dispose(); $bmp
}

# 多尺寸 PNG 包成 .ico（Windows Vista 起支援 PNG 壓縮的圖示）
function Save-Ico([string]$path, [string]$kind) {
    $sizes = 16, 24, 32, 48, 64, 128, 256
    $pngs = foreach ($s in $sizes) {
        $b = New-IconBitmap $s $kind; $ms = New-Object IO.MemoryStream
        $b.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $b.Dispose(); , $ms.ToArray()
    }
    $fs = [IO.File]::Create($path); $w = New-Object IO.BinaryWriter $fs
    $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $d = [byte]($sizes[$i] % 256)   # 256 寫成 0
        $w.Write($d); $w.Write($d); $w.Write([byte]0); $w.Write([byte]0)
        $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$pngs[$i].Length); $w.Write([uint32]$offset)
        $offset += $pngs[$i].Length
    }
    foreach ($p in $pngs) { $w.Write($p) }
    $w.Close()
}

Save-Ico (Join-Path $OutDir 'rigdoc.ico') 'live'
Save-Ico (Join-Path $OutDir 'rigdoc-history.ico') 'history'

# -Preview：兩個圖示在深色、淺色背景上的各尺寸對照圖（不進版控）
if ($Preview) {
    $sizes = 256, 64, 48, 32, 16
    $W = 1100; $H = 640
    $img = New-Object Drawing.Bitmap $W, $H; $g = [Drawing.Graphics]::FromImage($img)
    $g.FillRectangle((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255, 30, 30, 34))), 0, 0, $W, $H / 2)
    $g.FillRectangle((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255, 240, 240, 236))), 0, $H / 2, $W, $H / 2)
    $row = 0
    foreach ($bg in 0, 1) {
        $x = 20
        foreach ($kind in 'live', 'history') {
            foreach ($s in $sizes) { $b = New-IconBitmap $s $kind; $g.DrawImage($b, $x, [int]($bg * $H / 2 + (($H / 2) - $s) / 2)); $b.Dispose(); $x += $s + 14 }
            $x += 20
        }
    }
    $prev = Join-Path $OutDir '..\..\tools\icon-preview.png'
    $img.Save($prev, [Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $img.Dispose()
    (Resolve-Path $prev).Path
}
