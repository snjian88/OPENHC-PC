# Setup.ps1 - OPENHC-PC 依赖检查与自动准备
#   powershell -ExecutionPolicy Bypass -File tools\Setup.ps1          # 检查并自动准备
#   powershell -ExecutionPolicy Bypass -File tools\Setup.ps1 -Check   # 只检查（缺失退出码 2）

param([switch]$Check)

$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $PSScriptRoot
$LibDir = if ($env:OPENHC_LIB_DIR) { $env:OPENHC_LIB_DIR } else { Join-Path $Root 'build-jvm\tools\desktop\build\install\openhc-desktop\lib' }
$IdentityDir = if ($env:OPENHC_IDENTITY_DIR) { $env:OPENHC_IDENTITY_DIR } else { Join-Path $Root 'credentials' }
$IdentityFile = Join-Path $IdentityDir 'openhc-identity.json'
$FfmpegExe = Join-Path $Root 'tools\ffmpeg\bin\ffmpeg.exe'
$FfplayExe = Join-Path $Root 'tools\ffmpeg\bin\ffplay.exe'
$ZxingJar = Join-Path $Root 'tools\lib\core-3.5.3.jar'
$QrDir = Join-Path $Root 'tools\qr'
$RequiredJars = @('common.jar','nearby.jar','auth.jar','session.jar','dmsdp.jar','hisight.jar',
    'kotlin-stdlib-2.1.20.jar','kotlinx-serialization-json-jvm-1.8.1.jar',
    'kotlinx-serialization-core-jvm-1.8.1.jar','bcprov-jdk18on-1.79.jar','annotations-13.0.jar')

$missing = New-Object System.Collections.Generic.List[string]

function Test-Jdk {
    if ($env:JAVA_HOME -and (Test-Path (Join-Path $env:JAVA_HOME 'bin\javac.exe'))) { return (Join-Path $env:JAVA_HOME 'bin\javac.exe') }
    $cmd = Get-Command javac -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($c in @(
            'C:\Program Files\Eclipse Adoptium\jdk-17.0.21.10002-hotspot',
            'C:\Program Files\Microsoft\jdk-17.0.13.8-hotspot',
            'C:\Program Files\Java\jdk-17')) {
        if (Test-Path (Join-Path $c 'bin\javac.exe')) { $env:JAVA_HOME = $c; return (Join-Path $c 'bin\javac.exe') }
    }
    $j = Get-ChildItem 'C:\Program Files\Eclipse Adoptium' -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($j -and (Test-Path (Join-Path $j.FullName 'bin\javac.exe'))) { $env:JAVA_HOME = $j.FullName; return (Join-Path $j.FullName 'bin\javac.exe') }
    return $null
}

function Check-All {
    $script:missing.Clear()
    $java = Test-Jdk
    if ($java) { Write-Host ('[有] JDK: ' + $java) -ForegroundColor Green }
    else { $script:missing.Add('JDK 17（java/javac）') }

    $jarsOk = @($RequiredJars | Where-Object { Test-Path (Join-Path $LibDir $_) }).Count
    if ($jarsOk -eq $RequiredJars.Count) { Write-Host ('[有] 协议栈 jar: ' + $LibDir) -ForegroundColor Green }
    else { $script:missing.Add(('上游 OpenHC 协议栈 jar（' + $jarsOk + '/' + $RequiredJars.Count + '）→ ' + $LibDir)) }

    if ((Test-Path $FfmpegExe) -and (Test-Path $FfplayExe)) { Write-Host '[有] ffmpeg/ffplay' -ForegroundColor Green }
    else { $script:missing.Add('FFmpeg（ffmpeg.exe + ffplay.exe → tools\ffmpeg\bin\）') }

    if (Test-Path $ZxingJar) { Write-Host '[有] zxing core' -ForegroundColor Green }
    else { $script:missing.Add('zxing core 3.5.3 → tools\lib\core-3.5.3.jar') }

    if (Test-Path $IdentityFile) { Write-Host '[有] 身份文件' -ForegroundColor Green }
    else { $script:missing.Add('身份文件 openhc-identity.json → credentials\（格式见 docs\identity.example.json）') }

    $cls = @('WirelessBridge.class','QrGen.class') | Where-Object { Test-Path (Join-Path $QrDir $_) }
    if ($cls.Count -eq 2) { Write-Host '[有] Java 桥 class' -ForegroundColor Green }
    else { $script:missing.Add('Java 桥未编译（tools\Build-JavaBridge.ps1）') }
    return ($script:missing.Count -eq 0)
}

function Copy-Tree([string]$From, [string]$To) {
    if (-not (Test-Path $From)) { return $false }
    try {
        New-Item -ItemType Directory -Force -Path $To | Out-Null
        Copy-Item (Join-Path $From '*') $To -Recurse -Force
        return $true
    } catch {
        Write-Host ('复制失败 ' + $From + ' -> ' + $To + ' : ' + $_.Exception.Message) -ForegroundColor Red
        return $false
    }
}

