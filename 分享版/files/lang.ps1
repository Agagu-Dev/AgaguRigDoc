# 中英文切換（各腳本開頭 dot-source 這個檔）。
# Windows 顯示語言是中文就用中文，其他一律英文。想固定語言：在安裝資料夾放 lang.txt，內容寫 zh 或 en。
# 用法：L '中文字串' 'English string'
$script:RigLang = $null
$langFile = Join-Path $PSScriptRoot 'lang.txt'
if (Test-Path $langFile) { $script:RigLang = "$(Get-Content $langFile -TotalCount 1)".Trim().ToLower() }
if ($script:RigLang -notin 'zh', 'en') {
    # 以使用者在「設定 → 語言」排第一的語言為準；Get-UICulture 在某些啟動方式下會回 en-US（實測從 pwsh 叫 powershell.exe）
    $first = @((Get-ItemProperty 'HKCU:\Control Panel\International\User Profile' -Name Languages -ErrorAction SilentlyContinue).Languages)[0]
    if (-not $first) { $first = (Get-UICulture).Name }
    $script:RigLang = if ("$first" -match '^zh') { 'zh' } else { 'en' }
}
function L([string]$zh, [string]$en) { if ($script:RigLang -eq 'zh') { $zh } else { $en } }
$AppName = L '機醫 RigDoc' 'RigDoc'
