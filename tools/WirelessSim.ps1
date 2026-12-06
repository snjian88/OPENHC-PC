# WirelessSim.ps1 - OPENHC-PC（上游 WirelessReceiverSession 完整编排）
# 用法:
#   WirelessSim.ps1 [ -Headless ] [ -AutoStart ]
#   -Headless   无界面自检：启动→监听→发 SDP→等 PAIRING_READY
#   -AutoStart  界面启动后自动点「启动监听」
param(
    [switch]$Headless,
    [switch]$AutoStart,
    [switch]$LayoutTest,
    [switch]$RestartTest,
    [switch]$SettingsTest
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Root = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path (Join-Path $Root 'tools\WirelessSim.ps1'))) { $Root = $PSScriptRoot }
$IdentityDir = if ($env:OPENHC_IDENTITY_DIR) { $env:OPENHC_IDENTITY_DIR } else { Join-Path $Root 'credentials' }
$IdentityPath = Join-Path $IdentityDir 'openhc-identity.json'
$QrDir = Join-Path $Root 'tools\qr'
$LibDir = if ($env:OPENHC_LIB_DIR) { $env:OPENHC_LIB_DIR } else { Join-Path $Root 'build-jvm\tools\desktop\build\install\openhc-desktop\lib' }
$LogDir = Join-Path $Root 'logs'
$DataDir = Join-Path $Root 'data'
$ZxingJar = Join-Path $Root 'tools\lib\core-3.5.3.jar'

# JDK 定位
$JdkCandidates = @($env:JAVA_HOME,
    'C:\Program Files\Eclipse Adoptium\jdk-17.0.21.10002-hotspot',
    'C:\Program Files\Microsoft\jdk-17.0.13.8-hotspot') | Where-Object { $_ }
$JdkHome = $null
foreach ($c in $JdkCandidates) { if (Test-Path -LiteralPath (Join-Path $c 'bin\java.exe')) { $JdkHome = $c; break } }
$JavaExe = if ($JdkHome) { Join-Path $JdkHome 'bin\java.exe' } else { $null }
if (-not $JavaExe -or -not (Test-Path -LiteralPath $JavaExe)) {
    $cmdJava = Get-Command java -ErrorAction SilentlyContinue
    if ($cmdJava) { $JavaExe = $cmdJava.Source }
}

$JavaCp = (@(
        (Join-Path $LibDir 'common.jar'),
        (Join-Path $LibDir 'nearby.jar'),
        (Join-Path $LibDir 'auth.jar'),
        (Join-Path $LibDir 'session.jar'),
        (Join-Path $LibDir 'dmsdp.jar'),
        (Join-Path $LibDir 'hisight.jar'),
        (Join-Path $LibDir 'kotlin-stdlib-2.1.20.jar'),
        (Join-Path $LibDir 'kotlinx-serialization-json-jvm-1.8.1.jar'),
        (Join-Path $LibDir 'kotlinx-serialization-core-jvm-1.8.1.jar'),
        (Join-Path $LibDir 'bcprov-jdk18on-1.79.jar'),
        (Join-Path $LibDir 'annotations-13.0.jar')
    ) -join ';') + ';' + $QrDir

New-Item -ItemType Directory -Force -Path $LogDir, $DataDir | Out-Null
$script:BinDir = Join-Path $Root 'tools\bin'
New-Item -ItemType Directory -Force -Path $script:BinDir | Out-Null

# C# 程序集缓存：首次编译成 dll，之后直接加载（启动从 12 秒降到 2~3 秒）
function Load-NativeType {
    param([string]$Name, [string]$Source, [string[]]$Refs = @())
    $dll = Join-Path $script:BinDir ($Name + '.dll')
    $stamp = Join-Path $script:BinDir ($Name + '.src')
    $needBuild = $true
    if ((Test-Path $dll) -and (Test-Path $stamp)) {
        try {
            $hash = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($Source)))
            if ((Get-Content $stamp -Raw).Trim() -eq $hash) { $needBuild = $false }
        } catch { }
    }
    if ($needBuild) {
        try {
            Add-Type -TypeDefinition $Source -ReferencedAssemblies $Refs -OutputAssembly $dll -OutputType Library -ErrorAction Stop
            $hash = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($Source)))
            Set-Content -LiteralPath $stamp -Value $hash -Encoding ASCII
        } catch {
            Add-Type -TypeDefinition $Source -ReferencedAssemblies $Refs
            return
        }
    }
    try { Add-Type -Path $dll } catch { Add-Type -TypeDefinition $Source -ReferencedAssemblies $Refs }
}

