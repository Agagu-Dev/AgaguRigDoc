# 精準溫度模組（可選）：讀 CPU 晶片核心溫度，取代主機板溫度區的估計值。
# 需要兩樣東西，都從官方 GitHub 下載、比對 SHA256 後才使用：
#   - LibreHardwareMonitor（MPL-2.0）：讀感測器的函式庫，只取 DLL 放在 RigDoc\lhm
#   - PawnIO（微軟簽章的核心驅動）：讓函式庫能讀 CPU 內部的溫度暫存器
# 裝了核心驅動，少數防毒軟體可能會提醒；不想要就別裝，機醫其他功能照常。
#   -Install          ：安裝（會要求系統管理員）
#   -Uninstall        ：移除 RigDoc\lhm；加 -RemoveDriver 連 PawnIO 驅動一起移除（其他軟體如 FanControl 也可能在用）
#   -Status           ：顯示目前狀態並試讀一次溫度
param([switch]$Install, [switch]$Uninstall, [switch]$RemoveDriver, [switch]$Status, [switch]$Elevated)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lang.ps1')
$lhmDir = Join-Path $PSScriptRoot 'lhm'
$result = Join-Path $PSScriptRoot 'precise-temp-result.txt'

# 釘死版本與雜湊：要升級時改這裡（雜湊取自 GitHub release 頁的 sha256）
$LHM = @{ Ver = 'v0.9.6'; Url = 'https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases/download/v0.9.6/LibreHardwareMonitor.zip'
          Sha = '086D9F1B5A99E643EDC2CFAAAC16051685B551E4C5AC0B32A57C58C0E529C001' }
$PIO = @{ Ver = '2.2.0'; Url = 'https://github.com/namazso/PawnIO.Setup/releases/download/2.2.0/PawnIO_setup.exe'
          Sha = '1F519A22E47187F70A1379A48CA604981C4FCF694F4E65B734AAA74A9FBA3032' }

. (Join-Path $PSScriptRoot 'core-temp.ps1')

if ($Status -or (-not $Install -and -not $Uninstall)) {
    $r = Read-CoreTemp $lhmDir
    if ($r.Error -eq 'not installed') { Write-Host (L '精準溫度模組：沒有安裝' 'Precise temperature module: not installed') }
    elseif ($r.Error) { Write-Host (L "精準溫度模組：已安裝，但讀取失敗：$($r.Error)" "Precise temperature module: installed, but reading failed: $($r.Error)") -ForegroundColor Yellow }
    elseif ($null -eq $r.Core -and -not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        # 驅動只讓系統管理員讀；一般權限改看背景記錄（SYSTEM 排程）最後一筆有沒有核心溫度
        $csv = Get-ChildItem (Join-Path $PSScriptRoot 'logs') -Filter 'temps-*.csv' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
        $row = if ($csv) { Import-Csv $csv.FullName -Encoding UTF8 | Select-Object -Last 1 }
        if ($row -and "$($row.CPU_Core)" -match '^\d+$') {
            $d = if ("$($row.CPU_TjDist)" -match '^\d+$') { L "（離降頻點 $($row.CPU_TjDist)°C）" " ($($row.CPU_TjDist)°C below TjMax)" } else { '' }
            Write-Host ((L "精準溫度模組：正常。背景記錄 $($row.Time) 的 CPU 核心 $($row.CPU_Core)°C" "Precise temperature module: OK. CPU core $($row.CPU_Core)°C, logged at $($row.Time)") + $d) -ForegroundColor Green
        } else {
            Write-Host (L '精準溫度模組：已安裝，背景記錄還沒有核心溫度（剛裝好請等一分鐘；一直沒有的話重開機）。即時試讀要用系統管理員身分執行。' 'Precise temperature module: installed, but no core temperature logged yet (wait a minute after installing; restart if it never appears). A live test read needs an administrator PowerShell.') -ForegroundColor Yellow
        }
    }
    elseif ($null -eq $r.Core) { Write-Host (L '精準溫度模組：已安裝，但讀不到核心溫度（PawnIO 驅動可能沒裝好，重開機後再試）' 'Precise temperature module: installed, but no core temperature (the PawnIO driver may not be ready; try again after a restart)') -ForegroundColor Yellow }
    else {
        $d = if ($null -ne $r.TjDist) { L "（離降頻點 $([math]::Round($r.TjDist))°C）" " ($([math]::Round($r.TjDist))°C below TjMax)" } else { '' }
        Write-Host ((L "精準溫度模組：正常。CPU 核心 $([math]::Round($r.Core))°C" "Precise temperature module: OK. CPU core $([math]::Round($r.Core))°C") + $d) -ForegroundColor Green
    }
    return
}

