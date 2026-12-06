# AudioTest.ps1 - 音频链路自检（新方向：播放器监听，桥/测试端主动连接）
$ErrorActionPreference='Stop'
$Root = Split-Path -Parent $PSScriptRoot
$DataDir = Join-Path $Root 'data'
function Write-Log2 { param([string]$t,[string]$c='Gray') Write-Host $t }
function Invoke-Bridge { param([string]$Command) @() }
. (Join-Path $Root 'tools\AudioPlay.ps1')
$script:audioPlayer = New-Object AudioPlayer
$script:audioPlayer.SetFormat(48000, 2, 16)
$script:audioPlayer.StartListen(0, (Join-Path $DataDir 'audio-test.wav'))
Start-Sleep -Milliseconds 150
$port = $script:audioPlayer.ActualPort
Write-Host ("播放器监听端口=" + $port)
$cli = New-Object System.Net.Sockets.TcpClient('127.0.0.1', $port)
$st = $cli.GetStream()
$n = 48000 * 4
$buf = New-Object byte[] $n
for ($i=0; $i -lt ($n/2); $i++) { $v=[int](8000*[Math]::Sin(2*[Math]::PI*440*$i/48000)); $buf[2*$i]=[byte]($v -band 0xFF); $buf[2*$i+1]=[byte](($v -shr 8) -band 0xFF) }
$st.Write($buf,0,$n); $st.Flush()
Start-Sleep -Milliseconds 1800
$played = $script:audioPlayer.BytesPlayed
$script:audioPlayer.Stop()
$wav = Join-Path $DataDir 'audio-test.wav'
$okWav = $false
if (Test-Path $wav) { $h=[System.IO.File]::ReadAllBytes($wav); $okWav = ($h.Length -gt 44) -and ($h[0] -eq 82) -and ($h[1] -eq 73) -and ($h[8] -eq 87) }
Write-Host ("PLAYED=" + $played + " PORT=" + $port + " WAV_OK=" + $okWav)
exit $(if ($played -ge ($n*0.8) -and $port -gt 0 -and $okWav) { 0 } else { 1 })