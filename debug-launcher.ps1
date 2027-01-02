# Mediary · 调试启动器（原生 Windows）
#
# 2026-12-06 修正：默认路径改回原生桌面。
#   之前这里用 `flutter run -d web-server` + Edge `--app` 打开，看起来像桌面应用，
#   实际跑在浏览器里：拿不到整机文件、视频/音频走 HTML 元素、倍速继承浏览器。
#   现在默认启动 Flutter Windows 原生调试会话；需要网页版时显式加 -Web。
#
# 用法：
#   启动 Mediary 调试.bat                原生 Windows 调试（hot reload）
#   启动 Mediary 调试.bat -NoLaunch      只自检服务和脚本链路
#   启动 Mediary 调试.bat -Web           旧的 Web 调试（仅供界面预览，不是产品）
#   启动 Mediary 调试.bat -Web -Device chrome
#
# 热重载：控制台按 r 重载、按 q 退出。后台索引服务独立运行。

param(
  # 自检模式：只启动服务并检查环境，不运行 flutter run。
  [switch]$NoLaunch,
  # 显式走旧的 Web 调试链路（非产品形态）。
  [switch]$Web,
  # Web 调试服务监听端口。
  [int]$WebPort = 8891,
  # Web 调试宿主浏览器：edge / chrome。
  [string]$Device = 'edge',
  # 2027-01-02: explicit flutter path wins over env/config/PATH.
  [string]$FlutterExe
)

$ErrorActionPreference = 'Continue'

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# 目录解析三级兜底：$PSScriptRoot → 调用路径 → 已知安装位置。
$root = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($root)) {
  $cmdPath = $MyInvocation.MyCommand.Path
  if (-not [string]::IsNullOrWhiteSpace($cmdPath)) { $root = Split-Path -Parent $cmdPath }
}
# 2027-01-02: the old hardcoded absolute root fallback is gone; the repo
# root is derived from this script location only. If neither script root
# nor invocation path is known, fail loudly instead of guessing a machine path.
if ([string]::IsNullOrWhiteSpace($root)) { throw 'Cannot locate Mediary repo root from script path; run debug-launcher.ps1 from the repo root.' }

$appDir = Join-Path $root 'app'
$serviceScript = Join-Path $root 'service\run_service.ps1'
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
$flutter = Resolve-MediaryTool 'flutter' $FlutterExe $env:MEDIARY_FLUTTER (Get-MediaryLocalConfig $root)
if (-not $flutter) { throw 'flutter not found. Pass -FlutterExe <path>, set MEDIARY_FLUTTER, or copy mediary.local.example.json to mediary.local.json and fill in flutter.' }

Write-Host ''
Write-Host '  Mediary · Debug' -ForegroundColor Yellow
Write-Host '  ---------------------------------------------------'
Write-Host "  项目目录  $root"
if ($Web) {
  Write-Host '  运行形态  Web 调试（已边缘化，仅留作界面预览）' -ForegroundColor DarkYellow
  Write-Host '            Web 下没有整机文件、内嵌视频与音频播放，倍速跟随浏览器；' -ForegroundColor DarkYellow
  Write-Host '            产品形态只有原生 desktop，见 docs/adr/0004-web-legacy-retired.md' -ForegroundColor DarkYellow
} else {
  Write-Host '  运行形态  原生 Windows 调试（Flutter Windows）' -ForegroundColor Green
}
Write-Host '  热重载    控制台按 r 重载 / 按 q 退出'
Write-Host ''

# 1. 本机索引服务：已在运行则复用，不重复启动。
& powershell -NoProfile -ExecutionPolicy Bypass -File $serviceScript

if ($NoLaunch) {
  Write-Host ''
  Write-Host '  -NoLaunch 自检完成：服务与脚本链路正常，未启动 flutter run。' -ForegroundColor DarkGray
  return
}

Set-Location -LiteralPath $appDir

if (-not $Web) {
  # 2a. 原生 Windows 调试会话：和产品同一条渲染/媒体链路。
  Write-Host '  启动 Flutter Windows 调试进程…（首次编译约 1–3 分钟）' -ForegroundColor DarkGray
  & $flutter run -d windows --no-pub
  if ($LASTEXITCODE -ne 0) {
    Write-Host ''
    Write-Host "  原生调试退出（exit=$LASTEXITCODE）。" -ForegroundColor Yellow
  }
  return
}

# 2b. 旧的 Web 调试（保留能力，仅供界面预览）。
function Test-PortFree([int]$p) {
  try {
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $p)
    $l.Start(); $l.Stop(); return $true
  } catch { return $false }
}

while (-not (Test-PortFree $WebPort) -and $WebPort -lt 8899) { $WebPort++ }
$uri = "http://localhost:$WebPort"

$edge = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
if (-not (Test-Path $edge)) { $edge = 'C:\Program Files\Microsoft\Edge\Application\msedge.exe' }
$chrome = 'C:\Program Files\Google\Chrome\Application\chrome.exe'
if (-not (Test-Path $chrome)) { $chrome = 'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe' }
$hostExe = if ($Device -eq 'chrome') { $chrome } else { $edge }

Write-Host "  Web 调试端口 $WebPort（本机文件、内嵌视频、音频在 Web 下不可用）" -ForegroundColor DarkYellow
$watcher = Start-Job -Name 'mediary-app-window' -ArgumentList $uri, $hostExe -ScriptBlock {
  param($uri, $hostExe)
  for ($i = 0; $i -lt 600; $i++) {
    try {
      $r = Invoke-WebRequest -Uri $uri -UseBasicParsing -TimeoutSec 2
      if ($r.StatusCode -eq 200) {
        if (Test-Path $hostExe) {
          Start-Process -FilePath $hostExe -ArgumentList @("--app=$uri", '--window-size=1500,940')
        } else {
          Start-Process $uri
        }
        return
      }
    } catch {}
    Start-Sleep -Milliseconds 500
  }
}

& $flutter run -d web-server --web-port $WebPort --no-web-resources-cdn
Stop-Job -Id $watcher.Id -ErrorAction SilentlyContinue
Remove-Job -Id $watcher.Id -Force -ErrorAction SilentlyContinue