foreach ($mod in @('NativeBt.ps1', 'VideoInput.ps1', 'VideoView.ps1', 'SoftKeyboard.ps1', 'AudioPlay.ps1', 'Settings.ps1', 'Sdp.ps1', 'BleAdv.ps1')) {
    $cand = @(@((Join-Path $Root ('tools\' + $mod)), (Join-Path $PSScriptRoot $mod)) | Where-Object { Test-Path $_ })
    if ($cand.Count -gt 0) { . $cand[0] }
    else { throw ('缺少模块: ' + $mod + '（仓库不完整？）') }
}

# ---------------- 本机信息 ----------------
function Get-LocalBluetoothAddress {
    try {
        $a = Get-CimInstance Win32_NetworkAdapter -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'Bluetooth' -and $_.MACAddress } | Select-Object -First 1
        if ($a) { return ($a.MACAddress -replace '-', ':').ToUpper() }
    } catch { }
    try {
        $n = Get-NetAdapter -ErrorAction SilentlyContinue |
            Where-Object { $_.InterfaceDescription -match 'Bluetooth' -and $_.MacAddress } | Select-Object -First 1
        if ($n) { return ($n.MacAddress -replace '-', ':').ToUpper() }
    } catch { }
    return 'AA:BB:CC:DD:EE:01'
}

function Get-LocalWifiInfo {
    $r = [ordered]@{ ssid = $null; bssid = $null; channel = $null; psk = $null; ip = $null }
    try {
        $out = & netsh wlan show interfaces 2>&1
        foreach ($line in $out) {
            if ($line -match '^\s*SSID\s*:\s*(.+?)\s*$' -and -not $r.ssid) { $r.ssid = $Matches[1] }
            elseif ($line -match '^\s*BSSID\s*:\s*([0-9a-fA-F:]{17})') { $r.bssid = $Matches[1].ToLower() }
            elseif ($line -match '^\s*(Channel|信道)\s*:\s*(\d+)') { $r.channel = [int]$Matches[2] }
        }
        if ($r.ssid) {
            $kp = & netsh wlan show profile name="$($r.ssid)" key=clear 2>&1 | Select-String -Pattern 'Key Content|关键内容'
            if ($kp) { $m = [regex]::Match($kp.ToString(), ':\s*(.+?)\s*$'); if ($m.Success) { $r.psk = $m.Groups[1].Value } }
        }
    } catch { }
    try {
        $ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.InterfaceAlias -match 'WLAN|Wi-Fi' -and $_.IPAddress -like '192.168.*' } |
            Select-Object -First 1
        if ($ip) { $r.ip = $ip.IPAddress }
    } catch { }
    return $r
}

function Convert-HexToBytes {
    param([string]$Hex)
    $h = ($Hex -replace '[^0-9A-Fa-f]', '')
    if ($h.Length -eq 0) { return , ([byte[]]@()) }
    if ($h.Length % 2 -ne 0) { throw ('hex 长度不是偶数: ' + $h.Length) }
    $n = [int]($h.Length / 2)
    $bytes = New-Object byte[] $n
    for ($i = 0; $i -lt $n; $i++) { $bytes[$i] = [Convert]::ToByte($h.Substring($i * 2, 2), 16) }
    return , $bytes
}

function Convert-StringToHex {
    param([string]$Text)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    return (($bytes | ForEach-Object { $_.ToString('X2') }) -join '')
}

function Convert-HexToString {
    param([string]$Hex)
    $bytes = Convert-HexToBytes $Hex
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

# ---------------- 状态 ----------------
$script:bridge = $null
$script:listenerOf = @{}
$script:acceptToListener = @{}
$script:connIdOfSlot = @{}
$script:slotOfConnId = @{}
$script:wifi = $null
$script:ended = $false
$script:videoPort = 38550
$script:ffplay = $null
$script:ffmpeg = $null
$script:lastFfmpegRestart = [DateTime]::MinValue
$script:touchDown = $false
$script:calib = $false
$script:inputMode = 'soft'
$script:pairingSeen = $false
$script:logFile = $null
$script:bt = $null
$script:guiLog = $null
$script:guiQr = $null
$script:guiPin = $null
$script:guiStatus = $null

function Write-Log2 {
    param([string]$Text, [string]$Color = 'Gray')
    $stamp = Get-Date -Format 'HH:mm:ss'
    $line = "[$stamp] $Text"
    Write-Host $line -ForegroundColor $Color
    if ($script:guiLog) {
        try {
            $script:guiLog.AppendText($line + "`r`n")
            $script:guiLog.SelectionStart = $script:guiLog.TextLength
            $script:guiLog.ScrollToCaret()
        } catch { }
    }
    if ($script:logFile) { try { Add-Content -LiteralPath $script:logFile -Value $line -Encoding UTF8 } catch { } }
}

# ---------------- 协议桥 ----------------
function Get-FreePort {
    try {
        $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $l.Start()
        $port = $l.LocalEndpoint.Port
        $l.Stop()
        return $port
    } catch { return 0 }
}

function Remove-StaleBridges {
    try {
        Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match 'WirelessBridge' } |
            ForEach-Object {
                Write-Log2 ('清理残留协议桥 PID ' + $_.ProcessId) 'Yellow'
                try { Stop-Process -Id $_.ProcessId -Force } catch { }
            }
        Get-Process -Name ffmpeg -ErrorAction SilentlyContinue | ForEach-Object { try { $_.Kill() } catch { } }
    } catch { }
}

function Start-Bridge {
    if (-not $JavaExe) { throw '未找到 java.exe，请安装 JDK 17' }
    Remove-StaleBridges
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $JavaExe
    $psi.Arguments = '-Dfile.encoding=UTF-8 -cp "' + $JavaCp + '" WirelessBridge "' + $IdentityPath + '" ' + $script:bt + ' "' + $DataDir + '"'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $false
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    if ($p.HasExited) { throw 'WirelessBridge 启动失败' }
    return $p
}

function Invoke-Bridge {
    param([string]$Command, [int]$TimeoutMs = 15000)
    if (-not $script:bridge) { throw '协议桥未启动' }
    if ($script:bridge.HasExited) { throw '协议桥进程已退出' }
    $script:bridge.StandardInput.WriteLine($Command)
    $script:bridge.StandardInput.Flush()
    $result = New-Object System.Collections.Generic.List[string]
    while ($true) {
        $task = $script:bridge.StandardOutput.ReadLineAsync()
        if (-not $task.Wait($TimeoutMs)) {
            try { $script:bridge.Kill() } catch { }
            $script:bridge = $null
            throw ('协议桥 ' + $TimeoutMs + 'ms 无响应')
        }
        $line = $task.Result
        if ($null -eq $line) { $script:bridge = $null; throw '协议桥进程已退出' }
        if ($line -eq 'DONE') { break }
        $result.Add($line)
    }
    return $result
}

function Stop-Bridge {
    if ($script:bridge) {
        try { $script:bridge.StandardInput.WriteLine('QUIT'); $script:bridge.StandardInput.Flush() } catch { }
        try { if (-not $script:bridge.WaitForExit(1000)) { $script:bridge.Kill() } } catch { }
        try { $script:bridge.Dispose() } catch { }
        $script:bridge = $null
    }
}

function New-QrImage {
    param([string]$Payload)
    $png = Join-Path $QrDir 'current-qr-v2.png'
    if (Test-Path $png) { Remove-Item $png -Force -ErrorAction SilentlyContinue }
    $cp2 = $JavaCp + ';' + $ZxingJar
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $JavaExe
    $psi.Arguments = '-Dfile.encoding=UTF-8 -cp "' + $cp2 + '" QrGen "' + $Payload + '" "' + $png + '" 10'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    if (-not $p.WaitForExit(20000)) { try { $p.Kill() } catch { } }
    if (-not (Test-Path $png)) { throw '二维码生成失败' }
    return $png
}

function Find-FreeSlot {
    for ($s = 0; $s -lt 2; $s++) {
        $used = $false
        foreach ($k in $script:listenerOf.Keys) { if ($script:listenerOf[$k].slot -eq $s) { $used = $true; break } }
        foreach ($k2 in $script:slotOfConnId.Keys) { if ($k2 -eq $s) { $used = $true; break } }
        if (-not $used) { return $s }
    }
    return -1
}

function Handle-Platform {
    param([string]$Line)
    $body = $Line.Substring(5)
    $parts = $body -split '\s+'
    $kind = $parts[0]
    switch ($kind) {
        'LISTEN_RFCOMM' {
            $id = [int]$parts[1]; $channelName = $parts[2]; $uuid = $parts[3]; $acceptId = [int]$parts[4]
            $slot = Find-FreeSlot
            if ($slot -lt 0) { Write-Log2 '没有空闲 RFCOMM 槽，无法监听' 'Red'; return }
            $r = [BtNative]::StartListen($slot)
            if ($r -notmatch '^channel=(\d+)') { Write-Log2 ('监听失败: ' + $r) 'Red'; return }
            $ch = [int]$Matches[1]
            $pub = [BtNative]::PublishSdp($slot, [uint32]$ch, 'OpenHC', $uuid)
            Write-Log2 ('[' + $channelName + '] 监听通道 ' + $ch + '，SDP ' + $pub) 'Cyan'
            $script:listenerOf[$id] = @{ slot = $slot; acceptId = $acceptId; uuid = $uuid; channel = $ch }
            $script:acceptToListener[$acceptId] = $id
            $null = Invoke-Bridge ('LISTENED ' + $id + ' ' + $ch)
        }
        'RFCOMM_WRITE' {
            $id = [int]$parts[1]
            $hex = if ($parts.Length -gt 2) { $parts[2] } else { '' }
            $slot = $script:slotOfConnId[$id]
            if ($null -eq $slot) { Write-Log2 ('写入未知连接 ' + $id) 'Yellow'; return }
            $bytes = Convert-HexToBytes $hex
            $r = [BtNative]::SendBytes($slot, $bytes)
            if ($r -ne 'OK') { Write-Log2 ('发送失败(' + $id + '): ' + $r) 'Red' }
        }
        'RFCOMM_CLOSE' {
            $id = [int]$parts[1]
            if ($script:slotOfConnId.ContainsKey($id)) {
                $slot = $script:slotOfConnId[$id]
                [BtNative]::CloseConn($slot)
                $script:slotOfConnId.Remove($id)
                $script:connIdOfSlot.Remove($slot)
                Write-Log2 ('关闭连接 ' + $id) 'Yellow'
            } elseif ($script:listenerOf.ContainsKey($id)) {
                $slot = $script:listenerOf[$id].slot
                [BtNative]::CloseListener($slot)
                Write-Log2 ('关闭监听 ' + $id) 'Yellow'
            }
        }
        'START_WIFI' {
            $id = [int]$parts[1]
            $w = Get-LocalWifiInfo
            $script:wifi = $w
            if (-not $w.ssid -or -not $w.psk -or -not $w.ip) {
                Write-Log2 '本机 Wi-Fi 参数不完整，无法建网' 'Red'
                $null = Invoke-Bridge ('IOERR ' + $id + ' wifi-info-incomplete')
                return
            }
            $freq = if ($w.channel -le 14) { 2407 + 5 * $w.channel } else { 5000 + 5 * $w.channel }
            Write-Log2 ('网络：' + $w.ssid + ' / ' + $w.ip + ' / ' + $freq + 'MHz') 'Cyan'
            $cmd = 'NETWORK ' + $id + ' ' + $w.ip + ' ' + (Convert-StringToHex $w.ssid) + ' ' +
                   (Convert-StringToHex $w.bssid) + ' ' + (Convert-StringToHex $w.psk) + ' ' + $freq
            $null = Invoke-Bridge $cmd
        }
        'STOP_WIFI' { Write-Log2 '上游要求关闭网络（同网段模式下保持用户 Wi-Fi）' 'Yellow' }
        'CONNECT_RFCOMM' {
            $id = [int]$parts[1]; $channelName = $parts[2]; $uuid = $parts[3]
            $ch = 0; if ($parts.Length -gt 4 -and $parts[4] -ne '-') { $ch = [int]$parts[4] }
            $addr = $script:lastPhone
            if (-not $addr) { Write-Log2 '没有上次手机地址，无法回连' 'Red'; $null = Invoke-Bridge ('IOERR ' + $id + ' no-known-phone'); return }
            $slot = Find-FreeSlot
            if ($slot -lt 0) { Write-Log2 '没有空闲 RFCOMM 槽' 'Red'; $null = Invoke-Bridge ('IOERR ' + $id + ' no-slot'); return }
            $usedCh = $ch
            $r = ''
            if ($usedCh -le 0) {
                $sdp = Get-RfcommChannel -Address $addr -Uuid16 0xFE35
                Write-Log2 ('SDP 查询 FE35 通道: ' + $sdp) 'Cyan'
                if ($sdp -match '^\d+$') {
                    $usedCh = [int]$sdp
                    try { $script:settings.rfcommChannel = $usedCh; $null = Save-Settings $script:settings } catch { }
                }
            }
            if ($usedCh -gt 0) {
                Write-Log2 ('回连：使用指定控制通道 ' + $usedCh) 'Cyan'
                $r = [BtNative]::Connect($slot, $addr, $uuid, $usedCh)
            } elseif ([int]$script:settings.rfcommChannel -gt 0) {
                $usedCh = [int]$script:settings.rfcommChannel
                Write-Log2 ('回连：使用缓存控制通道 ' + $usedCh) 'Cyan'
                $r = [BtNative]::Connect($slot, $addr, $uuid, $usedCh)
            }
            if ($r -ne 'OK' -and $Quick) {
                Write-Log2 '启动自动回连未成功（手机不可达），直接进入扫码模式' 'Yellow'
                $script:reconnectTries = 9
                $script:pendingRestart = (Get-Date).AddMilliseconds(300)
            }
            elseif ($r -ne 'OK') {
                Write-Log2 '回连：首次需要扫描手机控制通道（最多约 25 秒，请稍候）…' 'Yellow'
                $scFrom = [Math]::Max(1, [int]$script:settings.scanFrom); $sc = [BtNative]::ConnectScan($slot, $addr, $scFrom, 30)
                if ($sc -like 'OK:*') {
                    $usedCh = [int]$sc.Substring(3)
                    $r = 'OK'
                    Write-Log2 ('回连：找到控制通道 ' + $usedCh + '（已缓存，下次秒连）') 'Green'
                    try { $script:settings.rfcommChannel = $usedCh; $null = Save-Settings $script:settings } catch { }
                } else {
                    Write-Log2 ('回连：通道扫描失败 ' + $sc + '，改用 SDP 方式再试') 'Yellow'
                    $r = [BtNative]::Connect($slot, $addr, $uuid, 0)
                    if ($r -eq 'OK') { Write-Log2 '回连：SDP 方式连接成功' 'Green' }
                    else { Write-Log2 ('回连：SDP 也失败 ' + $r) 'Red'; $r = 'ERR scan=' + $sc }
                }
            }
            $script:lastTriedCh = $usedCh
            if ($r -eq 'OK') {
                $script:connIdOfSlot[$slot] = $id
                $script:slotOfConnId[$id] = $slot
                Write-Log2 '回连成功，控制通道已建立' 'Green'
                $null = Invoke-Bridge ('CONNECTED ' + $id)
            } else {
                Write-Log2 ('回连失败: ' + $r) 'Red'
                $null = Invoke-Bridge ('IOERR ' + $id + ' connect-failed')
                $script:reconnectTries = [int]$script:reconnectTries + 1
                if ($script:reconnectTries -lt 3) {
                    Write-Log2 ('第 ' + $script:reconnectTries + ' 次回连失败，2.5 秒后重试…') 'Yellow'
                    $script:pendingRestart = (Get-Date).AddMilliseconds(2500)
                } else {
                    Write-Log2 '回连多次失败：手机可能没开 HiCar/不在附近，退回扫码模式' 'Yellow'
                    $script:reconnectTries = 0
$script:lastTriedCh = 0
                }
            }
        }
        default { Write-Log2 ('未处理的平台动作: ' + $body) 'Yellow' }
    }
}

function Handle-BridgeLine {
    param([string]$Line)
    if ($Line -like 'PLAT=*') { Handle-Platform $Line }
    elseif ($Line -like 'EVENT=PAIRING_READY*') {
        $parts = $Line -split '\s+'
        $qrText = Convert-HexToString $parts[1]
        $pin = $parts[2]
        $script:pairingSeen = $true
        Write-Log2 ('配对就绪：连接码 ' + $pin) 'Green'
        try {
            $script:settings.bleSeq = ([int]$script:settings.bleSeq + 1) % 256
            $null = Save-Settings $script:settings
            $null = Start-BleAdvertising -ModelId $script:modelId -Sequence ([int]$script:settings.bleSeq) -WithGatt
        } catch { Write-Log2 ('BLE 广播启动异常: ' + $_.Exception.Message) 'Yellow' }
        Write-Log2 ('二维码内容：' + ($qrText -replace '(pin=)\d{6}', '$1******'))
        try {
            $png = New-QrImage $qrText
            if ($script:guiQr) {
                if ($script:guiQr.Image) { $script:guiQr.Image.Dispose() }
                $script:guiQr.Image = [System.Drawing.Image]::FromFile($png)
            }
            if ($script:guiPin) { $script:guiPin.Text = '连接码：' + $pin }
            if ($script:guiStatus) { $script:guiStatus.Text = '状态：等待手机扫码'; $script:guiStatus.ForeColor = [System.Drawing.Color]::LightGreen }
        } catch { Write-Log2 ('二维码处理失败: ' + $_.Exception.Message) 'Red' }
    }
    elseif ($Line -like 'EVENT=ENDED*') {
        Write-Log2 ('会话结束: ' + $Line.Substring(12)) 'Red'
        try { Stop-BleAdvertising } catch { }
        $script:ended = $true
        if ($script:guiStatus) { $script:guiStatus.Text = '状态：会话结束'; $script:guiStatus.ForeColor = [System.Drawing.Color]::OrangeRed }
    }
    elseif ($Line -match 'EVENT=VideoNegotiated\((\d+)x(\d+)') {
        $w = [int]$Matches[1]; $h = [int]$Matches[2]
        $script:videoW = $w; $script:videoH = $h
        if ($script:videoPanel) { try { $script:videoPanel.SetVideoSize($w, $h) } catch { } }
        Write-Log2 ('协商分辨率：' + $w + 'x' + $h + '（面板与软键盘坐标已自适应）') 'Magenta'
    }
    elseif ($Line -like 'AUDIO_FORMAT=*') {
        $parts2 = $Line.Substring(13) -split ','
        if ($parts2.Count -ge 3 -and $script:audioPlayer) {
            $script:audioPlayer.SetFormat([int]$parts2[0], [int]$parts2[1], [int]$parts2[2])
            Write-Log2 ('音频格式：' + $parts2[0] + 'Hz / ' + $parts2[1] + '声道 / ' + $parts2[2] + 'bit') 'Cyan'
        }
    }
    elseif ($Line -like 'AUDIO_BYTES=*') { }
    elseif ($Line -like 'AUDIO_EVENT=*') { Write-Log2 ('音频事件: ' + $Line.Substring(12)) 'DarkGray' }
    elseif ($Line -like 'EVENT=AUDIO_FORMAT=*') {
        $parts2 = $Line.Substring(19) -split ','
        if ($parts2.Count -ge 3 -and $script:audioPlayer) {
            $script:audioPlayer.SetFormat([int]$parts2[0], [int]$parts2[1], [int]$parts2[2])
            Write-Log2 ('音频格式：' + $parts2[0] + 'Hz / ' + $parts2[1] + '声道 / ' + $parts2[2] + 'bit（已切换播放器）') 'Cyan'
        }
    }
    elseif ($Line -like 'EVENT=AUDIO_BYTES=*') { Write-Log2 ('音频已收 ' + $Line.Substring(18) + ' 字节') 'DarkGray' }
    elseif ($Line -like 'EVENT=AUDIO_*') { Write-Log2 ('音频: ' + $Line.Substring(6)) 'DarkGray' }
    elseif ($Line -like 'EVENT=*') { Write-Log2 ('事件: ' + $Line.Substring(6)) 'Cyan' }
    elseif ($Line -like 'SESSION=*') { Write-Log2 ('会话: ' + $Line.Substring(8)) 'DarkCyan' }
    elseif ($Line -like 'LOG=*') { Write-Log2 ('日志: ' + $Line.Substring(4)) 'DarkGray' }
    elseif ($Line -like 'VIDEO=*') { Write-Log2 ('已收视频帧 ' + $Line.Substring(6)) 'Magenta' }
    elseif ($Line -like 'ERR=*') { Write-Log2 ('错误: ' + $Line.Substring(4)) 'Red' }
    else { Write-Log2 $Line 'Gray' }
}

function Pump {
    if (-not $script:bridge -or $script:bridge.HasExited) { return }
    $lines = Invoke-Bridge 'PUMP'
    foreach ($ln in $lines) { Handle-BridgeLine $ln }
    for ($round = 0; $round -lt 3; $round++) {
        $more = Invoke-Bridge 'PUMP'
        if (-not $more -or $more.Count -eq 0) { break }
        foreach ($ln in $more) { Handle-BridgeLine $ln }
    }
}

function Poll-Sockets {
    foreach ($id in @($script:listenerOf.Keys)) {
        $info = $script:listenerOf[$id]
        $slot = $info.slot
        $peer = [BtNative]::PollAccept($slot)
        if ($peer -like 'ERR:*') { Write-Log2 ('接受连接出错(' + $slot + '): ' + $peer) 'Red'; continue }
        if ($peer -like 'PEER=*') {
            $remote = $peer.Substring(5)
            $acceptId = $info.acceptId
            $script:connIdOfSlot[$slot] = $acceptId
            $script:slotOfConnId[$acceptId] = $slot
            Write-Log2 ('手机连入（' + $id + ' ← ' + $remote + '）') 'Green'
            try {
                $script:lastPhone = $remote
                $cfg = Join-Path $DataDir 'last-phone.json'
                @{ address = $remote; time = (Get-Date).ToString('s') } | ConvertTo-Json | Set-Content -LiteralPath $cfg -Encoding UTF8
            } catch { }
            $null = Invoke-Bridge ('ACCEPTED ' + $acceptId + ' ' + $remote)
        }
        if ([BtNative]::HasConn($slot)) {
            $data = [BtNative]::PollRecv($slot)
            if ($data -eq 'CLOSED') {
                $cid = $script:connIdOfSlot[$slot]
                Write-Log2 ('连接关闭 ' + $cid) 'Yellow'
                if ($cid -ne $null) {
                    $script:slotOfConnId.Remove($cid)
                    $script:connIdOfSlot.Remove($slot)
                    $null = Invoke-Bridge ('CLOSED ' + $cid)
                }
            } elseif ($data -like 'ERR:*') {
                Write-Log2 ('接收出错(' + $slot + '): ' + $data) 'Red'
            } elseif ($data -and $data -like 'HEX:*') {
                $cid = $script:connIdOfSlot[$slot]
                $null = Invoke-Bridge ('DATA ' + $cid + ' ' + $data.Substring(4))
            }
        }
    }
}

function Reset-All {
    [BtNative]::ShutdownAll()
    $script:listenerOf.Clear()
    $script:acceptToListener.Clear()
    $script:connIdOfSlot.Clear()
    $script:slotOfConnId.Clear()
    $script:ended = $false
}

# ---------------- 无界面自检 ----------------
if ($Headless) {
    $script:logFile = Join-Path $LogDir ('wiresim-headless-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
    $script:bt = Get-LocalBluetoothAddress
    Write-Log2 ('=== v2 无界面自检 === 蓝牙地址 ' + $script:bt)
    $ok = $true
    try {
        $script:bridge = Start-Bridge
        Write-Log2 '协议桥已启动'
        foreach ($ln in (Invoke-Bridge 'START')) { Handle-BridgeLine $ln }
        Write-Log2 'START 已发送，进入泵循环'
        $deadline = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $deadline) {
            Pump
            Poll-Sockets
            Start-Sleep -Milliseconds 200
        }
        Write-Log2 ('监听器数量 = ' + $script:listenerOf.Count + '；配对就绪 = ' + $script:pairingSeen)
        if ($script:listenerOf.Count -eq 0) { $ok = $false }
        if (-not $script:pairingSeen) { Write-Log2 '未收到 PAIRING_READY' 'Yellow'; $ok = $false }
    } catch {
        Write-Log2 ('自检异常: ' + $_.Exception.Message) 'Red'
        $ok = $false
    } finally {
        Reset-All
        Stop-Bridge
    }
    Write-Log2 ('=== 自检结果: ' + $(if ($ok) { '通过' } else { '失败' }) + ' ===')
    exit $(if ($ok) { 0 } else { 1 })
}

# ---------------- 图形界面 ----------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

try {
    $script:instanceMutex = New-Object System.Threading.Mutex($false, 'Global\OPENHC-PC.WirelessSim')
    if (-not $script:instanceMutex.WaitOne(0)) {
        [void][System.Windows.Forms.MessageBox]::Show('已有一个 OPENHC-PC 在运行', 'OpenHC', 'OK', 'Warning')
        exit 0
    }
} catch { }

$script:settings = Load-Settings
$script:logFile = New-LogFile -Dir $LogDir -Keep ([int]$script:settings.keepLogs)
$script:bt = Get-LocalBluetoothAddress
$script:compact = $false
$script:autoRecover = $true
$script:pendingRestart = $null
$script:restarting = $false
$script:online = $false
$script:fullscreen = $false
$script:reconnectTries = 0
$script:lastTriedCh = 0
$script:videoW = 1280
$script:videoH = 720
$script:lastNormalBorder = $null

# ---------------- 布局 ----------------
function Apply-FullLayout {
    $form.ClientSize = New-Object System.Drawing.Size(1164, 743)
    $script:guiTitle.Visible = $true; $script:guiTitle.Location = New-Object System.Drawing.Point(20, 10)
    $script:guiStatus.Visible = $true; $script:guiStatus.Location = New-Object System.Drawing.Point(22, 50); $script:guiStatus.Size = New-Object System.Drawing.Size(900, 24)
    $script:info.Visible = $true
    $script:guiQr.Visible = $true
    $script:hint.Visible = $true
    $script:guiPin.Visible = $true
    $script:guiLog.Visible = $true
    $script:lblScreen.Visible = $true
    $script:videoPanel.Location = New-Object System.Drawing.Point(340, 104)
    $script:videoPanel.Size = New-Object System.Drawing.Size(800, 450)
    $script:txtInput.Visible = $true; $script:txtInput.Location = New-Object System.Drawing.Point(22, 470); $script:txtInput.Size = New-Object System.Drawing.Size(180, 26)
    $script:btnSend.Visible = $true; $script:btnSend.Location = New-Object System.Drawing.Point(208, 468); $script:btnSend.Size = New-Object System.Drawing.Size(92, 28)
    $script:btnBack.Visible = $true; $script:btnBack.Location = New-Object System.Drawing.Point(22, 506)
    $script:btnVolDown.Visible = $true; $script:btnVolDown.Location = New-Object System.Drawing.Point(94, 506)
    $script:btnVolUp.Visible = $true; $script:btnVolUp.Location = New-Object System.Drawing.Point(166, 506)
    $script:btnLang.Visible = $true; $script:btnLang.Location = New-Object System.Drawing.Point(238, 506)
    $script:btnMode.Visible = $true; $script:btnMode.Location = New-Object System.Drawing.Point(22, 540)
    $script:btnCalib.Visible = $true; $script:btnCalib.Location = New-Object System.Drawing.Point(114, 540)
    $script:btnPinyinTest.Visible = $true; $script:btnPinyinTest.Location = New-Object System.Drawing.Point(174, 540)
    $script:btnHome.Visible = $true; $script:btnHome.Location = New-Object System.Drawing.Point(22, 574)
    $script:btnRecent.Visible = $true; $script:btnRecent.Location = New-Object System.Drawing.Point(94, 574)
    $script:btnLock.Visible = $true; $script:btnLock.Location = New-Object System.Drawing.Point(166, 574)
    $script:btnKeyShot.Visible = $true; $script:btnKeyShot.Location = New-Object System.Drawing.Point(238, 574)
    $script:btnStart.Visible = $true; $script:btnStart.Location = New-Object System.Drawing.Point(340, 700)
    $script:btnStop.Visible = $true; $script:btnStop.Location = New-Object System.Drawing.Point(458, 700)
    $script:btnPlay.Visible = $true; $script:btnPlay.Location = New-Object System.Drawing.Point(556, 700)
    $script:btnFolder.Visible = $true; $script:btnFolder.Location = New-Object System.Drawing.Point(654, 700)
    $script:btnShotSave.Visible = $true; $script:btnShotSave.Location = New-Object System.Drawing.Point(772, 700)
    $script:btnCompactToggle.Visible = $true; $script:btnCompactToggle.Location = New-Object System.Drawing.Point(850, 700)
    $script:chkAuto.Visible = $true; $script:chkAuto.Location = New-Object System.Drawing.Point(950, 706)
}

function Apply-CompactLayout {
    $form.ClientSize = New-Object System.Drawing.Size(984, 660)
    $script:guiTitle.Visible = $false
    $script:guiStatus.Visible = $true; $script:guiStatus.Location = New-Object System.Drawing.Point(10, 4); $script:guiStatus.Size = New-Object System.Drawing.Size(700, 20)
    $script:info.Visible = $false
    $script:guiQr.Visible = $false
    $script:hint.Visible = $false
    $script:guiPin.Visible = $false
    $script:guiLog.Visible = $false
    $script:lblScreen.Visible = $false
    $script:videoPanel.Location = New-Object System.Drawing.Point(8, 28)
    $script:videoPanel.Size = New-Object System.Drawing.Size(968, 545)
    $script:txtInput.Visible = $true; $script:txtInput.Location = New-Object System.Drawing.Point(10, 582); $script:txtInput.Size = New-Object System.Drawing.Size(300, 26)
    $script:btnSend.Visible = $true; $script:btnSend.Location = New-Object System.Drawing.Point(318, 580); $script:btnSend.Size = New-Object System.Drawing.Size(80, 28)
    $script:btnBack.Visible = $true; $script:btnBack.Location = New-Object System.Drawing.Point(10, 616)
    $script:btnVolDown.Visible = $true; $script:btnVolDown.Location = New-Object System.Drawing.Point(80, 616)
    $script:btnVolUp.Visible = $true; $script:btnVolUp.Location = New-Object System.Drawing.Point(150, 616)
    $script:btnLang.Visible = $true; $script:btnLang.Location = New-Object System.Drawing.Point(220, 616)
    $script:btnMode.Visible = $true; $script:btnMode.Location = New-Object System.Drawing.Point(282, 616)
    $script:btnCompactToggle.Visible = $true; $script:btnCompactToggle.Location = New-Object System.Drawing.Point(368, 616)
    $script:btnStop.Visible = $true; $script:btnStop.Location = New-Object System.Drawing.Point(454, 616)
    $script:btnShotSave.Visible = $true; $script:btnShotSave.Location = New-Object System.Drawing.Point(516, 616)
    $script:btnStart.Visible = $false
    $script:btnPlay.Visible = $false
    $script:btnFolder.Visible = $false
    $script:btnCalib.Visible = $false
    $script:btnPinyinTest.Visible = $false
    $script:btnHome.Visible = $false
    $script:btnRecent.Visible = $false
    $script:btnLock.Visible = $false
    $script:btnKeyShot.Visible = $false
    $script:chkAuto.Visible = $false
}

function Reflow {
    if (-not $script:videoPanel) { return }
    $cw = [Math]::Max(640, $form.ClientSize.Width)
    $ch = [Math]::Max(420, $form.ClientSize.Height)
    if ($script:compact -or $script:fullscreen) {
        $barH = 84
        $script:guiStatus.Size = New-Object System.Drawing.Size(($cw - 20), 20)
        $script:videoPanel.Location = New-Object System.Drawing.Point(8, 26)
        $script:videoPanel.Size = New-Object System.Drawing.Size(($cw - 16), [Math]::Max(240, $ch - 26 - $barH - 6))
        $script:txtInput.Location = New-Object System.Drawing.Point(10, ($ch - $barH + 6))
        $script:txtInput.Size = New-Object System.Drawing.Size(300, 26)
        $script:btnSend.Location = New-Object System.Drawing.Point(318, ($ch - $barH + 4))
        $rowY = $ch - 48
        $x = 10
        foreach ($b in @($script:btnBack, $script:btnVolDown, $script:btnVolUp, $script:btnLang, $script:btnMode, $script:btnCompactToggle, $script:btnStop, $script:btnReconnect, $script:btnMute)) {
            $b.Location = New-Object System.Drawing.Point($x, $rowY)
            $x += $b.Width + 6
        }
        $script:btnShotSave.Location = New-Object System.Drawing.Point(($cw - 86), $rowY)
        if ($script:btnFull) { $script:btnFull.Location = New-Object System.Drawing.Point(($cw - 168), $rowY) }
    } else {
        $script:guiStatus.Size = New-Object System.Drawing.Size(($cw - 40), 24)
        $videoW = [Math]::Max(320, $cw - 360)
        $videoH = [Math]::Max(200, $ch - 104 - 160)
        $script:videoPanel.Location = New-Object System.Drawing.Point(340, 104)
        $script:videoPanel.Size = New-Object System.Drawing.Size($videoW, $videoH)
        $script:lblScreen.Location = New-Object System.Drawing.Point(340, (104 + $videoH + 4))
        $script:guiLog.Location = New-Object System.Drawing.Point(340, (104 + $videoH + 24))
        $script:guiLog.Size = New-Object System.Drawing.Size($videoW, [Math]::Max(80, $ch - (104 + $videoH + 24) - 50))
        $rowY = $ch - 44
        $x = 340
        foreach ($b in @($script:btnStart, $script:btnStop, $script:btnPlay, $script:btnFolder, $script:btnReconnect)) {
            $b.Location = New-Object System.Drawing.Point($x, $rowY)
            $x += $b.Width + 6
        }
        $script:btnShotSave.Location = New-Object System.Drawing.Point($x, $rowY); $x += $script:btnShotSave.Width + 6
        $script:btnCompactToggle.Location = New-Object System.Drawing.Point($x, $rowY); $x += $script:btnCompactToggle.Width + 6
        $script:chkAuto.Location = New-Object System.Drawing.Point($x, ($rowY + 6))
        if ($script:btnFull) { $script:btnFull.Location = New-Object System.Drawing.Point(($cw - 96), $rowY) }
    }
    $script:lblScreen.Visible = (-not ($script:compact -or $script:fullscreen))
}

function Toggle-Fullscreen {
    try {
        if (-not $script:fullscreen) {
            $script:lastNormalBorder = $form.FormBorderStyle
            $script:fullscreen = $true
            Switch-Layout $true
            $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
            $form.WindowState = [System.Windows.Forms.FormWindowState]::Maximized
            if ($script:btnFull) { $script:btnFull.Text = '退出全屏' }
        } else {
            $script:fullscreen = $false
$script:reconnectTries = 0
$script:lastTriedCh = 0
$script:videoW = 1280
$script:videoH = 720
            $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
            if ($script:lastNormalBorder) { $form.FormBorderStyle = $script:lastNormalBorder } else { $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::Sizable }
            Switch-Layout $false
            if ($script:btnFull) { $script:btnFull.Text = '全屏' }
        }
        Start-Sleep -Milliseconds 60
        Reflow
    } catch { Write-Log2 ('全屏切换失败: ' + $_.Exception.Message) 'Red' }
}

function Switch-Layout {
    param([bool]$Compact)
    if ($script:compact -eq $Compact) { return }
    $script:compact = $Compact
    if ($Compact) { Apply-CompactLayout } else { Apply-FullLayout }
    $script:btnCompactToggle.Text = if ($Compact) { '完整模式' } else { '精简模式' }
    Reflow
}

# ---------------- 会话管理 ----------------
function Get-LastPhone {
    try {
        $cfg = Join-Path $DataDir 'last-phone.json'
        if (Test-Path $cfg) {
            $o = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($o.address -match '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$') { return ($o.address.ToUpper()) }
        }
    } catch { }
    return $null
}

function Start-Reconnect {
    param([switch]$Quick)
    $script:reconnectTries = 0
$script:lastTriedCh = 0
    $addr = $script:lastPhone
    if (-not $addr) { Write-Log2 '还没有回连记录，请先扫码一次' 'Yellow'; return }
    try {
        try { $timer.Stop() } catch { }
        try { if ($script:bridge -and -not $script:bridge.HasExited) { $null = Invoke-Bridge 'STOP' } } catch { }
        try { Stop-Bridge } catch { }
        try { Stop-Ffplay } catch { }
        try { Stop-AudioPlay } catch { }
        Reset-All
        $script:ended = $false
        $script:videoPort = Get-FreePort
        $script:audioPort = Get-FreePort
        $script:bridge = Start-Bridge
        foreach ($ln in (Invoke-Bridge ('START_RECONNECT ' + $addr + ' ' + (Convert-StringToHex 'phone')))) { Handle-BridgeLine $ln }
        foreach ($ln in (Invoke-Bridge ('VIDEO_PORT ' + $script:videoPort))) { }
        Start-Ffplay
        Start-AudioPlay
        if ($script:guiStatus) { $script:guiStatus.Text = '状态：正在回连手机…'; $script:guiStatus.ForeColor = [System.Drawing.Color]::LightBlue }
        $timer.Start()
        $script:btnStart.Enabled = $false
        $script:btnStop.Enabled = $true
    } catch {
        Write-Log2 ('回连启动失败: ' + $_.Exception.Message + '，回退到扫码模式') 'Yellow'
        try { Stop-Bridge } catch { }
        $script:pendingRestart = (Get-Date)
    }
}

function Start-Session {
    try {
        try { $timer.Stop() } catch { }
        try { if ($script:bridge -and -not $script:bridge.HasExited) { $null = Invoke-Bridge 'STOP' } } catch { }
        try { Stop-Bridge } catch { }
        try { Stop-Ffplay } catch { }
        try { Stop-AudioPlay } catch { }
        Reset-All
        $script:ended = $false
        $script:videoPort = Get-FreePort
        $script:audioPort = Get-FreePort
        $script:bridge = Start-Bridge
        Write-Log2 ('蓝牙地址 ' + $script:bt + '；日志 ' + $script:logFile + '；端口 视频=' + $script:videoPort + ' 音频=' + $script:audioPort) 'Gray'
        foreach ($ln in (Invoke-Bridge 'START')) { Handle-BridgeLine $ln }
        $vp = -1
        foreach ($ln in (Invoke-Bridge ('VIDEO_PORT ' + $script:videoPort))) {
            if ($ln -like 'VIDEO_LISTEN=*') { $vp = [int]$ln.Substring(13); Write-Log2 ('视频推流端口 ' + $vp) 'DarkGray' }
            elseif ($ln -like 'ERR=*') { Write-Log2 ('视频端口失败: ' + $ln.Substring(4)) 'Yellow' }
            elseif ($ln) { Handle-BridgeLine $ln }
        }
        if ($vp -gt 0) { $script:videoPort = $vp }
        Start-Ffplay
        Start-AudioPlay
        if ($script:guiStatus) { $script:guiStatus.Text = '状态：启动中…'; $script:guiStatus.ForeColor = [System.Drawing.Color]::LightBlue }
        $timer.Start()
        $script:btnStart.Enabled = $false
        $script:btnStop.Enabled = $true
        return $true
    } catch {
        Write-Log2 ('启动失败: ' + $_.Exception.Message) 'Red'
        try { Stop-Ffplay } catch { }
        try { Stop-Bridge } catch { }
        if ($script:guiStatus) { $script:guiStatus.Text = '状态：启动失败'; $script:guiStatus.ForeColor = [System.Drawing.Color]::Red }
        $script:btnStart.Enabled = $true
        $script:btnStop.Enabled = $false
        return $false
    }
}

function Stop-Session {
    try { Stop-BleAdvertising } catch { }
    try { $timer.Stop() } catch { }
    try { if ($script:bridge -and -not $script:bridge.HasExited) { $null = Invoke-Bridge 'STOP' } } catch { }
    try { Stop-Ffplay } catch { }
    try { Stop-AudioPlay } catch { }
    try { Reset-All } catch { }
    try { Stop-Bridge } catch { }
    $script:online = $false
$script:fullscreen = $false
$script:reconnectTries = 0
$script:lastTriedCh = 0
$script:videoW = 1280
$script:videoH = 720
$script:lastNormalBorder = $null
    $script:pendingRestart = $null
    if ($script:guiStatus) { $script:guiStatus.Text = '状态：已停止'; $script:guiStatus.ForeColor = [System.Drawing.Color]::Gray }
    $script:btnStart.Enabled = $true
    $script:btnStop.Enabled = $false
}

function Restart-Session {
    if ($script:restarting) { return }
    $script:restarting = $true
    try {
        Write-Log2 '自动重建会话…' 'Yellow'
        try { $timer.Stop() } catch { }
        try { if ($script:bridge -and -not $script:bridge.HasExited) { $null = Invoke-Bridge 'STOP' } } catch { }
        try { Stop-Ffplay } catch { }
        try { Stop-AudioPlay } catch { }
        try { Reset-All } catch { }
        try { Stop-Bridge } catch { }
        Start-Sleep -Milliseconds 900
        if (Start-Session) { Write-Log2 '已重建，等待手机重新扫码' 'Green' }
        else { Write-Log2 '自动重建失败，请手动点「启动监听」' 'Red' }
    } finally {
        $script:restarting = $false
    }
}

function Schedule-Restart {
    if ($script:autoRecover -and -not $script:restarting) {
        $script:pendingRestart = (Get-Date).AddMilliseconds(1500)
    }
}

# ---------------- 事件处理（覆盖基础版，加入布局联动） ----------------
function Handle-BridgeLine {
    param([string]$Line)
    if ($Line -like 'PLAT=*') { Handle-Platform $Line }
    elseif ($Line -like 'EVENT=PAIRING_READY*') {
        $parts = $Line -split '\s+'
        $qrText = Convert-HexToString $parts[1]
        $pin = $parts[2]
        $script:pairingSeen = $true
        $script:online = $false
$script:fullscreen = $false
$script:reconnectTries = 0
$script:lastTriedCh = 0
$script:videoW = 1280
$script:videoH = 720
$script:lastNormalBorder = $null
        if ($script:compact) { Switch-Layout $false }
        Write-Log2 ('配对就绪：连接码 ' + $pin) 'Green'
        try {
            $script:settings.bleSeq = ([int]$script:settings.bleSeq + 1) % 256
            $null = Save-Settings $script:settings
            $null = Start-BleAdvertising -ModelId $script:modelId -Sequence ([int]$script:settings.bleSeq) -WithGatt
        } catch { Write-Log2 ('BLE 广播启动异常: ' + $_.Exception.Message) 'Yellow' }
        try {
            $png = New-QrImage $qrText
            if ($script:guiQr) {
                if ($script:guiQr.Image) { $script:guiQr.Image.Dispose() }
                $script:guiQr.Image = [System.Drawing.Image]::FromFile($png)
            }
            if ($script:guiPin) { $script:guiPin.Text = '连接码：' + $pin }
            if ($script:guiStatus) { $script:guiStatus.Text = '状态：等待手机扫码'; $script:guiStatus.ForeColor = [System.Drawing.Color]::LightGreen }
        } catch { Write-Log2 ('二维码处理失败: ' + $_.Exception.Message) 'Red' }
    }
    elseif ($Line -like 'SESSION=PhoneConnected*') {
        $script:online = $true
        $script:reconnectTries = 0
$script:lastTriedCh = 0
        $script:lastTriedCh = 0
        Write-Log2 ('手机已上屏：' + $Line.Substring(8)) 'Green'
        Switch-Layout $true
        if ($script:guiStatus) { $script:guiStatus.Text = '状态：已连接（精简模式）'; $script:guiStatus.ForeColor = [System.Drawing.Color]::LightGreen }
    }
    elseif ($Line -like 'SESSION=VideoStarted*') {
        Write-Log2 ('视频开始：' + $Line.Substring(8)) 'Magenta'
    }
    elseif ($Line -like 'EVENT=ENDED*') {
        Write-Log2 ('会话结束: ' + $Line.Substring(12)) 'Red'
        try { Stop-BleAdvertising } catch { }
        $script:ended = $true
        $script:online = $false
        # 回连到的是手机其它蓝牙服务（握手超时）→ 换下一个通道重试
        if ($Line -match '蓝牙控制通道失败' -and $script:lastTriedCh -gt 0 -and [int]$script:reconnectTries -lt 8) {
            $next = [int]$script:lastTriedCh + 1
            Write-Log2 ('通道 ' + $script:lastTriedCh + ' 不是 HiCar 控制服务，改试通道 ' + $next) 'Yellow'
            try {
                $script:settings.scanFrom = $next
                $script:settings.rfcommChannel = 0
                $null = Save-Settings $script:settings
            } catch { }
            $script:reconnectTries = [int]$script:reconnectTries + 1
            $script:pendingRestart = (Get-Date).AddMilliseconds(1200)
        }
$script:fullscreen = $false
$script:reconnectTries = 0
$script:lastTriedCh = 0
$script:videoW = 1280
$script:videoH = 720
$script:lastNormalBorder = $null
        if ($script:compact) { Switch-Layout $false }
        if ($script:guiStatus) { $script:guiStatus.Text = '状态：会话结束，准备重建…'; $script:guiStatus.ForeColor = [System.Drawing.Color]::OrangeRed }
        Schedule-Restart
    }
    elseif ($Line -match 'EVENT=VideoNegotiated\((\d+)x(\d+)') {
        $w = [int]$Matches[1]; $h = [int]$Matches[2]
        $script:videoW = $w; $script:videoH = $h
        if ($script:videoPanel) { try { $script:videoPanel.SetVideoSize($w, $h) } catch { } }
        Write-Log2 ('协商分辨率：' + $w + 'x' + $h + '（面板与软键盘坐标已自适应）') 'Magenta'
    }
    elseif ($Line -like 'AUDIO_FORMAT=*') {
        $parts2 = $Line.Substring(13) -split ','
        if ($parts2.Count -ge 3 -and $script:audioPlayer) {
            $script:audioPlayer.SetFormat([int]$parts2[0], [int]$parts2[1], [int]$parts2[2])
            Write-Log2 ('音频格式：' + $parts2[0] + 'Hz / ' + $parts2[1] + '声道 / ' + $parts2[2] + 'bit') 'Cyan'
        }
    }
    elseif ($Line -like 'AUDIO_BYTES=*') { }
    elseif ($Line -like 'AUDIO_EVENT=*') { Write-Log2 ('音频事件: ' + $Line.Substring(12)) 'DarkGray' }
    elseif ($Line -like 'EVENT=AUDIO_FORMAT=*') {
        $parts2 = $Line.Substring(19) -split ','
        if ($parts2.Count -ge 3 -and $script:audioPlayer) {
            $script:audioPlayer.SetFormat([int]$parts2[0], [int]$parts2[1], [int]$parts2[2])
            Write-Log2 ('音频格式：' + $parts2[0] + 'Hz / ' + $parts2[1] + '声道 / ' + $parts2[2] + 'bit（已切换播放器）') 'Cyan'
        }
    }
    elseif ($Line -like 'EVENT=AUDIO_BYTES=*') { Write-Log2 ('音频已收 ' + $Line.Substring(18) + ' 字节') 'DarkGray' }
    elseif ($Line -like 'EVENT=AUDIO_*') { Write-Log2 ('音频: ' + $Line.Substring(6)) 'DarkGray' }
    elseif ($Line -like 'EVENT=*') { Write-Log2 ('事件: ' + $Line.Substring(6)) 'Cyan' }
    elseif ($Line -like 'SESSION=*') { Write-Log2 ('会话: ' + $Line.Substring(8)) 'DarkCyan' }
    elseif ($Line -like 'LOG=*') { Write-Log2 ('日志: ' + $Line.Substring(4)) 'DarkGray' }
    elseif ($Line -like 'VIDEO=*') { Write-Log2 ('已收视频帧 ' + $Line.Substring(6)) 'Magenta' }
    elseif ($Line -like 'ERR=*') { Write-Log2 ('错误: ' + $Line.Substring(4)) 'Red' }
    else { Write-Log2 $Line 'Gray' }
}

# ---------------- 窗体与控件 ----------------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'OPENHC-PC — HiCar 车机模拟器'
$form.StartPosition = 'CenterScreen'
$form.BackColor = [System.Drawing.Color]::FromArgb(28, 28, 32)
$form.ForeColor = [System.Drawing.Color]::White
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$form.MinimumSize = New-Object System.Drawing.Size(760, 500)
$form.MaximizeBox = $true
$form.KeyPreview = $true

$script:guiTitle = New-Object System.Windows.Forms.Label
$script:guiTitle.Text = 'OPENHC-PC'
$script:guiTitle.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 16, [System.Drawing.FontStyle]::Bold)
$script:guiTitle.ForeColor = [System.Drawing.Color]::FromArgb(120, 200, 255)
$script:guiTitle.Size = New-Object System.Drawing.Size(520, 34)
$form.Controls.Add($script:guiTitle)

$script:guiStatus = New-Object System.Windows.Forms.Label
$script:guiStatus.Text = '状态：未启动'
$script:guiStatus.ForeColor = [System.Drawing.Color]::FromArgb(255, 200, 90)
$form.Controls.Add($script:guiStatus)

$script:info = New-Object System.Windows.Forms.Label
$script:info.Text = '蓝牙：' + $script:bt + '    上游：WirelessReceiverSession + SocketRunner'
$script:info.Size = New-Object System.Drawing.Size(900, 22)
$script:info.ForeColor = [System.Drawing.Color]::Gray
$form.Controls.Add($script:info)

$script:guiQr = New-Object System.Windows.Forms.PictureBox
$script:guiQr.Location = New-Object System.Drawing.Point(22, 104); $script:guiQr.Size = New-Object System.Drawing.Size(300, 300)
$script:guiQr.SizeMode = 'Zoom'; $script:guiQr.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($script:guiQr)

$script:hint = New-Object System.Windows.Forms.Label
$script:hint.Text = '手机 HiCar → 扫码；画面里可点/拖'
$script:hint.Size = New-Object System.Drawing.Size(300, 26)
$script:hint.Location = New-Object System.Drawing.Point(22, 412)
$script:hint.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 11, [System.Drawing.FontStyle]::Bold)
$script:hint.ForeColor = [System.Drawing.Color]::FromArgb(120, 255, 160)
$form.Controls.Add($script:hint)

