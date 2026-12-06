# BleTest.ps1 - BLE 广播自检（载荷 + 发布/停止 + GATT）
$ErrorActionPreference='Stop'
$Root = Split-Path -Parent $PSScriptRoot
$DataDir = Join-Path $Root 'data'
function Write-Log2 { param([string]$t,[string]$c='Gray') Write-Host $t }
. (Join-Path $Root 'tools\BleAdv.ps1')
$pass=0;$fail=0
function T([string]$n,[bool]$ok){ if($ok){Write-Host ("PASS "+$n);$script:pass++}else{Write-Host ("FAIL "+$n);$script:fail++} }
$p = Get-BlePayload -ModelId '00048000' -Sequence 42
T '载荷长度11' ($p.Length -eq 11)
T '载荷头 01 01 01' (($p[0] -eq 1) -and ($p[1] -eq 1) -and ($p[2] -eq 1))
T 'tag03+车型前6位' (($p[3] -eq 3) -and ($p[4] -eq 0) -and ($p[5] -eq 4) -and ($p[6] -eq 0x80))
T 'tag04+后2位' (($p[7] -eq 4) -and ($p[8] -eq 0))
T 'tag10+序号' (($p[9] -eq 0x10) -and ($p[10] -eq 42))
# 车型编号来自身份文件
try {
  $idt = Get-Content (Join-Path $Root 'credentials\openhc-identity.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  $fm = ([string]$idt.host.modelId + [string]$idt.host.subModelId)
  T '身份 fullModel 为 8 位' ($fm -and $fm.Length -ge 8)
  if ($fm -and $fm.Length -ge 8) {
    $pp = Get-BlePayload -ModelId $fm.Substring(0,8) -Sequence 0
    T '载荷车型前6位与身份一致' (($pp[4] -eq [Convert]::ToByte($fm.Substring(0,2),16)) -and ($pp[5] -eq [Convert]::ToByte($fm.Substring(2,2),16)) -and ($pp[6] -eq [Convert]::ToByte($fm.Substring(4,2),16)))
    T '载荷后2位与身份一致' ($pp[8] -eq [Convert]::ToByte($fm.Substring(6,2),16))
  }
} catch { T '身份文件读取' $false }
T '助手可用' (Ensure-BleHelper)
if ('BleHost' -as [type]) {
  $r=[BleHost]::StartWithGatt($p)
  Write-Host ('GATT 结果: ' + $r)
  T '广播已启动（GATT 可选）' ($r -like 'OK*')
  Start-Sleep -Milliseconds 800
  T '状态 Started' ([BleHost]::Status() -eq 'Started')
  T '停止成功' (([BleHost]::Stop()) -eq 'OK')
}
Write-Host ("=== BleTest 结果: PASS=$pass FAIL=$fail ===")
exit $(if($fail -eq 0){0}else{1})