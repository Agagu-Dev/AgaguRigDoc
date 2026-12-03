# 判斷 NVIDIA 獨顯現在是醒著還是休眠。log-temps.ps1、live-view.ps1、summary.ps1 dot-source 這個檔。
# 筆電的獨顯沒在用時會進入休眠（D3）省電；nvidia-smi 一呼叫就會把它叫醒，每分鐘查一次等於讓它一直醒著、多耗電。
# 這裡讀的是 Windows 記錄的裝置電源狀態（DEVPKEY_Device_PowerData），只讀系統紀錄、不跟顯卡溝通，不會喚醒它。

# NVIDIA 顯示卡的裝置 ID（列裝置比較慢，即時視窗開頭查一次就好）
function Get-NvidiaIds {
    @(Get-PnpDevice -Class Display -PresentOnly -ErrorAction SilentlyContinue |
      Where-Object { $_.Manufacturer -match 'NVIDIA' -or $_.FriendlyName -match 'NVIDIA' } | ForEach-Object InstanceId)
}

# 回傳 'on'（醒著，D0）、'sleep'（休眠，D1～D3）、''（沒有 NVIDIA 或讀不到狀態）
function Get-NvidiaPower([string[]]$ids) {
    $states = foreach ($id in $ids) {
        $d = (Get-PnpDeviceProperty -InstanceId $id -KeyName 'DEVPKEY_Device_PowerData' -ErrorAction SilentlyContinue).Data
        if ($d -and $d.Length -ge 8) { [BitConverter]::ToInt32($d, 4) }   # CM_POWER_DATA.PD_MostRecentPowerState：1=D0 … 4=D3
    }
    if (-not $states) { '' } elseif ($states -contains 1) { 'on' } else { 'sleep' }
}

# ===== 內顯（或任何顯卡）3D 負載 =====
# 不用「格式化」計數器（Win32_PerfFormattedData_…GPUEngine）：它只看查詢當下極短的一瞬間，
# 偶爾會跳出假的 100%（例：2026-12-03 現代待命中 CPU 7% 卻記到顯卡 100%）。
# 改讀原始計數器：每個程序在 3D 引擎上累計跑了多久（RunningTime，100 奈秒為單位），兩次相減 ÷ 經過時間＝這段時間的平均負載。
function Get-GpuEngineRaw {
    $h = @{}
    foreach ($e in (Get-CimInstance Win32_PerfRawData_GPUPerformanceCounters_GPUEngine -ErrorAction SilentlyContinue | Where-Object Name -like '*engtype_3D')) {
        $h[$e.Name] = @([double]$e.RunningTime, [double]$e.Timestamp_Sys100NS)
    }
    $h
}
# 兩次 Get-GpuEngineRaw 之間的 3D 負載 %：同一張顯卡（luid）上各程序加總，有兩張就取比較忙的那張；讀不到回 $null
function Get-GpuLoad($before, $after) {
    if (-not $before -or -not $after -or -not $after.Count) { return $null }
    $by = @{}
    foreach ($k in $after.Keys) {
        if (-not $before.ContainsKey($k)) { continue }   # 這段時間才開的程序沒有起點，略過
        $dt = $after[$k][1] - $before[$k][1]; $d = $after[$k][0] - $before[$k][0]
        if ($dt -le 0 -or $d -lt 0) { continue }
        $gpu = if ($k -match 'luid_(\w+?_\w+?)_phys') { $Matches[1] } else { '-' }
        $by[$gpu] += $d / $dt * 100
    }
    if (-not $by.Count) { return 0 }
    [int][math]::Min(100, [math]::Round(($by.Values | Measure-Object -Maximum).Maximum))
}