$script:guiPin = New-Object System.Windows.Forms.Label
$script:guiPin.Text = '连接码：------'
$script:guiPin.Size = New-Object System.Drawing.Size(300, 26)
$script:guiPin.Location = New-Object System.Drawing.Point(22, 438)
$script:guiPin.Font = New-Object System.Drawing.Font('Consolas', 13, [System.Drawing.FontStyle]::Bold)
$script:guiPin.ForeColor = [System.Drawing.Color]::FromArgb(255, 200, 90)
$form.Controls.Add($script:guiPin)

$script:guiLog = New-Object System.Windows.Forms.TextBox
$script:guiLog.Multiline = $true; $script:guiLog.ScrollBars = 'Vertical'; $script:guiLog.ReadOnly = $true
$script:guiLog.Location = New-Object System.Drawing.Point(340, 580); $script:guiLog.Size = New-Object System.Drawing.Size(800, 110)
$script:guiLog.BackColor = [System.Drawing.Color]::FromArgb(18, 18, 22)
$script:guiLog.ForeColor = [System.Drawing.Color]::FromArgb(140, 255, 140)
$script:guiLog.Font = New-Object System.Drawing.Font('Consolas', 9)
$form.Controls.Add($script:guiLog)

$script:videoPanel = New-Object RawVideoPanel(1280, 720)
$script:videoPanel.Location = New-Object System.Drawing.Point(340, 104)
$script:videoPanel.Size = New-Object System.Drawing.Size(800, 450)
$script:videoPanel.BackColor = [System.Drawing.Color]::Black
$script:videoPanel.add_TouchEvent({
        param($act, $x, $y)
        if ($script:calib) {
            if ($act -eq 0) { Write-Log2 ('校准坐标: ' + $x + ',' + $y) 'Magenta' }
            return
        }
        $name = if ($act -eq 0) { 'DOWN' } elseif ($act -eq 1) { 'MOVE' } else { 'UP' }
        Send-Touch $name $x $y
    })
