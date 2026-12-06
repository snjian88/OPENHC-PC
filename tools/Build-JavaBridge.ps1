# Build-JavaBridge.ps1 - 编译 tools\qr 下的 Java 辅助类
# 依赖: JDK 17、上游 OpenHC 的桌面 jar、zxing core
# 用法: powershell -ExecutionPolicy Bypass -File tools\Build-JavaBridge.ps1

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot

# JDK 定位
$jdk = if ($env:JAVA_HOME) { $env:JAVA_HOME } else { $null }
if (-not $jdk -or -not (Test-Path (Join-Path $jdk 'bin\javac.exe'))) {
    $cands = @(
        'C:\Program Files\Eclipse Adoptium\jdk-17.0.21.10002-hotspot',
        'C:\Program Files\Microsoft\jdk-17.0.13.8-hotspot'
    ) | Where-Object { Test-Path (Join-Path $_ 'bin\javac.exe') }
    $jdk = $cands | Select-Object -First 1
    if (-not $jdk) {
        $cmd = Get-Command javac -ErrorAction SilentlyContinue
        if ($cmd) { $jdk = Split-Path (Split-Path $cmd.Source -Parent) -Parent }
    }
}
if (-not $jdk) { throw '未找到 JDK 17，请设置 JAVA_HOME' }

# 上游 jar 目录
$lib = if ($env:OPENHC_LIB_DIR) { $env:OPENHC_LIB_DIR } else { Join-Path $Root 'build-jvm\tools\desktop\build\install\openhc-desktop\lib' }
if (-not (Test-Path $lib)) { throw "找不到上游 jar 目录: $lib（见 README「准备依赖」）" }

$zxing = Join-Path $Root 'tools\lib\core-3.5.3.jar'
if (-not (Test-Path $zxing)) { throw "找不到 zxing: $zxing（见 README）" }

$jars = @(
    'common.jar', 'nearby.jar', 'auth.jar', 'session.jar', 'dmsdp.jar', 'hisight.jar',
    'kotlin-stdlib-2.1.20.jar',
    'kotlinx-serialization-json-jvm-1.8.1.jar',
    'kotlinx-serialization-core-jvm-1.8.1.jar',
    'bcprov-jdk18on-1.79.jar',
    'annotations-13.0.jar'
) | ForEach-Object { Join-Path $lib $_ }

foreach ($j in $jars) { if (-not (Test-Path $j)) { throw "缺少 jar: $j" } }

$cp = (($jars -join ';') + ';' + $zxing)
$srcDir = Join-Path $Root 'tools\qr'
$out = $srcDir

$files = @('WirelessBridge.java', 'QrGen.java') | ForEach-Object { Join-Path $srcDir $_ }
foreach ($f in $files) { if (-not (Test-Path $f)) { throw "缺少源文件: $f" } }

Write-Host "编译中: $($files -join ', ')"
& (Join-Path $jdk 'bin\javac.exe') -encoding UTF-8 -cp $cp -d $out $files
if ($LASTEXITCODE -ne 0) { throw "javac 失败，退出码 $LASTEXITCODE" }
Write-Host "完成，输出目录: $out" -ForegroundColor Green
