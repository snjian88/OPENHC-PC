# Settings.ps1 - 设置持久化（data\settings.json）
# 由 WirelessSim.ps1 点源加载

$script:SettingsPath = Join-Path $DataDir 'settings.json'

$script:DefaultSettings = [ordered]@{
    volume       = 100
    muted        = $false
    inputMode    = 'soft'
    compact      = $false
    autoRecover  = $true
    autoReconnect = $false
    windowWidth  = 1164
    windowHeight = 743
    windowX      = -1
    windowY      = -1
    keepLogs     = 20
    rfcommChannel = 0
    scanFrom      = 1
    bleSeq        = 0
}

function Load-Settings {
    $s = [ordered]@{}
    foreach ($k in $script:DefaultSettings.Keys) { $s[$k] = $script:DefaultSettings[$k] }
    try {
        if (Test-Path $script:SettingsPath) {
            $raw = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $raw.PSObject.Properties) {
                if ($s.Contains($p.Name)) { $s[$p.Name] = $p.Value }
            }
        }
    } catch { }
    return $s
}

function Save-Settings {
    param($Settings)
    try {
        ($Settings | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
        return $true
    } catch { return $false }
}

function New-LogFile {
    param([string]$Dir, [int]$Keep = 20)
    try {
        $logs = Get-ChildItem -LiteralPath $Dir -Filter 'wiresim-*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
        if ($logs.Count -gt $Keep) {
            $logs | Select-Object -Skip $Keep | ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
        }
    } catch { }
    return (Join-Path $Dir ('wiresim-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log'))
}