$script:videoPanel.add_WheelEvent({
        param($delta)
        $dir = if ($delta -gt 0) { 1 } else { -1 }
        Send-Swipe (140 * $dir)
    })
$form.Controls.Add($script:videoPanel)

$script:lblScreen = New-Object System.Windows.Forms.Label
$script:lblScreen.Text = '手机画面（点击/拖动操作）'
$script:lblScreen.Location = New-Object System.Drawing.Point(340, 556); $script:lblScreen.Size = New-Object System.Drawing.Size(300, 18)
$script:lblScreen.ForeColor = [System.Drawing.Color]::Gray
$form.Controls.Add($script:lblScreen)

$script:txtInput = New-Object System.Windows.Forms.TextBox
$form.Controls.Add($script:txtInput)

$script:btnSend = New-Object System.Windows.Forms.Button
$script:btnSend.Text = '发送回车'; $script:btnSend.Size = New-Object System.Drawing.Size(92, 28)
$form.Controls.Add($script:btnSend)

$script:btnBack = New-Object System.Windows.Forms.Button
$script:btnBack.Text = '返回'; $script:btnBack.Size = New-Object System.Drawing.Size(68, 28)
$form.Controls.Add($script:btnBack)

$script:btnVolDown = New-Object System.Windows.Forms.Button
$script:btnVolDown.Text = '音量-'; $script:btnVolDown.Size = New-Object System.Drawing.Size(68, 28)
$form.Controls.Add($script:btnVolDown)

