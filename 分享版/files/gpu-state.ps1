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