# 下面都要系統管理員：不是的話自己提權再跑一次，等它結束後把結果印出來
if (-not $Elevated) {
    if ($Install) {
        Write-Host (L "將從 GitHub 下載 LibreHardwareMonitor $($LHM.Ver)（約 6.5 MB）和 PawnIO $($PIO.Ver) 驅動（約 3.3 MB），比對雜湊後安裝。" `
                      "Will download LibreHardwareMonitor $($LHM.Ver) (~6.5 MB) and the PawnIO $($PIO.Ver) driver (~3.3 MB) from GitHub, verify their hashes and install.")
    }
    Write-Host (L '接下來會跳出「是否允許此 App 變更裝置」，請按「是」。' 'A "Do you want to allow this app to make changes" prompt will appear next: click Yes.')
    Remove-Item $result -ErrorAction SilentlyContinue
    $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Elevated" + $(if ($Install) { ' -Install' } else { ' -Uninstall' }) + $(if ($RemoveDriver) { ' -RemoveDriver' } else { '' })
    try { Start-Process powershell -Verb RunAs -Wait -ArgumentList $arg } catch { Write-Host (L '已取消。' 'Cancelled.'); return }
    if (Test-Path $result) { Get-Content $result -Encoding UTF8 | Write-Host } else { Write-Host (L '沒有完成（可能按了「否」）。' 'Not completed (maybe you clicked No).') -ForegroundColor Red }
    return
}

$log = New-Object Collections.Generic.List[string]
try {
    if ($Install) {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $work = Join-Path ([IO.Path]::GetTempPath()) ('rigdoc-precise-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory $work | Out-Null
        foreach ($p in $LHM, $PIO) {
            $f = Join-Path $work ([IO.Path]::GetFileName($p.Url))
            Invoke-WebRequest $p.Url -OutFile $f -UseBasicParsing -TimeoutSec 120 -Headers @{ 'User-Agent' = 'RigDoc-precise-temp' }
            $h = (Get-FileHash $f -Algorithm SHA256).Hash
            if ($h -ne $p.Sha) { throw (L "雜湊不符，已中止：$([IO.Path]::GetFileName($f))（預期 $($p.Sha)，實際 $h）" "Hash mismatch, aborted: $([IO.Path]::GetFileName($f)) (expected $($p.Sha), got $h)") }
            $p.File = $f
        }
        $log.Add((L '下載完成，雜湊相符。' 'Downloaded; hashes match.'))

        # PawnIO：0＝成功，3010＝成功但要重開機
        $proc = Start-Process $PIO.File -ArgumentList '-install', '-silent' -Wait -PassThru
        if ($proc.ExitCode -notin 0, 3010) { throw (L "PawnIO 安裝失敗（代碼 $($proc.ExitCode)）" "PawnIO setup failed (code $($proc.ExitCode))") }
        $log.Add((L "PawnIO $($PIO.Ver) 驅動已安裝。" "PawnIO $($PIO.Ver) driver installed.") + $(if ($proc.ExitCode -eq 3010) { L '（需要重開機）' ' (restart required)' }))

        # LibreHardwareMonitor：只取 DLL 和授權檔（不裝它的視窗程式）
        $x = Join-Path $work 'lhm'
        Expand-Archive $LHM.File $x -Force
        if (Test-Path $lhmDir) { Remove-Item $lhmDir -Recurse -Force }
        New-Item -ItemType Directory $lhmDir | Out-Null
        Get-ChildItem $x -Filter '*.dll' | Copy-Item -Destination $lhmDir
        Get-ChildItem $x -File | Where-Object { $_.Name -match '^LICENSE' } | Copy-Item -Destination $lhmDir
        Copy-Item $PIO.File $lhmDir   # 留著解除安裝時用
        if (-not (Test-Path (Join-Path $lhmDir 'LibreHardwareMonitorLib.dll'))) { throw (L '壓縮檔裡找不到 LibreHardwareMonitorLib.dll' 'LibreHardwareMonitorLib.dll not found in the archive') }
        [ordered]@{ Installed = (Get-Date).ToString('s'); LibreHardwareMonitor = $LHM.Ver; PawnIO = $PIO.Ver } |
            ConvertTo-Json | Out-File (Join-Path $lhmDir 'installed.json') -Encoding utf8
        Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue

        $r = Read-CoreTemp $lhmDir
        if ($null -ne $r.Core) { $log.Add((L "試讀成功：CPU 核心 $([math]::Round($r.Core))°C。背景記錄下一分鐘起會多記核心溫度。" "Test read OK: CPU core $([math]::Round($r.Core))°C. Background logging will include it from the next minute.")) }
        else { $log.Add((L "已安裝，但還讀不到核心溫度（$($r.Error)）。請重開機後執行：precise-temp.ps1 -Status" "Installed, but no core temperature yet ($($r.Error)). Restart, then run: precise-temp.ps1 -Status")) }
    }
    if ($Uninstall) {
        $setup = Join-Path $lhmDir 'PawnIO_setup.exe'
        if ($RemoveDriver -and (Test-Path $setup)) {
            $proc = Start-Process $setup -ArgumentList '-uninstall', '-silent' -Wait -PassThru
            $log.Add((L "PawnIO 驅動已移除（代碼 $($proc.ExitCode)）。" "PawnIO driver removed (code $($proc.ExitCode))."))
        }
        # 背景記錄器每分鐘會載入 DLL 約 1～2 秒，剛好撞到就等一下再刪
        for ($i = 0; $i -lt 10 -and (Test-Path $lhmDir); $i++) {
            Remove-Item $lhmDir -Recurse -Force -ErrorAction SilentlyContinue; if (Test-Path $lhmDir) { Start-Sleep -Seconds 1 }
        }
        if (Test-Path $lhmDir) { throw (L "刪不掉 $lhmDir（檔案使用中），請稍後再試" "Could not delete $lhmDir (in use); try again later") }
        $log.Add((L '精準溫度模組已移除，改回主機板溫度區。' 'Precise temperature module removed; back to the firmware thermal zone.'))
    }
} catch {
    $log.Add("ERROR: $($_.Exception.Message)")
}
$log | Out-File $result -Encoding utf8