$script:btnVolUp = New-Object System.Windows.Forms.Button
$script:btnVolUp.Text = '音量+'; $script:btnVolUp.Size = New-Object System.Drawing.Size(68, 28)
$form.Controls.Add($script:btnVolUp)

$script:btnLang = New-Object System.Windows.Forms.Button
$script:btnLang.Text = '中英'; $script:btnLang.Size = New-Object System.Drawing.Size(64, 28)
$form.Controls.Add($script:btnLang)

$script:btnMode = New-Object System.Windows.Forms.Button
$script:btnMode.Text = '键盘:软键'; $script:btnMode.Size = New-Object System.Drawing.Size(88, 28)
$form.Controls.Add($script:btnMode)

$script:btnCalib = New-Object System.Windows.Forms.Button
$script:btnCalib.Text = '校准'; $script:btnCalib.Size = New-Object System.Drawing.Size(56, 28)
$form.Controls.Add($script:btnCalib)

$script:btnPinyinTest = New-Object System.Windows.Forms.Button
$script:btnPinyinTest.Text = '拼音测试'; $script:btnPinyinTest.Size = New-Object System.Drawing.Size(82, 28)
$form.Controls.Add($script:btnPinyinTest)

$script:btnHome = New-Object System.Windows.Forms.Button
$script:btnHome.Text = '主页'; $script:btnHome.Size = New-Object System.Drawing.Size(68, 28)
$form.Controls.Add($script:btnHome)

