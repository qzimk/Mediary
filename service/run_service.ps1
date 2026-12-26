# Mediary · 本机索引服务启动器（Windows）
# 在后台启动扫描服务；已经运行时不会重复启动。
# 服务只监听 127.0.0.1，且只返回索引里登记过的文件。

param([switch]$Restart)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($here)) {
  $cmdPath = $MyInvocation.MyCommand.Path
  if (-not [string]::IsNullOrWhiteSpace($cmdPath)) { $here = Split-Path -Parent $cmdPath }
}
# 兜底：任何调用方式下都保证能定位到服务目录，避免 Join-Path 拿到空值。
if ([string]::IsNullOrWhiteSpace($here)) { $here = ($env:USERPROFILE + '\Desktop\Mediary\service') }

$exe = Join-Path $here 'build\mediary_service.exe'
# 若主程序正被运行中的实例占用而过期，取最新构建的那个可执行文件。
$buildDir = Join-Path $here 'build'
if (Test-Path $buildDir) {
  $newest = Get-ChildItem $buildDir -Filter 'mediary_service*.exe' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if ($newest) { $exe = $newest.FullName }
}
$logDir = Join-Path $here '.cache'
$log = Join-Path $logDir 'service.log'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

function Test-Alive {
  foreach ($port in 8790..8799) {
    try {
      $res = Invoke-WebRequest "http://127.0.0.1:$port/api/health" -UseBasicParsing -TimeoutSec 1
      if ($res.Content -like '*mediary-local-scan*') { return $port }
    } catch {}
  }
  return $null
}

if ($Restart) {
  Get-Process -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith((Join-Path $here 'build'), [System.StringComparison]::OrdinalIgnoreCase) } |
    Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 600
}

$port = Test-Alive
if ($port) {
  Write-Host "  本机索引服务已在运行 · 端口 $port" -ForegroundColor DarkGray
  exit 0
}

if (-not (Test-Path $exe)) {
  Write-Host '  未找到 mediary_service.exe，尝试用 dart 直接运行…' -ForegroundColor Yellow
  $dart = ($env:USERPROFILE + '\flutter\flutter\bin\dart.bat')
  if (-not (Test-Path $dart)) { $dart = 'dart' }
  Start-Process -FilePath $dart -ArgumentList @('run', (Join-Path $here 'bin\mediary_service.dart')) `
    -WorkingDirectory $here -WindowStyle Hidden -RedirectStandardOutput $log -RedirectStandardError "$log.err"
} else {
  Start-Process -FilePath $exe -WorkingDirectory $here -WindowStyle Hidden `
    -RedirectStandardOutput $log -RedirectStandardError "$log.err"
}

# 等它把端口挂上（首次启动约 1–2 秒）
for ($i = 0; $i -lt 40; $i++) {
  Start-Sleep -Milliseconds 250
  $port = Test-Alive
  if ($port) { break }
}

if ($port) {
  Write-Host "  本机索引服务已启动 · 端口 $port" -ForegroundColor DarkGray
} else {
  Write-Host '  本机索引服务启动超时，可查看日志：' -ForegroundColor Yellow
  Write-Host "  $log" -ForegroundColor DarkGray
}
