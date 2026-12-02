# 讀 CPU 核心溫度（精準溫度模組裝了才有）。log-temps.ps1、precise-temp.ps1 dot-source 這個檔。
# 回傳 @{ Core = 最高核心／封裝溫度; TjDist = 離 TjMax 最近的距離（只有 Intel 有）; Error }
function Read-CoreTemp([string]$lhmDir) {
    $lib = Join-Path $lhmDir 'LibreHardwareMonitorLib.dll'
    if (-not (Test-Path $lib)) { return @{ Error = 'not installed' } }
    try {
        # LoadFrom：相依的 DLL 會從同一個資料夾找
        [void][Reflection.Assembly]::LoadFrom($lib)
        $pc = New-Object LibreHardwareMonitor.Hardware.Computer
        $pc.IsCpuEnabled = $true; $pc.Open()
        $core = $null; $dist = $null
        foreach ($hw in $pc.Hardware) {
            $hw.Update()
            foreach ($s in $hw.Sensors) {
                if ("$($s.SensorType)" -ne 'Temperature' -or $null -eq $s.Value) { continue }
                $v = [double]$s.Value
                # Intel：CPU Package、Core Max、CPU Core #n、CPU Core #n Distance to TjMax
                # AMD：Core (Tctl/Tdie)、CCDn (Tdie)
                if ($s.Name -match 'Distance to TjMax') { if ($null -eq $dist -or $v -lt $dist) { $dist = $v } }
                elseif ($s.Name -match 'Package|Core Max|Tctl|Tdie|^CPU Core #\d+$') { if ($null -eq $core -or $v -gt $core) { $core = $v } }
            }
        }
        $pc.Close()
        # 0 或 >125 是沒讀到（驅動沒裝好時常回 0）
        if ($null -ne $core -and ($core -le 0 -or $core -gt 125)) { $core = $null; $dist = $null }
        @{ Core = $core; TjDist = $dist }
    } catch { @{ Error = $_.Exception.Message } }
}