$script:btnRecent = New-Object System.Windows.Forms.Button
$script:btnRecent.Text = '最近'; $script:btnRecent.Size = New-Object System.Drawing.Size(68, 28)
$form.Controls.Add($script:btnRecent)

$script:btnLock = New-Object System.Windows.Forms.Button
$script:btnLock.Text = '锁屏'; $script:btnLock.Size = New-Object System.Drawing.Size(68, 28)
$form.Controls.Add($script:btnLock)

$script:btnKeyShot = New-Object System.Windows.Forms.Button
$script:btnKeyShot.Text = '截屏键'; $script:btnKeyShot.Size = New-Object System.Drawing.Size(68, 28)
$form.Controls.Add($script:btnKeyShot)

$script:btnStart = New-Object System.Windows.Forms.Button
$script:btnStart.Text = '启动监听'; $script:btnStart.Size = New-Object System.Drawing.Size(110, 34)
$form.Controls.Add($script:btnStart)

$script:btnMute = New-Object System.Windows.Forms.Button
$script:btnMute.Text = '静音'; $script:btnMute.Size = New-Object System.Drawing.Size(64, 28)
$form.Controls.Add($script:btnMute)

$script:btnReconnect = New-Object System.Windows.Forms.Button
$script:btnReconnect.Text = '回连上次手机'; $script:btnReconnect.Size = New-Object System.Drawing.Size(110, 34)
$form.Controls.Add($script:btnReconnect)

$script:btnStop = New-Object System.Windows.Forms.Button
$script:btnStop.Text = '停止'; $script:btnStop.Size = New-Object System.Drawing.Size(90, 34); $script:btnStop.Enabled = $false
$form.Controls.Add($script:btnStop)

$script:btnPlay = New-Object System.Windows.Forms.Button
$script:btnPlay.Text = '播放视频'; $script:btnPlay.Size = New-Object System.Drawing.Size(90, 34)
$form.Controls.Add($script:btnPlay)

$script:btnFolder = New-Object System.Windows.Forms.Button
$script:btnFolder.Text = '打开日志目录'; $script:btnFolder.Size = New-Object System.Drawing.Size(110, 34)
$form.Controls.Add($script:btnFolder)

