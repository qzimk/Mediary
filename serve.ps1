# Mediary 本地启动器
# 启动一个只监听 127.0.0.1 的静态文件服务，然后用 Edge 的应用窗口打开。
# 关闭这个控制台窗口即停止服务。

param(
  [int]$Port = 0,
  [switch]$NoBrowser,
  # 调试模式：打开 Edge 远程调试端口并自动展开 DevTools。
  [switch]$DevTools
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($here)) {
  $cmdPath = $MyInvocation.MyCommand.Path
  if (-not [string]::IsNullOrWhiteSpace($cmdPath)) { $here = Split-Path -Parent $cmdPath }
}
if ([string]::IsNullOrWhiteSpace($here)) { $here = (Get-Location).Path }
Set-Location -LiteralPath $here
$root = Join-Path $here 'app\build\web'

if (-not (Test-Path (Join-Path $root 'index.html'))) {
  Write-Host ""
  Write-Host "  找不到构建产物：$root" -ForegroundColor Red
  Write-Host "  请先运行 build.ps1 重新构建。" -ForegroundColor Yellow
  Write-Host ""
  Read-Host "按回车退出"
  exit 1
}

$mime = @{
  '.html' = 'text/html; charset=utf-8'
  '.js'   = 'text/javascript; charset=utf-8'
  '.mjs'  = 'text/javascript; charset=utf-8'
  '.json' = 'application/json; charset=utf-8'
  '.css'  = 'text/css; charset=utf-8'
  '.wasm' = 'application/wasm'
  '.png'  = 'image/png'
  '.jpg'  = 'image/jpeg'
  '.jpeg' = 'image/jpeg'
  '.gif'  = 'image/gif'
  '.webp' = 'image/webp'
  '.svg'  = 'image/svg+xml'
  '.ico'  = 'image/x-icon'
  '.otf'  = 'font/otf'
  '.ttf'  = 'font/ttf'
  '.woff' = 'font/woff'
  '.woff2'= 'font/woff2'
  '.map'  = 'application/json'
  '.txt'  = 'text/plain; charset=utf-8'
  '.md'   = 'text/plain; charset=utf-8'
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
$listener.Start()
$actualPort = $listener.LocalEndpoint.Port
$url = "http://127.0.0.1:$actualPort/"

Write-Host ""
Write-Host "  Mediary  ·  One Library. Every Format." -ForegroundColor Yellow
Write-Host "  ---------------------------------------------------"
Write-Host "  服务地址  $url"
Write-Host "  静态目录  $root"
Write-Host "  浏览器    Microsoft Edge (应用窗口)"
Write-Host ""
Write-Host "  关闭这个窗口即可停止服务。" -ForegroundColor DarkGray
Write-Host ""

if (-not $NoBrowser) {
  $edge = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
  if (-not (Test-Path $edge)) { $edge = 'C:\Program Files\Microsoft\Edge\Application\msedge.exe' }
  $edgeArgs = @("--app=$url", '--window-size=1500,940')
  if ($DevTools) {
    $edgeArgs += @('--remote-debugging-port=9333', '--auto-open-devtools-for-tabs')
  }
  if (Test-Path $edge) {
    Start-Process -FilePath $edge -ArgumentList $edgeArgs
  } else {
    Start-Process $url
  }
}

while ($true) {
  $client = $null
  try {
    $client = $listener.AcceptTcpClient()
    $client.NoDelay = $true
    $stream = $client.GetStream()
    $stream.ReadTimeout = 4000

    $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::ASCII, $false)
    $requestLine = $reader.ReadLine()
    if ([string]::IsNullOrWhiteSpace($requestLine)) { continue }
    while ($true) {
      $header = $reader.ReadLine()
      if ($null -eq $header -or $header -eq '') { break }
    }

    $parts = $requestLine.Split(' ')
    $method = $parts[0]
    $rawPath = if ($parts.Length -gt 1) { $parts[1] } else { '/' }
    $rawPath = $rawPath.Split('?')[0]
    if ($rawPath -eq '/') { $rawPath = '/index.html' }
    $decoded = [System.Uri]::UnescapeDataString($rawPath)
    $decoded = $decoded.TrimStart('/')
    if ($decoded -eq '') { $decoded = 'index.html' }

    $target = [System.IO.Path]::GetFullPath((Join-Path $root $decoded))
    $isInside = $target.StartsWith([System.IO.Path]::GetFullPath($root), [System.StringComparison]::OrdinalIgnoreCase)

    if (-not $isInside -or -not (Test-Path -LiteralPath $target -PathType Leaf)) {
      $body = [System.Text.Encoding]::UTF8.GetBytes('404 Not Found')
      $head = "HTTP/1.1 404 Not Found`r`nContent-Type: text/plain; charset=utf-8`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n"
      $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
      $stream.Write($hb, 0, $hb.Length)
      $stream.Write($body, 0, $body.Length)
    } else {
      if ($method -eq 'HEAD') {
        $len = (Get-Item -LiteralPath $target).Length
        $ext = [System.IO.Path]::GetExtension($target).ToLowerInvariant()
        $ct = if ($mime.ContainsKey($ext)) { $mime[$ext] } else { 'application/octet-stream' }
        $head = "HTTP/1.1 200 OK`r`nContent-Type: $ct`r`nContent-Length: $len`r`nConnection: close`r`n`r`n"
        $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
        $stream.Write($hb, 0, $hb.Length)
      } else {
        $bytes = [System.IO.File]::ReadAllBytes($target)
        $ext = [System.IO.Path]::GetExtension($target).ToLowerInvariant()
        $ct = if ($mime.ContainsKey($ext)) { $mime[$ext] } else { 'application/octet-stream' }
        # 代码与入口必须每次校验，否则重新构建后浏览器会继续跑一天前的旧包；
        # 字体、图片、wasm 等按内容寻址的资源才适合长缓存。
        $noCache = @('.html', '.js', '.mjs', '.json')
        $cache = if ($noCache -contains $ext) { 'no-cache, must-revalidate' } else { 'public, max-age=86400' }
        $head = "HTTP/1.1 200 OK`r`nContent-Type: $ct`r`nContent-Length: $($bytes.Length)`r`nCache-Control: $cache`r`nConnection: close`r`n`r`n"
        $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
        $stream.Write($hb, 0, $hb.Length)
        $stream.Write($bytes, 0, $bytes.Length)
      }
    }
    $stream.Flush()
  } catch {
    # 单个连接失败不影响服务继续运行
  } finally {
    if ($client -ne $null) { $client.Close() }
  }
}
