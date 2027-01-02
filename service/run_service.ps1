# Mediary · 本机索引服务启动器（Windows）
# 在后台启动扫描服务；已经运行时不会重复启动。
# 服务只监听 127.0.0.1，且只返回索引里登记过的文件。

param([switch]$Restart, [string]$DartExe)  # 2027-01-02: -DartExe wins over env/config/PATH

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($here)) {
  $cmdPath = $MyInvocation.MyCommand.Path
  if (-not [string]::IsNullOrWhiteSpace($cmdPath)) { $here = Split-Path -Parent $cmdPath }
}
# 兜底：任何调用方式下都保证能定位到服务目录，避免 Join-Path 拿到空值。
# 2027-01-02: the old hardcoded absolute service-dir fallback is gone; the
# service dir is derived from this script location only.
if ([string]::IsNullOrWhiteSpace($here)) { throw 'Cannot locate service dir from script path; run run_service.ps1 from the repo service folder.' }
$repoRoot = Split-Path -Parent $here

# 2027-01-02 dynamic paths: tool lookup order is explicit parameter,
# MEDIARY_FLUTTER / MEDIARY_DART environment variable, mediary.local.json at
# the repo root (copy mediary.local.example.json), then PATH. No absolute
# machine path is baked into this script any more.
function Get-MediaryLocalConfig([string]$repoRoot) {
  $cfgPath = Join-Path $repoRoot 'mediary.local.json'
  if (Test-Path -LiteralPath $cfgPath) {
    try { return (Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json) } catch {}
  }
  return $null
}
function Resolve-MediaryTool([string]$name, [string]$explicit, [string]$envValue, $config) {
  $cands = @()
  if ($explicit) { $cands += $explicit }
  if ($envValue) { $cands += $envValue }
  if ($config -and $config.$name) { $cands += [string]$config.$name }
  foreach ($c in $cands) {
    if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path }
  }
  $onPath = Get-Command $name -ErrorAction SilentlyContinue
  if ($onPath) { return $onPath.Source }
  return $null
}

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
  $dart = Resolve-MediaryTool 'dart' $DartExe $env:MEDIARY_DART (Get-MediaryLocalConfig $repoRoot)
  if (-not $dart) { throw 'dart not found. Pass -DartExe <path>, set MEDIARY_DART, or copy mediary.local.example.json to mediary.local.json and fill in dart.' }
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