$script:btnShotSave = New-Object System.Windows.Forms.Button
$script:btnShotSave.Text = '截图'; $script:btnShotSave.Size = New-Object System.Drawing.Size(70, 34)
$form.Controls.Add($script:btnShotSave)

$script:btnFull = New-Object System.Windows.Forms.Button
$script:btnFull.Text = '全屏'; $script:btnFull.Size = New-Object System.Drawing.Size(76, 34)
$form.Controls.Add($script:btnFull)

$script:btnCompactToggle = New-Object System.Windows.Forms.Button
$script:btnCompactToggle.Text = '精简模式'; $script:btnCompactToggle.Size = New-Object System.Drawing.Size(90, 34)
$form.Controls.Add($script:btnCompactToggle)

$script:chkAutoReconnect = New-Object System.Windows.Forms.CheckBox
$script:chkAutoReconnect.Text = '启动自动回连'; $script:chkAutoReconnect.Size = New-Object System.Drawing.Size(120, 22)
$script:chkAutoReconnect.ForeColor = [System.Drawing.Color]::Gray
$script:chkAutoReconnect.Checked = [bool]$script:settings.autoReconnect
$form.Controls.Add($script:chkAutoReconnect)

$script:chkAuto = New-Object System.Windows.Forms.CheckBox
$script:chkAuto.Text = '断线自动重建'; $script:chkAuto.Checked = $true
$script:chkAuto.ForeColor = [System.Drawing.Color]::Gray; $script:chkAuto.Size = New-Object System.Drawing.Size(130, 22)
$form.Controls.Add($script:chkAuto)

# ---------------- 事件绑定 ----------------
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 250
$timer.add_Tick({
        try {
            if ($script:bridge -and $script:bridge.HasExited) {
                Write-Log2 '协议桥意外退出，准备重建' 'Red'
                try { Stop-Ffplay } catch { }
                try { Reset-All } catch { }
                try { Stop-Bridge } catch { }
                Schedule-Restart
            } elseif ($script:bridge) { Pump; Poll-Sockets; Poll-Mouse }
            if ($script:ffmpeg -and $script:ffmpeg.HasExited -and -not $script:restarting -and
                ((Get-Date) - $script:lastFfmpegRestart).TotalSeconds -gt 3) {
                $script:lastFfmpegRestart = Get-Date
                Write-Log2 '画面解码器已退出，尝试重启' 'Yellow'
                try { Show-FfmpegError } catch { }
                $script:ffmpeg = $null
                if ($script:bridge -and -not $script:bridge.HasExited) { Start-Ffplay }
            }
            if ($script:audioPlayer -and -not $script:audioPlayer.Connected -and $script:online) {
                $now2 = Get-Date
                if (-not $script:lastAudioWarn -or ($now2 - $script:lastAudioWarn).TotalSeconds -gt 5) {
                    $script:lastAudioWarn = $now2
                    Write-Log2 ('音频客户端未连上（错误: ' + $script:audioPlayer.LastError + '，端口 ' + $script:audioPort + '）') 'Yellow'
                }
            }
            if ($script:pendingRestart -and (Get-Date) -ge $script:pendingRestart) {
                $script:pendingRestart = $null
                if ($script:reconnectTries -gt 0 -and $script:reconnectTries -lt 3 -and $script:lastPhone) {
                    Write-Log2 '重新尝试回连…' 'Cyan'
                    Start-Reconnect
                } else {
                    Restart-Session
                }
            }
        } catch {
            Write-Log2 ('轮询异常: ' + $_.Exception.Message) 'Red'
        }
    })

$script:btnStart.add_Click({
        $script:btnStart.Enabled = $false
        $form.UseWaitCursor = $true
        try { $null = Start-Session } finally { $form.UseWaitCursor = $false }
    })

$script:btnStop.add_Click({ Stop-Session })

$script:btnPlay.add_Click({ Start-Process explorer.exe -ArgumentList ('"' + (Join-Path $DataDir 'video.h264') + '"') })
$script:btnFolder.add_Click({ Start-Process explorer.exe -ArgumentList ('"' + $LogDir + '"') })

$script:btnShotSave.add_Click({
        try {
            if (-not $script:videoPanel) { return }
            $png = Join-Path $LogDir ('screen-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.png')
            $script:videoPanel.SaveSnapshot($png)
            Write-Log2 ('已保存当前画面: ' + $png) 'Cyan'
        } catch { Write-Log2 ('截图失败: ' + $_.Exception.Message) 'Red' }
    })

$script:btnCompactToggle.add_Click({ if ($script:fullscreen) { Toggle-Fullscreen } else { Switch-Layout (-not $script:compact) } })
$script:btnFull.add_Click({ Toggle-Fullscreen })
$form.add_Resize({ try { Reflow } catch { } })
$form.add_DoubleClick({ try { Toggle-Fullscreen } catch { } })

$script:modelId = '00048000'
try {
    $idt = Get-Content $IdentityPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $mid = [string]$idt.host.modelId
    $sub = [string]$idt.host.subModelId
    if ($mid -and $sub) { $script:modelId = ($mid + $sub) }
    elseif ($idt.host.fullModel) { $script:modelId = [string]$idt.host.fullModel }
} catch { }

$script:lastPhone = Get-LastPhone
if ($script:lastPhone) { Write-Log2 ('上次手机：' + $script:lastPhone + '（可点「回连上次手机」免扫码）') 'Gray' }

$script:btnReconnect.add_Click({
        $script:btnReconnect.Enabled = $false
        $form.UseWaitCursor = $true
        try { Start-Reconnect } finally { $form.UseWaitCursor = $false; $script:btnReconnect.Enabled = $true }
    })
$script:btnMute.add_Click({ Toggle-Mute })

$script:chkAutoReconnect.add_CheckedChanged({ $script:settings.autoReconnect = $script:chkAutoReconnect.Checked; Write-Log2 ('启动自动回连：' + $(if ($script:chkAutoReconnect.Checked) { '开' } else { '关' })) 'Gray' })

$script:chkAuto.add_CheckedChanged({ $script:autoRecover = $script:chkAuto.Checked; Write-Log2 ('断线自动重建：' + $(if ($script:autoRecover) { '开' } else { '关' })) 'Gray' })

$script:btnSend.add_Click({ Click-SoftKey 'enter' | Out-Null; $script:txtInput.Clear() })

$script:txtInput.add_KeyDown({
        param($s, $e)
        $kc = $e.KeyCode
        if ($kc -eq [System.Windows.Forms.Keys]::Enter) { Click-SoftKey 'enter' | Out-Null; $e.SuppressKeyPress = $true }
        elseif ($kc -eq [System.Windows.Forms.Keys]::Escape) { $script:txtInput.Clear(); $e.SuppressKeyPress = $true }
    })

$script:btnBack.add_Click({ Send-Key 4 })
$script:btnVolDown.add_Click({ Send-Key 25 })
$script:btnVolUp.add_Click({ Send-Key 24 })
$script:btnHome.add_Click({ Send-Key 3 })
$script:btnRecent.add_Click({ Send-Key 187 })
$script:btnLock.add_Click({ Send-Key 26 })
$script:btnKeyShot.add_Click({ Send-Key 120 })
$script:btnLang.add_Click({ Click-SoftKey 'lang' | Out-Null; Write-Log2 '已点击手机输入法「中英」切换' 'Cyan' })

$script:btnMode.add_Click({
        if ($script:inputMode -eq 'soft') {
            $script:inputMode = 'hard'
            $script:btnMode.Text = '键盘:硬键'
            Write-Log2 '输入模式：硬件键（只出英文/数字）' 'Yellow'
        } else {
            $script:inputMode = 'soft'
            $script:btnMode.Text = '键盘:软键'
            Write-Log2 '输入模式：点击手机软键盘（可出中文候选）' 'Green'
        }
    })

$script:btnCalib.add_Click({
        $script:calib = -not $script:calib
        $script:btnCalib.Text = if ($script:calib) { '校准中' } else { '校准' }
        if ($script:calib) { Write-Log2 '校准模式：在画面上依次点击手机键盘的键（只记坐标不发送）' 'Magenta' }
        else { Write-Log2 '校准结束' 'Magenta' }
    })

$script:btnPinyinTest.add_Click({ Send-PinyinClicks 'nihao' })

$form.KeyPreview = $true
$form.add_KeyDown({
        param($s, $e)
        if (-not $script:bridge -or $script:bridge.HasExited) { return }
        $kc = $e.KeyCode
        if ($kc -eq [System.Windows.Forms.Keys]::F11 -or ($kc -eq [System.Windows.Forms.Keys]::Escape -and $script:fullscreen)) {
            Toggle-Fullscreen
            $e.SuppressKeyPress = $true
            return
        }
        # F1~F10 选候选
        if ($kc -ge [System.Windows.Forms.Keys]::F1 -and $kc -le [System.Windows.Forms.Keys]::F10) {
            $idx = [int]$kc - [int][System.Windows.Forms.Keys]::F1 + 1
            Select-Candidate $idx
            $e.SuppressKeyPress = $true
            return
        }
        if ($script:inputMode -eq 'soft') {
            if ($kc -eq [System.Windows.Forms.Keys]::Enter) { Click-SoftKey 'enter' | Out-Null; $e.SuppressKeyPress = $true; return }
            if ($kc -eq [System.Windows.Forms.Keys]::Back) { Click-SoftKey 'back' | Out-Null; $e.SuppressKeyPress = $true; return }
            if ($kc -eq [System.Windows.Forms.Keys]::Space) { Click-SoftKey 'space' | Out-Null; $e.SuppressKeyPress = $true; return }
            if ($kc -eq [System.Windows.Forms.Keys]::Left) { Page-Candidate -1; $e.SuppressKeyPress = $true; return }
            if ($kc -eq [System.Windows.Forms.Keys]::Right) { Page-Candidate 1; $e.SuppressKeyPress = $true; return }
            if ($kc -ge [System.Windows.Forms.Keys]::A -and $kc -le [System.Windows.Forms.Keys]::Z) {
                Send-SoftKeyChar ([string][char]([int]$kc))
                $e.SuppressKeyPress = $true
                return
            }
            if ($kc -ge [System.Windows.Forms.Keys]::D0 -and $kc -le [System.Windows.Forms.Keys]::D9) {
                $d = ([int]$kc - [int][System.Windows.Forms.Keys]::D0)
                Click-SoftKey 'num' | Out-Null
                Start-Sleep -Milliseconds 120
                Click-SoftKey ('d' + $d) | Out-Null
                Start-Sleep -Milliseconds 80
                Click-SoftKey 'num' | Out-Null
                $e.SuppressKeyPress = $true
                return
            }
        } else {
            $shift = ([System.Windows.Forms.Control]::ModifierKeys -band [System.Windows.Forms.Keys]::Shift) -ne 0
            Send-PcKey $kc $shift
            $e.SuppressKeyPress = $true
        }
    })

