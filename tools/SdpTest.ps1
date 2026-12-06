# SdpTest.ps1 - SDP 模块离线自检（不依赖手机）
$ErrorActionPreference='Stop'
$Root = Split-Path -Parent $PSScriptRoot
. (Join-Path $Root 'tools\Sdp.ps1')
$pass=0; $fail=0
function T([string]$n,[bool]$ok){ if($ok){Write-Host ("PASS "+$n); $script:pass++} else {Write-Host ("FAIL "+$n); $script:fail++} }

# 1) 请求报文结构：PDU=0x06、包含 UUID16 FE35、属性范围 0x0004
$req=[SdpClientNative]::BuildRequest(0xFE35)
T '请求 PDU=0x06' ($req[0] -eq 0x06)
T '请求含 UUID16 FE35' (($req -join ',') -match '25,254')
T '请求参数长度正确' (([int]$req[3] * 256 + [int]$req[4]) -eq ($req.Length - 5))

# 2) 标准响应解析：FE35 → RFCOMM 通道 5
# 构造：PDU 07, tid, plen, DES(len) [attrID 0004, DES [DES[UUID16 L2CAP, u16 3], DES[UUID16 RFCOMM, u8 5]]]
function Build-Response([int]$channel) {
  # ProtocolDescriptorList: DES{ DES{UUID16 0x0100, UINT16 3}, DES{UUID16 0x0003, UINT8 channel} }
  $inner1 = @(0x35,0x06, 0x19,0x01,0x00, 0x09,0x00,0x03)
  $inner2 = @(0x35,0x05, 0x19,0x00,0x03, 0x08,[byte]$channel)
  $value  = @(0x35, [byte]($inner1.Count + $inner2.Count)) + $inner1 + $inner2
  $attr   = @(0x00,0x04) + $value
  $list   = @(0x35, [byte]$attr.Count) + $attr
  $pdu    = @(0x07,0x00,0x01, 0x00,0x00, 0x00,0x00) + $list
  $plen = $pdu.Length - 5
  $pdu[3] = [byte](($plen -shr 8) -band 0xFF); $pdu[4] = [byte]($plen -band 0xFF)
  return ,([byte[]]$pdu)
}
$resp = Build-Response 5
$out = [SdpClientNative]::ParseResponse($resp, $resp.Length)
T '解析响应得到通道 5' ($out -eq '5')

$resp2 = Build-Response 9
$out2 = [SdpClientNative]::ParseResponse($resp2, $resp2.Length)
T '解析响应得到通道 9' ($out2 -eq '9')

# 3) 异常输入不崩溃
T '短报文返回 ERR' ([SdpClientNative]::ParseResponse([byte[]]@(0x07), 1) -like 'ERR*')
T '错误 PDU 返回 ERR' ([SdpClientNative]::ParseResponse([byte[]]@(0x09,0,1,0,0), 5) -like 'ERR*')
T '无属性返回 ERR' ([SdpClientNative]::ParseResponse([byte[]]@(0x07,0,1,0,2,0x35,0x00), 7) -like 'ERR*')

# 4) 本机自查询（Windows 不允许 L2CAP 连本机适配器，只验证有明确错误返回、不挂起）
$sw=[System.Diagnostics.Stopwatch]::StartNew()
$self = Get-RfcommChannel -Address 'AA:BB:CC:DD:EE:01' -Uuid16 0xFE35
$sw.Stop()
Write-Host ("本机自查询返回: " + $self + " 用时 " + [Math]::Round($sw.Elapsed.TotalSeconds,1) + "s")
T '本机自查询有结果（数字或 ERR）' (($self -match '^\d+$') -or ($self -like 'ERR*'))
T '本机自查询不挂起' ($sw.Elapsed.TotalSeconds -lt 15)

Write-Host ("=== SdpTest 结果: PASS=" + $pass + " FAIL=" + $fail + " ===")
exit $(if($fail -eq 0){0}else{1})