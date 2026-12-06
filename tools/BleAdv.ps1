# BleAdv.ps1 - BLE 广播（WinRT，编译助手 tools\bin\BleHelper.dll）
# 广播载荷按上游 core/nearby/BleAdvertisement.kt：
#   16 位服务 UUID FDEE 的 Service Data，11 字节：
#   [0]=01 版本 [1]=01 [2]=01 能力 [3]=03 + 车型编号前6位(3B) [7]=04 + 后2位(1B) [9]=10 + 序号(1B)
# 手机靠它发现车机 / 自动回连。

$script:BleHelperDll = Join-Path $Root 'tools\bin\BleHelper.dll'
$script:BleHelperSrc = Join-Path $Root 'tools\BleHelper.cs'
$script:BleAdvertiseOn = $false

function Get-BlePayload {
    param([string]$ModelId = '00048000', [int]$Sequence = 0)
    $m = ($ModelId -replace '[^0-9A-Fa-f]', '')
    if ($m.Length -lt 8) { $m = $m.PadLeft(8, '0') }
    $first6 = $m.Substring(0, 6)
    $last2 = $m.Substring(6, 2)
    $p = New-Object System.Collections.Generic.List[byte]
    $p.Add(0x01); $p.Add(0x01); $p.Add(0x01)
    $p.Add(0x03)
    $p.Add([Convert]::ToByte($first6.Substring(0, 2), 16))
    $p.Add([Convert]::ToByte($first6.Substring(2, 2), 16))
    $p.Add([Convert]::ToByte($first6.Substring(4, 2), 16))
    $p.Add(0x04)
    $p.Add([Convert]::ToByte($last2, 16))
    $p.Add(0x10)
    $p.Add([byte]($Sequence -band 0xFF))
    return , $p.ToArray()
}

function Build-BleHelper {
    $csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    $union = 'C:\Program Files (x86)\Windows Kits\10\UnionMetadata\10.0.26100.0\Windows.winmd'
    if (-not (Test-Path $csc)) { return $false }
    if (-not (Test-Path $union)) {
        $union = (Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\UnionMetadata' -Recurse -Filter 'Windows.winmd' -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
    }
    if (-not $union) { return $false }
    if (-not (Test-Path $script:BleHelperSrc)) { return $false }
    $bin = Split-Path $script:BleHelperDll -Parent
    New-Item -ItemType Directory -Force -Path $bin | Out-Null
    $netDir = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319'
    $out = & $csc /nologo /target:library /out:$script:BleHelperDll `
        /reference:"$union" `
        /reference:"$netDir\System.Runtime.dll" `
        /reference:"$netDir\System.Runtime.WindowsRuntime.dll" `
        $script:BleHelperSrc 2>&1
    if (Test-Path $script:BleHelperDll) { return $true }
    $script:BleBuildError = ($out -join ' | ')
    return $false
}

function Ensure-BleHelper {
    if ('BleHost' -as [type]) { return $true }
    if (-not (Test-Path $script:BleHelperDll)) {
        if (-not (Build-BleHelper)) {
            Write-Log2 ('BLE 助手编译失败: ' + $script:BleBuildError) 'Yellow'
            return $false
        }
    }
    try { Add-Type -Path $script:BleHelperDll; return $true }
    catch {
        if (Build-BleHelper) {
            try { Add-Type -Path $script:BleHelperDll; return $true } catch { }
        }
        Write-Log2 ('BLE 助手加载失败: ' + $_.Exception.Message) 'Yellow'
        return $false
    }
}

function Start-BleAdvertising {
    param([string]$ModelId = '00048000', [int]$Sequence = 0, [switch]$WithGatt)
    if (-not (Ensure-BleHelper)) { return $false }
    $payload = Get-BlePayload -ModelId $ModelId -Sequence $Sequence
    $r = if ($WithGatt) { [BleHost]::StartWithGatt($payload) } else { [BleHost]::Start($payload) }
    if ($r -like 'OK*') {
        $script:BleAdvertiseOn = $true
        Write-Log2 ('BLE 广播已开启（' + $r.Substring(3) + '，序号 ' + ($Sequence -band 0xFF) + '）') 'Green'
        return $true
    }
    Write-Log2 ('BLE 广播失败: ' + $r) 'Red'
    return $false
}

function Stop-BleAdvertising {
    if (-not $script:BleAdvertiseOn) { return }
    $script:BleAdvertiseOn = $false
    if ('BleHost' -as [type]) {
        try { [void][BleHost]::Stop() } catch { }
        Write-Log2 'BLE 广播已停止' 'Gray'
    }
}

function Get-BleStatus {
    if ('BleHost' -as [type]) { return [BleHost]::Status() }
    return 'None'
}