$form.add_FormClosing({
        try { $timer.Stop() } catch { }
        try {
            $script:settings.inputMode = $script:inputMode
            $script:settings.compact = $script:compact
            $script:settings.autoRecover = $script:autoRecover
            if ($script:audioPlayer) { $script:settings.volume = $script:audioPlayer.Volume; $script:settings.muted = $script:audioPlayer.Muted }
            $script:settings.windowWidth = $form.ClientSize.Width
            $script:settings.windowHeight = $form.ClientSize.Height
            $null = Save-Settings $script:settings
        } catch { }
        try { Stop-Ffplay } catch { }
        try { Stop-AudioPlay } catch { }
        try { Reset-All } catch { }
        try { Stop-Bridge } catch { }
        try { if ($script:guiQr -and $script:guiQr.Image) { $script:guiQr.Image.Dispose() } } catch { }
        try { if ($script:instanceMutex) { $script:instanceMutex.ReleaseMutex() } } catch { }
    })

Apply-FullLayout
Write-Log2 '=== OPENHC-PC（OPENHC-PC）（构建 2026-12-06-ble1）===' 'White'
Write-Log2 ('蓝牙地址 ' + $script:bt + '；上游完整编排（nearby/认证/dmsdp/hisight）') 'Gray'

if ($AutoStart) {
    $form.add_Shown({
            Start-Sleep -Milliseconds 400
            # 启动即进扫码监听（QR 秒出，同时会开 BLE 广播）；回连用按钮或手机自动发现
            $script:btnStart.PerformClick()
        })
}

if ($SettingsTest) {
    $script:stPass = 0; $script:stFail = 0
    function TC([string]$nm, [bool]$ok) { if ($ok) { Write-Host ('PASS ' + $nm); $script:stPass++ } else { Write-Host ('FAIL ' + $nm); $script:stFail++ } }
    $s = Load-Settings
    TC 'S-默认值' ($s.volume -eq 100)
    $s.volume = 55; $s.muted = $true; $s.inputMode = 'hard'; $s.compact = $true; $s.autoReconnect = $true
    TC 'S-保存' (Save-Settings $s)
    $s2 = Load-Settings
    TC 'S-回读音量' ($s2.volume -eq 55)
    TC 'S-回读静音' ($s2.muted -eq $true)
    TC 'S-回读输入模式' ($s2.inputMode -eq 'hard')
    TC 'S-回读精简' ($s2.compact -eq $true)
    TC 'S-回读自动回连' ($s2.autoReconnect -eq $true)
    $null = New-LogFile -Dir $LogDir -Keep 3
    TC 'S-日志轮转' ((Get-ChildItem $LogDir -Filter 'wiresim-*.log' -ErrorAction SilentlyContinue).Count -le 5)
    TC 'S-日志新文件' ((New-LogFile -Dir $LogDir -Keep 3) -like '*wiresim-*')
    $d = Load-Settings; $d.volume = 100; $d.muted = $false; $d.inputMode = 'soft'; $d.compact = $false; $d.autoReconnect = $false; $null = Save-Settings $d
    Write-Host ('=== SettingsTest 结果: PASS=' + $script:stPass + ' FAIL=' + $script:stFail + ' ===')
    exit $(if ($script:stFail -eq 0) { 0 } else { 1 })
}

if ($RestartTest) {
    $script:restartTestPass = 0; $script:restartTestFail = 0
    function Test-Check2([string]$Name, [bool]$Cond) {
        if ($Cond) { Write-Host ('PASS ' + $Name); $script:restartTestPass++ }
        else { Write-Host ('FAIL ' + $Name); $script:restartTestFail++ }
    }
    $form.Show(); [System.Windows.Forms.Application]::DoEvents()
    if (-not (Start-Session)) { Write-Host 'FAIL 初次启动'; exit 1 }
    for ($i = 0; $i -lt 24; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
    Test-Check2 '初次启动-监听已建立' ($script:listenerOf.Count -gt 0)
    Test-Check2 '初次启动-配对就绪' $script:pairingSeen
    # 模拟异常：杀掉协议桥
    Write-Host '--- 模拟协议桥崩溃 ---'
    try { $script:bridge.Kill() } catch { }
    for ($i = 0; $i -lt 40; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 200 }
    Test-Check2 '崩溃后-桥已重建' ($script:bridge -and -not $script:bridge.HasExited)
    Test-Check2 '崩溃后-监听已重建' ($script:listenerOf.Count -gt 0)
    Test-Check2 '崩溃后-自动重建完成' (-not $script:restarting -and $null -eq $script:pendingRestart)
    try { $timer.Stop() } catch { }
    try { Stop-Ffplay } catch { }
    try { Stop-AudioPlay } catch { }
    try { Reset-All } catch { }
    try { Stop-Bridge } catch { }
    Write-Host ('=== RestartTest 结果: PASS=' + $script:restartTestPass + ' FAIL=' + $script:restartTestFail + ' ===')
    exit $(if ($script:restartTestFail -eq 0) { 0 } else { 1 })
}

if ($LayoutTest) {
    $fails = 0; $pass = 0
    function Test-Check([string]$Name, [bool]$Cond) {
        if ($Cond) { Write-Host ('PASS ' + $Name); $script:layoutPass++ }
        else { Write-Host ('FAIL ' + $Name); $script:layoutFail++ }
    }
    $script:layoutPass = 0; $script:layoutFail = 0
    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
    Apply-FullLayout
    [System.Windows.Forms.Application]::DoEvents()
    Test-Check 'full-二维码可见' $script:guiQr.Visible
    Test-Check 'full-日志可见' $script:guiLog.Visible
    Test-Check 'back-画面恢复响应式' ($script:videoPanel.Width -ge ($form.ClientSize.Width - 400))
    Test-Check 'full-启动按钮可见' $script:btnStart.Visible
    Test-Check 'full-校准按钮可见' $script:btnCalib.Visible
    Switch-Layout $true
    Test-Check 'compact-二维码隐藏' (-not $script:guiQr.Visible)
    Test-Check 'compact-日志隐藏' (-not $script:guiLog.Visible)
    Test-Check 'compact-画面放大' ($script:videoPanel.Width -eq 968)
    Test-Check 'compact-窗体变窄' ($form.ClientSize.Width -eq 984)
    Test-Check 'compact-发送按钮可见' $script:btnSend.Visible
    Test-Check 'compact-停止按钮可见' $script:btnStop.Visible
    Test-Check 'compact-校准隐藏' (-not $script:btnCalib.Visible)
    Test-Check 'compact-切换按钮文字' ($script:btnCompactToggle.Text -eq '完整模式')
    Switch-Layout $false
    Test-Check 'back-二维码恢复' $script:guiQr.Visible
    Test-Check 'back-画面恢复响应式' ($script:videoPanel.Width -ge ($form.ClientSize.Width - 400))
    Test-Check 'back-切换按钮文字' ($script:btnCompactToggle.Text -eq '精简模式')
    Test-Check '截图按钮在窗口内' (($script:btnShotSave.Left + $script:btnShotSave.Width) -le $form.ClientSize.Width)
    Toggle-Fullscreen
    Test-Check '全屏-无边框' ($form.FormBorderStyle -eq [System.Windows.Forms.FormBorderStyle]::None)
    Test-Check '全屏-最大化' ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Maximized)
    Toggle-Fullscreen
    Test-Check '退出全屏-恢复边框' ($form.FormBorderStyle -ne [System.Windows.Forms.FormBorderStyle]::None)
    Test-Check '退出全屏-截图可见' (($script:btnShotSave.Left + $script:btnShotSave.Width) -le $form.ClientSize.Width)
    Test-Check 'A-静音按钮存在' ($null -ne $script:btnMute)
    Test-Check 'A-静音按钮文字' ($script:btnMute.Text -eq '静音')
    Test-Check 'A-音频端口变量' ($script:audioPort -ge 1024)
    Test-Check 'B-回连按钮存在' ($null -ne $script:btnReconnect)
    Test-Check 'B-回连按钮文字' ($script:btnReconnect.Text -eq '回连上次手机')
    # 分辨率自适应（轨道 C）
    Apply-FullLayout; Reflow
    Handle-BridgeLine 'EVENT=VideoNegotiated(1920x1080)'
    Test-Check 'C-面板尺寸已切换' (($script:videoPanel.VideoWidth -eq 1920) -and ($script:videoPanel.VideoHeight -eq 1080))
    Test-Check 'C-状态变量已更新' (($script:videoW -eq 1920) -and ($script:videoH -eq 1080))
    Test-Check 'C-软键盘坐标换算' (([int](166 * 1920 / 1280.0)) -eq 249)
    Handle-BridgeLine 'EVENT=VideoNegotiated(1280x720)'
    Test-Check 'C-恢复1280x720' (($script:videoW -eq 1280) -and ($script:videoPanel.VideoWidth -eq 1280))
    # 键位映射完整性
    Test-Check '软键盘-26字母' ((@('q','w','e','r','t','y','u','i','o','p','a','s','d','f','g','h','j','k','l','z','x','c','v','b','n','m') | Where-Object { $script:SoftKeys.ContainsKey($_) }).Count -eq 26)
    Test-Check '软键盘-控制键' ($script:SoftKeys.ContainsKey('space') -and $script:SoftKeys.ContainsKey('back') -and $script:SoftKeys.ContainsKey('enter') -and $script:SoftKeys.ContainsKey('lang'))
    Test-Check '软键盘-10个候选' ((1..10 | Where-Object { $script:SoftKeys.ContainsKey('cand' + $_) }).Count -eq 10)
    Test-Check '软键盘-翻页键' ($script:SoftKeys.ContainsKey('candNext') -and $script:SoftKeys.ContainsKey('candPrev'))
    Write-Host ('=== LayoutTest 结果: PASS=' + $script:layoutPass + ' FAIL=' + $script:layoutFail + ' ===')
    exit $(if ($script:layoutFail -eq 0) { 0 } else { 1 })
}

[void]$form.ShowDialog()
