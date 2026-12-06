# SoftKeyboard.ps1 - 手机软键盘坐标映射：PC 按键 → 点击手机软键盘（走输入法合成，能打中文）
# 坐标基于 1280x720 的 HiCar 画面（用户 2026-12-05 截图标定）
# 由 WirelessSim.ps1 点源加载

$script:SoftKeys = @{
    # 第一行 QWERTYUIOP  (y=436)
    'q' = @(188, 436);  'w' = @(300, 436);  'e' = @(411, 436);  'r' = @(523, 436);  't' = @(635, 436)
    'y' = @(748, 436);  'u' = @(854, 436);  'i' = @(962, 436);  'o' = @(1074, 436); 'p' = @(1184, 436)
    # 第二行 ASDFGHJKL  (y=513)
    'a' = @(251, 513);  's' = @(362, 513);  'd' = @(474, 513);  'f' = @(585, 513);  'g' = @(698, 513)
    'h' = @(809, 513);  'j' = @(920, 513);  'k' = @(1032, 513); 'l' = @(1143, 513)
    # 第三行 ZXCVBNM  (y=590)
    'z' = @(315, 590);  'x' = @(428, 590);  'c' = @(539, 590);  'v' = @(652, 590)
    'b' = @(763, 590);  'n' = @(874, 590);  'm' = @(986, 590)
    # 功能键
    # 数字行（点「123」后的布局，约位于原字母行位置）
    'd1' = @(188, 436); 'd2' = @(300, 436); 'd3' = @(411, 436); 'd4' = @(523, 436); 'd5' = @(635, 436)
    'd6' = @(748, 436); 'd7' = @(854, 436); 'd8' = @(962, 436); 'd9' = @(1074, 436); 'd0' = @(1184, 436)
    'space' = @(640, 667)
    'back'  = @(1126, 590)
    'enter' = @(1182, 667)
    'sym'   = @(188, 667)
    'num'   = @(307, 667)
    'lang'  = @(1017, 670)   # 中英切换（点一次切换中文/英文输入法模式）
    'send'  = @(1148, 670)   # 发送（部分输入法这里是发送而不是换行）
    # 候选栏（y=378）：第 1~10 个候选 + 翻页
    'cand1'  = @(166, 378);  'cand2'  = @(223, 378);  'cand3'  = @(279, 378)
    'cand4'  = @(335, 378);  'cand5'  = @(392, 378);  'cand6'  = @(448, 378)
    'cand7'  = @(504, 378);  'cand8'  = @(561, 378);  'cand9'  = @(617, 378)
    'cand10' = @(673, 378)
    'candNext' = @(1103, 378); 'candPrev' = @(140, 378)
}

function Click-SoftKey {
    param([string]$KeyName)
    $k = $KeyName.ToLower()
    if (-not $script:SoftKeys.ContainsKey($k)) { return $false }
    $c = $script:SoftKeys[$k]
    $sx = if ($script:videoW -and $script:videoW -ne 1280) { $script:videoW / 1280.0 } else { 1.0 }
    $sy = if ($script:videoH -and $script:videoH -ne 720) { $script:videoH / 720.0 } else { 1.0 }
    $px = [int]($c[0] * $sx); $py = [int]($c[1] * $sy)
    Write-Log2 ('软键盘点击 ' + $k + ' @ ' + $px + ',' + $py) 'DarkGray'
    $c = @($px, $py)
    Send-Touch 'DOWN' $c[0] $c[1]
    Start-Sleep -Milliseconds 25
    Send-Touch 'UP' $c[0] $c[1]
    return $true
}

function Send-PinyinClicks {
    param([string]$Text)
    if (-not $Text) { return }
    $sent = 0; $skipped = @()
    foreach ($ch in $Text.ToCharArray()) {
        $s = [string]$ch
        if ($s -eq ' ') { Click-SoftKey 'space' | Out-Null; $sent++; continue }
        if ($s -match '^[A-Za-z]$') {
            if (Click-SoftKey $s) { $sent++ } else { $skipped += $s }
        } elseif ($s -eq [char]10 -or $s -eq [char]13) {
            Click-SoftKey 'enter' | Out-Null; $sent++
        } else {
            $skipped += $s
        }
        Start-Sleep -Milliseconds 20
    }
    if ($skipped.Count -gt 0) {
        Write-Log2 ('软键盘点击：跳过非字母字符 ' + (($skipped | Select-Object -Unique) -join '')) 'Yellow'
    }
    Write-Log2 ('已通过软键盘点击输入 ' + $sent + ' 个按键（拼音/英文），请用鼠标点候选词') 'Cyan'
}

# 由文本框逐键触发（实时合成拼音）
function Send-SoftKeyChar {
    param([string]$Char)
    if (-not $Char) { return }
    $c = $Char.ToLower()
    if ($c -eq ' ') { Click-SoftKey 'space' | Out-Null; return }
    if ($c -match '^[a-z]$') { Click-SoftKey $c | Out-Null; return }
    Write-Log2 ('软键盘不支持该字符: ' + $Char) 'Yellow'
}

# 选择第 N 个候选词（1..10）或翻页
function Select-Candidate {
    param([int]$Index)
    if ($Index -lt 1 -or $Index -gt 10) { return }
    Click-SoftKey ('cand' + $Index) | Out-Null
}

function Page-Candidate {
    param([int]$Delta)
    if ($Delta -gt 0) { Click-SoftKey 'candNext' | Out-Null } else { Click-SoftKey 'candPrev' | Out-Null }
}

# 滑动手势（滚轮用）：在画面中央做一次上下滑动
function Send-Swipe {
    param([int]$Dy = 120)
    $x = 640
    $y0 = 400 - [int]($Dy / 2)
    $y1 = 400 + [int]($Dy / 2)
    if ($y0 -lt 20) { $y0 = 20 }
    if ($y1 -gt 700) { $y1 = 700 }
    Send-Touch 'DOWN' $x $y0
    Start-Sleep -Milliseconds 30
    Send-Touch 'MOVE' $x ([int](($y0 + $y1) / 2))
    Start-Sleep -Milliseconds 30
    Send-Touch 'MOVE' $x $y1
    Start-Sleep -Milliseconds 30
    Send-Touch 'UP' $x $y1
}