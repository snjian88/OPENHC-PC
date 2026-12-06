# Make-Release.ps1 - 生成绿色发布包 release\OPENHC-PC\
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$Rel = Join-Path $Root 'release\OPENHC-PC'
if (Test-Path $Rel) { Remove-Item $Rel -Recurse -Force -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force -Path (Join-Path $Rel 'tools'), (Join-Path $Rel 'credentials'), (Join-Path $Rel 'data'), (Join-Path $Rel 'logs') | Out-Null
$relLib = Join-Path $Rel 'build-jvm\tools\desktop\build\install\openhc-desktop\lib'
New-Item -ItemType Directory -Force -Path $relLib | Out-Null

# 根目录文件
foreach ($f in @('OPENHC-PC.bat', 'selftest.bat', 'README.md', '使用说明.md', '夜间工作记录.md', 'GPL-3.0.txt', 'THIRD-PARTY.md')) {
    $src = Join-Path $Root $f
    if (Test-Path $src) { Copy-Item $src $Rel }
}

# tools 脚本
foreach ($f in @('WirelessSim.ps1', 'NativeBt.ps1', 'VideoInput.ps1', 'VideoView.ps1', 'SoftKeyboard.ps1', 'AudioPlay.ps1', 'AudioTest.ps1', 'Settings.ps1', 'Sdp.ps1', 'BleAdv.ps1', 'BleTest.ps1', 'BleHelper.cs', 'SdpTest.ps1')) {
    $src = Join-Path $Root ('tools\' + $f)
    if (Test-Path $src) { Copy-Item $src (Join-Path $Rel 'tools') }
}
if (Test-Path (Join-Path $Root 'tools\bin')) { Copy-Item (Join-Path $Root 'tools\bin') (Join-Path $Rel 'tools\bin') -Recurse -Force }
if (Test-Path (Join-Path $Root 'tools\qr')) { Copy-Item (Join-Path $Root 'tools\qr') (Join-Path $Rel 'tools\qr') -Recurse -Force }

# 身份（自用）
if (Test-Path (Join-Path $Root 'credentials\openhc-identity.json')) {
    Copy-Item (Join-Path $Root 'credentials\openhc-identity.json') (Join-Path $Rel 'credentials')
}

# 上游 jar
$lib = Join-Path $Root 'build-jvm\tools\desktop\build\install\openhc-desktop\lib'
Get-ChildItem $lib -Filter '*.jar' | ForEach-Object { Copy-Item $_.FullName $relLib }

# ffmpeg
if (Test-Path (Join-Path $Root 'tools\ffmpeg')) {
    Copy-Item (Join-Path $Root 'tools\ffmpeg') (Join-Path $Rel 'tools\ffmpeg') -Recurse -Force
}

# 依赖检查脚本
$check = @(
    'Write-Host "OpenHC v2 依赖检查" -ForegroundColor Cyan',
    '$ok = $true',
    'if (-not (Get-Command java -ErrorAction SilentlyContinue) -and -not $env:JAVA_HOME) { Write-Host "[缺] JDK 17（安装 Eclipse Temurin 17）" -ForegroundColor Red; $ok = $false } else { Write-Host "[有] Java" }',
    '$ff = Join-Path $PSScriptRoot "tools\ffmpeg\bin\ffmpeg.exe"',
    'if (Test-Path $ff) { Write-Host "[有] ffmpeg" } else { Write-Host "[缺] ffmpeg（放到 tools\ffmpeg\bin）" -ForegroundColor Yellow }',
    '$idt = Join-Path $PSScriptRoot "credentials\openhc-identity.json"',
    'if (Test-Path $idt) { Write-Host "[有] 身份文件" } else { Write-Host "[缺] credentials\openhc-identity.json" -ForegroundColor Red; $ok = $false }',
    'if ($ok) { Write-Host "依赖完整，可以启动。" -ForegroundColor Green }',
    'Pause'
)
Set-Content -LiteralPath (Join-Path $Rel '检查依赖.bat') -Value $check -Encoding ASCII

Write-Host ('发布包已生成: ' + $Rel) -ForegroundColor Green
Get-ChildItem $Rel | Select-Object Name, Length | Format-Table -AutoSize
