# VideoInput.ps1 - v2 视频窗口（ffplay 嵌入）与输入回控
# 由 WirelessSim.ps1 点源加载，使用调用方的 $Root / $script: 状态

$script:WinHelperSource = @'
using System;
using System.Runtime.InteropServices;
public static class WinHelper {
    [DllImport("user32.dll", SetLastError = true)] public static extern IntPtr SetParent(IntPtr child, IntPtr parent);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nW, int nH, bool repaint);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
}
'@

if (-not ('WinHelper' -as [type])) {
    try { Load-NativeType 'OpenHcWin' $script:WinHelperSource } catch { }
}

function Get-FfplayPath {
    foreach ($p2 in @(
            (Join-Path $Root 'tools\ffmpeg\bin\ffplay.exe'),
            (Join-Path $PSScriptRoot 'ffmpeg\bin\ffplay.exe'))) {
        if (Test-Path $p2) { return $p2 }
    }
    return $null
}

function Start-Ffplay {
    $ff = Get-FfplayPath
    if (-not $ff) {
        Write-Log2 '未找到 ffplay.exe（视频仍写入 data\video.h264）' 'Yellow'
        return
    }
    if ($script:ffplay -and -not $script:ffplay.HasExited) { return }
    $argLine = '-f h264 -fflags nobuffer -flags low_delay -framedrop -probesize 32 -analyzeduration 0 ' +
               '-window_title "OpenHC Screen" -x 1280 -y 720 tcp://127.0.0.1:' + $script:videoPort
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ff
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    try {
        $script:ffplay = [System.Diagnostics.Process]::Start($psi)
        Write-Log2 ('画面窗口已启动（ffplay → 127.0.0.1:' + $script:videoPort + '）') 'Green'
        Start-Sleep -Milliseconds 900
        $h = [WinHelper]::FindWindow($null, 'OpenHC Screen')
        if ($h -ne [IntPtr]::Zero -and $script:videoPanel) {
            $script:ffplayHwnd = $h
            [void][WinHelper]::SetParent($h, $script:videoPanel.Handle)
            [void][WinHelper]::MoveWindow($h, 0, 0, $script:videoPanel.Width, $script:videoPanel.Height, $true)
            Write-Log2 '画面已嵌入主窗口：在画面上点击/拖动 = 操作手机' 'Green'
        } else {
            Write-Log2 '画面窗口独立显示（未能嵌入）' 'Yellow'
        }
    } catch {
        Write-Log2 ('启动画面窗口失败: ' + $_.Exception.Message) 'Red'
    }
}

function Stop-Ffplay {
    if ($script:ffplay) {
        try { if (-not $script:ffplay.HasExited) { $script:ffplay.Kill() } } catch { }
        try { $script:ffplay.Dispose() } catch { }
        $script:ffplay = $null
    }
    $script:ffplayHwnd = [IntPtr]::Zero
}

function Send-Touch {
    param([string]$Action, [int]$Vx, [int]$Vy)
    if (-not $script:bridge -or $script:bridge.HasExited) { return }
    try { $null = Invoke-Bridge ('TOUCH ' + $Action + ' ' + $Vx + ' ' + $Vy + ' 1280 720') } catch { }
}

function Send-Key {
    param([int]$Code, [long]$Meta = 0)
    if (-not $script:bridge -or $script:bridge.HasExited) { return }
    try { $null = Invoke-Bridge ('KEY DOWN ' + $Code + ' ' + $Meta) } catch { }
    try { $null = Invoke-Bridge ('KEY UP ' + $Code + ' ' + $Meta) } catch { }
}

# .NET 按键名 -> 安卓键码（来源：android.view.KeyEvent）
$script:AndroidKeyCodes = @{
    'Space' = 62; 'Enter' = 66; 'Back' = 67; 'Tab' = 61; 'Escape' = 111
    'OemComma' = 55; 'OemPeriod' = 56; 'OemQuestion' = 76; 'OemSemicolon' = 74
    'OemQuotes' = 75; 'OemMinus' = 69; 'OemPlus' = 70; 'OemOpenBrackets' = 71
    'OemCloseBrackets' = 72; 'OemPipe' = 73; 'OemTilde' = 68
    'Left' = 21; 'Right' = 22; 'Up' = 19; 'Down' = 20
    'Home' = 3; 'BrowserBack' = 4
}

function Send-PcKey {
    param($Key, [bool]$Shift = $false)
    $name = $Key.ToString()
    $code = $null
    if ($name -match '^[A-Z]$') { $code = 29 + ([int][char]$name - [int][char]'A') }
    elseif ($name -match '^D([0-9])$') { $code = 7 + [int]$Matches[1] }
    elseif ($script:AndroidKeyCodes.ContainsKey($name)) { $code = $script:AndroidKeyCodes[$name] }
    if ($null -ne $code) {
        $meta = if ($Shift) { 1 } else { 0 }
        Send-Key $code $meta
    }
}

function Send-TextToPhone {
    param([string]$Text)
    if (-not $Text) { return }
    if (-not $script:bridge -or $script:bridge.HasExited) { return }
    try {
        $null = Invoke-Bridge ('TEXT ' + (Convert-StringToHex $Text))
        Write-Log2 ('已发送文本: ' + $Text) 'Cyan'
    } catch {
        Write-Log2 ('发送文本失败: ' + $_.Exception.Message) 'Red'
    }
}

# 鼠标左键 → 手机触摸（在嵌入画面里点击/拖动）
function Poll-Mouse {
    if (-not $script:videoPanel -or -not $script:bridge -or $script:bridge.HasExited) { return }
    if ($script:ffplayHwnd -eq [IntPtr]::Zero) { return }
    $pt = New-Object WinHelper+POINT
    if (-not [WinHelper]::GetCursorPos([ref]$pt)) { return }
    $tl = $script:videoPanel.PointToScreen([System.Drawing.Point]::Empty)
    $inside = ($pt.X -ge $tl.X -and $pt.Y -ge $tl.Y -and
               $pt.X -lt ($tl.X + $script:videoPanel.Width) -and
               $pt.Y -lt ($tl.Y + $script:videoPanel.Height))
    $down = ([WinHelper]::GetAsyncKeyState(0x01) -band 0x8000) -ne 0
    if ($inside) {
        $vx = [int](($pt.X - $tl.X) * 1280 / $script:videoPanel.Width)
        $vy = [int](($pt.Y - $tl.Y) * 720 / $script:videoPanel.Height)
        if ($down -and -not $script:touchDown) {
            Send-Touch 'DOWN' $vx $vy
            $script:touchDown = $true
        } elseif ($down -and $script:touchDown) {
            Send-Touch 'MOVE' $vx $vy
        } elseif (-not $down -and $script:touchDown) {
            Send-Touch 'UP' $vx $vy
            $script:touchDown = $false
        }
    } elseif (-not $down -and $script:touchDown) {
        Send-Touch 'UP' 0 0
        $script:touchDown = $false
    }
}