function Copy-File([string]$From, [string]$To) {
    if (-not (Test-Path $From)) { return $false }
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $To) | Out-Null
        Copy-Item $From $To -Force
        return $true
    } catch { return $false }
}

Write-Host '=== OPENHC-PC 依赖检查 ===' -ForegroundColor Cyan
if (Check-All) { Write-Host '依赖完整，可以启动。' -ForegroundColor Green; exit 0 }

if ($Check) {
    Write-Host ''
    foreach ($m in $missing) { Write-Host ('[缺] ' + $m) -ForegroundColor Yellow }
    Write-Host ''
    Write-Host '运行 powershell -File tools\Setup.ps1 尝试自动准备（或按 README 手动准备）。' -ForegroundColor Yellow
    exit 2
}

Write-Host ''
foreach ($m in $missing) { Write-Host ('[缺] ' + $m) -ForegroundColor Yellow }
Write-Host ''
Write-Host '尝试自动准备…' -ForegroundColor Cyan

# 1) 若本仓库位于完整项目目录内，直接从上级复制依赖
$parent = Split-Path -Parent $Root
if ($parent) {
    $pLib = Join-Path $parent 'build-jvm\tools\desktop\build\install\openhc-desktop\lib'
    $pFfmpeg = Join-Path $parent 'tools\ffmpeg'
    $pZxing = Join-Path $parent 'tools\lib\core-3.5.3.jar'
    $pIdentity = Join-Path $parent 'credentials\openhc-identity.json'
    $pQr = Join-Path $parent 'tools\qr'
    $pBin = Join-Path $parent 'tools\bin'
    if ((Test-Path $pLib) -or (Test-Path $pFfmpeg) -or (Test-Path $pZxing)) {
        Write-Host ('发现上级依赖目录: ' + $parent) -ForegroundColor Cyan
    }
    if (-not (Test-Path (Join-Path $LibDir $RequiredJars[0]))) {
        if (Copy-Tree $pLib $LibDir) { Write-Host ('[好] 已复制协议栈 jar') -ForegroundColor Green }
    }
    if (-not (Test-Path $FfmpegExe)) {
        if (Copy-Tree $pFfmpeg (Join-Path $Root 'tools\ffmpeg')) { Write-Host '[好] 已复制 ffmpeg' -ForegroundColor Green }
    }
    if (-not (Test-Path $ZxingJar)) {
        if (Copy-File $pZxing $ZxingJar) { Write-Host '[好] 已复制 zxing' -ForegroundColor Green }
    }
    if (-not (Test-Path $IdentityFile)) {
        if (Copy-File $pIdentity $IdentityFile) { Write-Host '[好] 已复制身份文件' -ForegroundColor Green }
    }
    foreach ($c in @('WirelessBridge.class','QrGen.class','WirelessBridge$AudioSink.class','WirelessBridge$FileTrustStore.class','WirelessBridge$VideoSink.class')) {
        if (-not (Test-Path (Join-Path $QrDir $c))) { Copy-File (Join-Path $pQr $c) (Join-Path $QrDir $c) | Out-Null }
    }
    if (-not (Test-Path (Join-Path $Root 'tools\bin\BleHelper.dll'))) {
        Copy-File (Join-Path $pBin 'BleHelper.dll') (Join-Path $Root 'tools\bin\BleHelper.dll') | Out-Null
    }
}

# 2) zxing 下载
if (-not (Test-Path $ZxingJar)) {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $ZxingJar) | Out-Null
        Write-Host '下载 zxing core 3.5.3…' -ForegroundColor Cyan
        Invoke-WebRequest -Uri 'https://repo1.maven.org/maven2/com/google/zxing/core/3.5.3/core-3.5.3.jar' -OutFile $ZxingJar -TimeoutSec 120 -UseBasicParsing
        Write-Host '[好] zxing 下载完成' -ForegroundColor Green
    } catch { Write-Host ('zxing 下载失败: ' + $_.Exception.Message) -ForegroundColor Red }
}

# 3) Java 桥编译
if ((Test-Path (Join-Path $LibDir $RequiredJars[0])) -and (Test-Path $ZxingJar) -and -not (Test-Path (Join-Path $QrDir 'QrGen.class'))) {
    Write-Host '编译 Java 桥…' -ForegroundColor Cyan
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'tools\Build-JavaBridge.ps1')
}

Write-Host ''
Write-Host '=== 重新检查 ===' -ForegroundColor Cyan
if (Check-All) {
    Write-Host '依赖就绪，可以启动：双击 OPENHC-PC.bat' -ForegroundColor Green
    exit 0
}
Write-Host ''
foreach ($m in $missing) { Write-Host ('[仍缺] ' + $m) -ForegroundColor Red }
Write-Host ''
Write-Host '请按 README「准备依赖」手动准备；或把本仓库放进已有完整依赖的 OpenHC 项目目录后再运行本脚本。' -ForegroundColor Yellow
exit 3
