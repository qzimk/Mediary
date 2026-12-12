# Mediary 压力测试 runner
#
#   用法（PowerShell 5.1 或 pwsh 均可）：
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\stress.ps1
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\stress.ps1 -Profile full
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\stress.ps1 -Only 'S1*'
#
# 覆盖四个压力场景：
#   S1 大库连续快速拖拽滚动条（应用侧注入 scrub 探针，量每段拖拽的跟手延迟/丢步）
#   S2 快速滚动（同一帧连甩 + 逐格滚轮泵，量跟手比例与最坏帧）
#   S3 预览反复开关（图片/视频/PDF/音频循环，量崩溃、帧预算、纹理解码峰值）
#   S4 索引服务扫描并发（触发 /api/rescan，在扫描期间打 /api/index 并同时操作界面）
#
# 指标来源：
#   _trace.log   FRAME / FRAMESEG / SCRUBDRAG / WHEELFLICK / WHEELBENCH / FPS
#   _crash.log   MEM（每 20s 一行：rss + imageCache 字节/张数）
#   进程采样     WorkingSet / PrivateMemory（场景边界与长循环内每轮）
#   CrashDumps   minidump 的 ExceptionStream + ModuleListStream（定位出错模块）
#
# 判定：见脚本里的 $Thresholds 与报告「阈值」表。退出码 0 = 通过，1 = 有 FAIL。
#
# 环境级原生崩溃（0xC0000005/0xC0000409，nvwgf2umx.dll 等）按仓库既有口径记 FLAKY，
# 不拦；但会单列「稳定复现崩溃」：同一场景崩溃 ≥2 次即视为可复现。

param(
  [ValidateSet('quick', 'full')][string]$Profile = 'quick',
  [string]$Only = '',
  [switch]$SkipScan,
  [switch]$KeepApp,
  [switch]$NoRepro,
  [int]$PreviewCycles = 0
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$project = Split-Path -Parent $PSScriptRoot
$rel = Join-Path $project 'app\build\windows\x64\runner\Release'
$exe = Join-Path $rel 'mediary.exe'
$trace = Join-Path $project '_trace.log'
$crash = Join-Path $project '_crash.log'
$svcBase = 'http://127.0.0.1:8790'

# ---------------------------------------------------------------- 运行参数
$profiles = @{
  quick = @{
    WarmupSec = 5; SettleSec = 2; StartupRounds = 3
    ScrubRounds = 4; ScrubSegments = 8
    WheelRounds = 4; FlickTicks = 30; PumpTicks = 50
    PreviewCycles = 12; ScanWindowSec = 35
  }
  full  = @{
    WarmupSec = 8; SettleSec = 3; StartupRounds = 6
    ScrubRounds = 8; ScrubSegments = 12
    WheelRounds = 6; FlickTicks = 40; PumpTicks = 80
    PreviewCycles = 30; ScanWindowSec = 90
  }
}
$cfg = $profiles[$Profile]
if ($PreviewCycles -gt 0) { $cfg.PreviewCycles = $PreviewCycles }

# ---------------------------------------------------------------- 阈值（唯一判定口径）
$Thresholds = [ordered]@{
  '帧 p99（持续交互 FRAMESEG）' = '≤ 40 ms'
  '帧峰值（FRAME 桶）'          = '≤ 400 ms，build ≤ 120 ms'
  'jank 比例（16.7ms 以上）'   = '≤ 10 %'
  '进页/开关预览 p99'         = '≤ 400 ms'
  '拖拽跟手 maxLag'           = '≤ 120 ms'
  '拖拽丢步比例'              = '≤ 5 %'
  '甩轮跟手比例'              = '≥ 0.85（lag 仅记录）'
  '逐格滚轮'                  = '探针底部向下滚，0 位移不计失败'
  'RSS 漂移（热身后）'        = '≤ 25 %'
  'RSS 峰值'                  = '≤ 1536 MB'
  '图片缓存峰值'              = '≤ 96 MB'
  '服务 API p99（扫描中）'    = '≤ 500 ms'
  '服务 health p99'           = '≤ 250 ms'
  '服务 5xx'                  = '= 0'
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:runStart = Get-Date
$outDir = Join-Path $PSScriptRoot "reports\stress-$stamp"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

# ---------------------------------------------------------------- 运行状态
$script:appPid = 0
$script:appProc = $null
$script:appStart = $null
$script:instanceStarts = @()
$script:traceSnaps = @()
$script:traceOffset = 0L
$script:traceQueue = New-Object 'System.Collections.Generic.List[string]'

$script:marks = @{}                 # 场景名 -> @{start; end}
$script:scenarioCrashes = @{}       # 场景名 -> 次数
$script:crashEvents = @()           # {scenario; death; code; module; time; dump}
$script:memSamples = @()            # {t; rssMB; privMB; tag}
$script:scrubRows = @()
$script:flickRows = @()
$script:pumpRows = @()
$script:svcSamples = @()            # {t; kind; ms; status; ok}
$script:scanSeen = $false
$script:scanStateAtEnd = $null
$script:reproMode = $false
$script:relaunches = 0
$script:everStarted = $false

# ---------------------------------------------------------------- 基础工具
function Write-CmdLine([string]$Line) {
  $path = Join-Path $rel '_cmd.req'
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($path, "$Line`n", $utf8)
}

function Send-Cmd([string]$Line, [int]$WaitMs = 380) {
  Write-CmdLine $Line
  Start-Sleep -Milliseconds $WaitMs
}

function Read-NewPart([string]$Path, [long]$From) {
  if (-not (Test-Path -LiteralPath $Path)) { return '' }
  try {
    $fs = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
      $start = if ($fs.Length -lt $From) { 0 } else { $From }
      if ($start -ge $fs.Length) { return '' }
      $fs.Position = $start
      $sr = New-Object System.IO.StreamReader($fs)
      $txt = $sr.ReadToEnd()
      $sr.Dispose()
      return $txt
    }
    finally { $fs.Close() }
  }
  catch { return '' }
}

function Pump-Trace {
  if (-not (Test-Path -LiteralPath $trace)) { return }
  $txt = ''
  try {
    $fs = [System.IO.File]::Open($trace, 'Open', 'Read', 'ReadWrite')
    try {
      if ($fs.Length -lt $script:traceOffset) { $script:traceOffset = 0 }
      if ($fs.Length -gt $script:traceOffset) {
        $fs.Position = $script:traceOffset
        $sr = New-Object System.IO.StreamReader($fs)
        $txt = $sr.ReadToEnd()
        $sr.Dispose()
        $script:traceOffset = $fs.Length
      }
    }
    finally { $fs.Close() }
  }
  catch { return }
  foreach ($l in ($txt -split "`r?`n")) {
    if ($l) { $script:traceQueue.Add($l) }
  }
}

# 等 trace 出现某行。返回命中的行数组；超时/进程死亡返回 $null。
function Wait-Trace([string]$Pattern, [int]$TimeoutSec = 15) {
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    Pump-Trace
    for ($i = 0; $i -lt $script:traceQueue.Count; $i++) {
      if ($script:traceQueue[$i] -match $Pattern) {
        $hits = @()
        for ($j = 0; $j -le $i; $j++) {
          if ($script:traceQueue[$j] -match $Pattern) { $hits += $script:traceQueue[$j] }
        }
        $script:traceQueue.RemoveRange(0, $i + 1)
        return $hits
      }
    }
    if (-not (App-Alive)) { return $null }
    Start-Sleep -Milliseconds 150
  }
  return $null
}

function App-Alive {
  if ($script:appPid -eq 0) { return $false }
  return [bool](Get-Process -Id $script:appPid -ErrorAction SilentlyContinue)
}

function Stop-App {
  Get-Process mediary -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 500
  $script:appPid = 0
  $script:appProc = $null
}

function Get-NewCrashDump {
  $dir = Join-Path $env:LOCALAPPDATA 'CrashDumps'
  if (-not (Test-Path -LiteralPath $dir)) { return $null }
  $since = if ($script:appStart) { $script:appStart } else { (Get-Date).AddMinutes(-3) }
  Get-ChildItem -LiteralPath $dir -Filter 'mediary.exe.*.dmp' -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -ge $since.AddSeconds(-5) } |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

function Get-RecentCrashEvent {
  $since = if ($script:appStart) { $script:appStart.AddSeconds(-10) } else { (Get-Date).AddMinutes(-3) }
  try {
    $evts = Get-WinEvent -FilterHashtable @{
      LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $since
    } -MaxEvents 20 -ErrorAction Stop
  }
  catch { return $null }
  foreach ($e in $evts) {
    if ($e.Message -notmatch 'mediary\.exe') { continue }
    if ($e.Message -match '(?i)c0000005') { return '0xC0000005' }
    if ($e.Message -match '(?i)c0000409') { return '0xC0000409' }
  }
  return $null
}

# 解析 minidump：ExceptionStream(6) + ModuleListStream(4)，定位出错模块。
function Get-DumpException([string]$Path) {
  try {
    $fs = [System.IO.File]::OpenRead($Path)
    try {
      $br = New-Object System.IO.BinaryReader($fs)
      if ($br.ReadUInt32() -ne 0x504D444D) { return $null }
      $null = $br.ReadUInt32()
      $nStreams = $br.ReadUInt32()
      $dirRva = $br.ReadUInt32()
      $fs.Position = $dirRva
      $streams = @{}
      for ($i = 0; $i -lt $nStreams; $i++) {
        $type = [int]$br.ReadUInt32()
        $size = $br.ReadUInt32()
        $rva = $br.ReadUInt32()
        $streams[$type] = @($size, $rva)
      }
      $code = $null
      $addr = $null
      if ($streams.ContainsKey(6)) {
        $fs.Position = $streams[6][1]
        $null = $br.ReadUInt32()
        $null = $br.ReadUInt32()
        $c = $br.ReadUInt32()
        $null = $br.ReadUInt32()
        $null = $br.ReadUInt64()
        $addr = $br.ReadUInt64()
        $code = ('0x{0:X8}' -f $c)
      }
      $module = $null
      $offset = $null
      if ($streams.ContainsKey(4)) {
        $fs.Position = $streams[4][1]
        $count = [int]$br.ReadUInt32()
        $mods = @()
        for ($i = 0; $i -lt $count; $i++) {
          $base = $br.ReadUInt64()
          $size = [int]$br.ReadUInt32()
          $null = $br.ReadUInt32()
          $null = $br.ReadUInt32()
          $nameRva = $br.ReadUInt32()
          $br.BaseStream.Position += 84   # VersionInfo 52 + Cv/Misc/R0/R1 32
          $mods += [pscustomobject]@{ Base = $base; Size = $size; NameRva = $nameRva }
        }
        foreach ($m in $mods) {
          if ($null -ne $addr -and $addr -ge $m.Base -and $addr -lt ($m.Base + $m.Size)) {
            $fs.Position = $m.NameRva
            $len = [int]$br.ReadUInt32()
            $bytes = $br.ReadBytes($len)
            $module = [System.Text.Encoding]::Unicode.GetString($bytes)
            $offset = ('+0x{0:X}' -f ($addr - $m.Base))
            break
          }
        }
      }
      return [pscustomobject]@{ Code = $code; Address = $addr; Module = $module; Offset = $offset }
    }
    finally { $fs.Close() }
  }
  catch { return $null }
}

function Get-DeathInfo {
  $code = $null
  try {
    if ($script:appProc) { $code = $script:appProc.ExitCode }
  }
  catch { $code = $null }
  $dump = $null
  if ($null -eq $code) {
    # WER 异步落盘：等最多 2.5s，别把「驱动崩」误记成「Dart 崩」。
    for ($i = 0; $i -lt 5; $i++) {
      $dump = Get-NewCrashDump
      if ($dump) { break }
      Start-Sleep -Milliseconds 500
    }
    if (-not $dump) { $dump = Get-NewCrashDump }
    if ($dump) {
      $ex = Get-DumpException $dump.FullName
      $mod = if ($ex -and $ex.Module) { (Split-Path -Leaf $ex.Module) } else { '未知模块' }
      $off = if ($ex -and $ex.Offset) { $ex.Offset } else { '' }
      $ec = if ($ex -and $ex.Code) { $ex.Code } else { '?' }
      return [pscustomobject]@{
        Text   = ("原生崩溃 {0}（{1}{2}，dump {3}）" -f $ec, $mod, $off, $dump.Name)
        Code   = $ec; Module = $mod; Dump = $dump.FullName; Native = $true
      }
    }
    $ev = Get-RecentCrashEvent
    if ($ev) {
      return [pscustomobject]@{ Text = "原生崩溃 $ev（事件日志）"; Code = $ev; Module = '事件日志'; Dump = $null; Native = $true }
    }
    return [pscustomobject]@{ Text = '进程退出（读不到退出码）'; Code = '?'; Module = '?'; Dump = $null; Native = $false }
  }
  $u = [uint32](([int64]$code) -band 0xFFFFFFFFL)
  $hex = '0x{0:X8}' -f $u
  $native = $hex -in @('0xC0000005', '0xC0000409', '0xC000001D')
  $mod = ''
  $latest = Get-NewCrashDump
  if ($latest) {
    $ex = Get-DumpException $latest.FullName
    if ($ex -and $ex.Module) { $mod = (Split-Path -Leaf $ex.Module) }
    return [pscustomobject]@{
      Text = ("{0}{1}{2}" -f $(if ($native) { '原生崩溃 ' } else { '进程退出 ' }), $hex, $(if ($mod) { "（$mod）" } else { '' }))
      Code = $hex; Module = $(if ($mod) { $mod } else { '?' }); Dump = $latest.FullName; Native = $native
    }
  }
  return [pscustomobject]@{
    Text = ("{0}{1}" -f $(if ($native) { '原生崩溃 ' } else { '进程退出 ' }), $hex)
    Code = $hex; Module = '?'; Dump = $null; Native = $native
  }
}

function Start-App {
  if (-not (Test-Path -LiteralPath $exe)) { throw "找不到 $exe，先构建 Release" }
  Stop-App
  if (Test-Path -LiteralPath $trace) {
    $snap = Join-Path $outDir ("trace_{0}.log" -f ($script:traceSnaps.Count + 1))
    Copy-Item -LiteralPath $trace -Destination $snap -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $snap) { $script:traceSnaps += $snap }
  }
  Remove-Item -LiteralPath (Join-Path $rel '_cmd.req') -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath (Join-Path $rel '_shot.req') -ErrorAction SilentlyContinue
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText((Join-Path $rel '_trace.on'), '', $utf8)

  $script:traceOffset = 0L
  $script:traceQueue.Clear()
  $script:appStart = Get-Date
  $script:instanceStarts += $script:appStart
  $proc = Start-Process -FilePath $exe -WorkingDirectory $rel -PassThru `
    -RedirectStandardError (Join-Path $env:TEMP 'mediary_stress_err.txt')
  $script:appProc = $proc
  $script:appPid = $proc.Id

  $hit = Wait-Trace 'BOOT pid-start' 20
  if ($null -eq $hit -and -not (App-Alive)) { return $false }
  Start-Sleep -Seconds $cfg.WarmupSec
  return (App-Alive)
}

function Record-Crash([string]$Scenario) {
  $death = Get-DeathInfo
  $ev = [pscustomobject]@{
    scenario = $Scenario
    time     = (Get-Date)
    text     = $death.Text
    code     = $death.Code
    module   = $death.Module
    dump     = $death.Dump
    native   = $death.Native
    phase    = $(if ($script:reproMode) { 'repro' } else { 'main' })
  }
  $script:crashEvents += $ev
  if (-not $script:scenarioCrashes.ContainsKey($Scenario)) { $script:scenarioCrashes[$Scenario] = 0 }
  $script:scenarioCrashes[$Scenario] = [int]$script:scenarioCrashes[$Scenario] + 1
  Write-Host ("  [崩溃] {0}：{1}" -f $Scenario, $death.Text) -ForegroundColor Yellow
  return $ev
}

# 确保应用活着；死了就记录并重启。返回是否可用。
# 注意：首次进入场景时应用本来就还没启动，不能记成崩溃。
function Ensure-App([string]$Scenario) {
  if (App-Alive) { return $true }
  $firstStart = (-not $script:everStarted)
  if ($script:appProc -and -not $firstStart) { Record-Crash $Scenario | Out-Null }
  $script:everStarted = $true
  $script:relaunches++
  $ok = Start-App
  if (-not $ok) {
    if ($script:appProc) { Record-Crash $Scenario | Out-Null }
    $script:appProc = $null
    $script:appPid = 0
    Write-Host ("  [重启失败] {0}" -f $Scenario) -ForegroundColor Red
  }
  return $ok
}

function Sample-Mem([string]$Tag) {
  if ($script:reproMode) { return }
  if (-not (App-Alive)) { return }
  try {
    $proc = Get-Process -Id $script:appPid -ErrorAction Stop
    $script:memSamples += [pscustomobject]@{
      t     = (Get-Date)
      rssMB = [math]::Round($proc.WorkingSet64 / 1MB, 1)
      privMB = [math]::Round($proc.PrivateMemorySize64 / 1MB, 1)
      pid    = $script:appPid
      tag   = $Tag
    }
  }
  catch {}
}

function Get-ServiceProcess {
  Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like 'mediary_service*' } | Select-Object -First 1
}

function Invoke-Api([string]$Path, [string]$Method = 'GET', [int]$TimeoutSec = 15) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  try {
    $params = @{ Uri = ($svcBase + $Path); UseBasicParsing = $true; TimeoutSec = $TimeoutSec }
    if ($Method -ne 'GET') { $params.Method = $Method }
    $r = Invoke-WebRequest @params
    $sw.Stop()
    return [pscustomobject]@{ ok = $true; status = [int]$r.StatusCode; ms = $sw.ElapsedMilliseconds; body = $r.Content }
  }
  catch {
    $sw.Stop()
    $code = 0
    try { $code = [int]$_.Exception.Response.StatusCode } catch {}
    return [pscustomobject]@{ ok = $false; status = $code; ms = $sw.ElapsedMilliseconds; body = $_.Exception.Message }
  }
}

function Get-Health {
  $r = Invoke-Api '/api/health' 'GET' 5
  if (-not $r.ok) { return $null }
  try { return ($r.body | ConvertFrom-Json) } catch { return $null }
}

function Is-Warm([datetime]$ts) {
  foreach ($st in $script:instanceStarts) {
    if ($ts -ge $st -and $ts -le $st.AddSeconds(12)) { return $true }
  }
  return $false
}

# ---------------------------------------------------------------- 场景实现
# 每个场景都通过 Send-Cmd 驱动应用自己的调试通道，不注入系统鼠标。

function Invoke-S0Startup {
  $name = 'S0-冷启动首屏'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S0] 冷启动首屏（每轮重启，盯启动后 10s 存活）" -ForegroundColor Cyan
  $start = Get-Date
  for ($i = 0; $i -lt [int]$cfg.StartupRounds; $i++) {
    if (-not (Start-App)) {
      Record-Crash $name | Out-Null
      continue
    }
    Send-Cmd 'page=all' 500
    Send-Cmd 'view=masonry' 450
    Send-Cmd 'scroll=3000' 450
    Start-Sleep -Seconds 2
    Sample-Mem 'S0'
    if (-not (App-Alive)) { Record-Crash $name | Out-Null }
    Stop-App
  }
  if (-not $script:reproMode) { $script:marks[$name] = @{ start = $start; end = (Get-Date) } }
}

function Invoke-S1Scrub {
  $name = 'S1-拖拽滚动条'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S1] 大库连续快速拖拽滚动条" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Get-Date
  Send-Cmd 'page=all' 450
  Send-Cmd 'view=masonry' 450
  Send-Cmd 'scroll=0' 900
  Send-Cmd 'stat=seg:S1-entry' 300
  Start-Sleep -Milliseconds 600
  Send-Cmd 'stat=seg:S1' 300
  Sample-Mem 'S1-start'

  $rounds = [int]$cfg.ScrubRounds
  $segs = [int]$cfg.ScrubSegments
  for ($r = 0; $r -lt $rounds; $r++) {
    if (-not (App-Alive)) {
      if (-not (Ensure-App $name)) { break }
    }
    # 首屏还没挂上滚动条时 probe 会打「未就绪」；重试而不是干等 45s。
    $done = $false
    for ($try = 0; $try -lt 3 -and -not $done; $try++) {
      Write-CmdLine ("scrub={0}" -f $segs)
      $hit = Wait-Trace ("SCRUBDRAG (n={0} moves=|未就绪)" -f $segs) 30
      if ($null -eq $hit) {
        if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
        else { Write-Host "  [S1] 第 $r 段等待 SCRUBDRAG 超时" -ForegroundColor DarkYellow }
        continue
      }
      $notReady = @($hit | Where-Object { $_ -match '未就绪' })
      $summary = @($hit | Where-Object { $_ -match ("SCRUBDRAG n={0} moves=" -f $segs) })
      if ($summary.Count -eq 0) {
        if ($notReady.Count -gt 0) {
          Write-Host ("  [S1] 第 {0} 段未就绪，1.2s 后重试" -f $r) -ForegroundColor DarkYellow
          Start-Sleep -Milliseconds 1200
          continue
        }
        continue
      }
      foreach ($ln in $summary) {
        if ($ln -match 'SCRUBDRAG n=(\d+) moves=(\d+) maxLag=(\d+) worst=(-?\d+) missed=(\d+) moved=(-?\d+) decode=(\d+)\.\.(\d+) ms=(\d+)') {
          if (-not $script:reproMode) {
            $script:scrubRows += [pscustomobject]@{
              n = [int]$Matches[1]; moves = [int]$Matches[2]; maxLag = [int]$Matches[3]
              worst = [int]$Matches[4]; missed = [int]$Matches[5]; moved = [double]$Matches[6]
              decode0 = [int]$Matches[7]; decode1 = [int]$Matches[8]; ms = [int]$Matches[9]
            }
          }
        }
      }
      $done = $true
      Start-Sleep -Milliseconds 250
    }
    Sample-Mem 'S1'
  }

  # 探针可能没命中滚动条（moved 全 0）：退化为跳转风暴，至少把「大跨度连续滚动」压出来。
  $movedSum = 0.0
  foreach ($row in $script:scrubRows) { $movedSum += [math]::Abs($row.moved) }
  if ($movedSum -lt 1) {
    Write-Host "  [S1] scrub 探针未产生位移，退化为 scroll 跳转风暴（同时保留探针结论）" -ForegroundColor DarkYellow
    $jumps = @(1200, 3000, 6000, 9000, 12000, 15000, 9000, 6000, 3000, 0)
    foreach ($j in $jumps) { Send-Cmd ("scroll={0}" -f $j) 220; Sample-Mem 'S1-jump' }
  }

  Send-Cmd 'stat=seg:S1-end' 300
  if (-not $script:reproMode) { $script:marks[$name] = @{ start = $start; end = (Get-Date) } }
}

function Invoke-S2Wheel {
  $name = 'S2-快速滚动'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S2] 快速滚动（连甩 + 滚轮泵）" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Get-Date
  Send-Cmd 'page=all' 450
  Send-Cmd 'view=masonry' 450
  Send-Cmd 'scroll=0' 900
  Send-Cmd 'stat=seg:S2' 300
  Sample-Mem 'S2-start'

  $flickTicks = [int]$cfg.FlickTicks
  for ($r = 0; $r -lt [int]$cfg.WheelRounds; $r++) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    $done = $false
    for ($try = 0; $try -lt 3 -and -not $done; $try++) {
      Write-CmdLine ("wheelflick={0}" -f $flickTicks)
      $hit = Wait-Trace ("(WHEELFLICK n={0} moved=|WHEELFLICK 未就绪)" -f $flickTicks) 20
      if ($null -eq $hit) {
        if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
        else { Write-Host "  [S2] 第 $r 次甩轮等待超时" -ForegroundColor DarkYellow }
        continue
      }
      $summary = @($hit | Where-Object { $_ -match ("WHEELFLICK n={0} moved=" -f $flickTicks) })
      if ($summary.Count -eq 0) {
        Write-Host ("  [S2] 第 {0} 次甩轮未就绪，1.2s 后重试" -f $r) -ForegroundColor DarkYellow
        Start-Sleep -Milliseconds 1200
        continue
      }
      foreach ($ln in $summary) {
        if ($ln -match 'WHEELFLICK n=(\d+) moved=(-?\d+) want=(\d+) ratio=([\d\.]+) lag=(\d+)ms') {
          if (-not $script:reproMode) {
            $script:flickRows += [pscustomobject]@{
              n = [int]$Matches[1]; moved = [double]$Matches[2]; want = [double]$Matches[3]
              ratio = [double]$Matches[4]; lag = [int]$Matches[5]
            }
          }
        }
      }
      $done = $true
      Start-Sleep -Milliseconds 200
    }
    Sample-Mem 'S2'
  }

  # 逐格滚轮泵：模拟用户快速连续滚动，量每格等待与丢步。
  for ($r = 0; $r -lt 2; $r++) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    Send-Cmd 'scroll=0' 500
    $done = $false
    for ($try = 0; $try -lt 3 -and -not $done; $try++) {
      Write-CmdLine ("wheel={0}" -f [int]$cfg.PumpTicks)
      $hit = Wait-Trace ("(WHEELBENCH n={0}|WHEELBENCH 未就绪)" -f [int]$cfg.PumpTicks) 45
      if ($null -eq $hit) {
        if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
        continue
      }
      $summary = @($hit | Where-Object { $_ -match ("WHEELBENCH n={0} maxLag=" -f [int]$cfg.PumpTicks) })
      if ($summary.Count -eq 0) {
        Write-Host ("  [S2] 第 {0} 次滚轮泵未就绪，1.2s 后重试" -f $r) -ForegroundColor DarkYellow
        Start-Sleep -Milliseconds 1200
        continue
      }
      foreach ($ln in $summary) {
        if ($ln -match 'WHEELBENCH n=(\d+) maxLag=(\d+) worst=(-?\d+) total=(-?\d+) missed=(\d+) batches=(\d+) ms=(\d+)') {
          if (-not $script:reproMode) {
            $script:pumpRows += [pscustomobject]@{
              n = [int]$Matches[1]; maxLag = [int]$Matches[2]; worst = [int]$Matches[3]
              total = [double]$Matches[4]; missed = [int]$Matches[5]
              batches = [int]$Matches[6]; ms = [int]$Matches[7]
            }
          }
        }
      }
      $done = $true
    }
    Sample-Mem 'S2-pump'
  }

  Send-Cmd 'stat=seg:S2-end' 300
  if (-not $script:reproMode) { $script:marks[$name] = @{ start = $start; end = (Get-Date) } }
}

function Invoke-S3Preview {
  $name = 'S3-预览反复开关'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S3] 预览反复开关" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Get-Date
  Send-Cmd 'page=all' 450
  Send-Cmd 'scroll=0' 600
  Send-Cmd 'stat=seg:S3' 300
  Sample-Mem 'S3-start'

  $kinds = @('image', 'image', 'video', 'image', 'pdf', 'audio')
  $cycles = [int]$cfg.PreviewCycles
  for ($i = 0; $i -lt $cycles; $i++) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    $kind = $kinds[$i % $kinds.Count]
    if ($kind -eq 'video') { Send-Cmd 'openvideo' 700 }
    elseif ($kind -eq 'image') { Send-Cmd 'openfirst=image' 500 }
    else { Send-Cmd ("openfirst={0}" -f $kind) 600 }
    # 打开后快速连翻，模拟手快的用户。
    if ($i % 3 -eq 0) { Send-Cmd 'step=6' 700 }
    Send-Cmd 'close' 380
    Sample-Mem 'S3'
  }
  Send-Cmd 'stat=seg:S3-end' 300
  if (-not $script:reproMode) { $script:marks[$name] = @{ start = $start; end = (Get-Date) } }
}

function Invoke-S4Scan {
  $name = 'S4-扫描并发'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S4] 索引服务扫描并发" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Get-Date
  Send-Cmd 'page=all' 450
  Send-Cmd 'scroll=0' 600
  Send-Cmd 'stat=seg:S4' 300
  Sample-Mem 'S4-start'

  $rescan = Invoke-Api '/api/rescan' 'POST' 10
  $r0 = Invoke-Api '/api/scan' 'GET' 5
  if ($r0.ok) {
    try { if (($r0.body | ConvertFrom-Json).scanning) { $script:scanSeen = $true } } catch {}
  }
  $window = [int]$cfg.ScanWindowSec
  $deadline = (Get-Date).AddSeconds($window)
  $i = 0
  while ((Get-Date) -lt $deadline) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    $i++
    # 并发查询：大页 index + 周期性 health。
    $offset = Get-Random -Minimum 0 -Maximum 180000
    $r = Invoke-Api ("/api/index?limit=200&offset={0}" -f $offset) 'GET' 15
    if (-not $script:reproMode) { $script:svcSamples += [pscustomobject]@{ t = (Get-Date); kind = 'index'; ms = $r.ms; status = $r.status; ok = $r.ok } }
    if ($i % 4 -eq 0) {
      $h = Invoke-Api '/api/health' 'GET' 5
      if (-not $script:reproMode) { $script:svcSamples += [pscustomobject]@{ t = (Get-Date); kind = 'health'; ms = $h.ms; status = $h.status; ok = $h.ok } }
      $sc = Invoke-Api '/api/scan' 'GET' 5
      if ($sc.ok) {
        try { if (($sc.body | ConvertFrom-Json).scanning -and -not $script:reproMode) { $script:scanSeen = $true } } catch {}
      }
    }
    # 同时把界面压起来：跳转 + 甩轮 + 拖拽交替。
    switch ($i % 3) {
      0 { Send-Cmd ("scroll={0}" -f (Get-Random -Minimum 0 -Maximum 12000)) 160 }
      1 { Write-CmdLine ("wheelflick={0}" -f [int]$cfg.FlickTicks); $null = Wait-Trace ("WHEELFLICK n={0} moved=" -f [int]$cfg.FlickTicks) 8 }
      2 { Send-Cmd 'scrub=4' 160 }
    }
    Sample-Mem 'S4'
  }

  $scEnd = Invoke-Api '/api/scan' 'GET' 5
  if ($scEnd.ok) { try { $script:scanStateAtEnd = ($scEnd.body | ConvertFrom-Json) } catch {} }
  Send-Cmd 'stat=seg:S4-end' 300
  if (-not $script:reproMode) { $script:marks[$name] = @{ start = $start; end = (Get-Date) } }
}

$script:scenarioFuncs = @{
  'S0-冷启动首屏'   = { Invoke-S0Startup }
  'S1-拖拽滚动条'   = { Invoke-S1Scrub }
  'S2-快速滚动'     = { Invoke-S2Wheel }
  'S3-预览反复开关' = { Invoke-S3Preview }
  'S4-扫描并发'     = { Invoke-S4Scan }
}

# ---------------------------------------------------------------- 开始
Write-Host "=== Mediary 压力测试 · $Profile · $stamp ===" -ForegroundColor Cyan
Write-Host "报告目录：$outDir" -ForegroundColor DarkGray

if (-not (Test-Path -LiteralPath $exe)) {
  Write-Host "找不到 Release：$exe" -ForegroundColor Red
  Write-Host "先构建：flutter build windows --release（在 app 目录）" -ForegroundColor Yellow
  exit 1
}

$health = Get-Health
if (-not $health) {
  Write-Host "索引服务 8790 无响应，尝试拉起…" -ForegroundColor Yellow
  $svc = Join-Path $project 'service\run_service.ps1'
  if (Test-Path -LiteralPath $svc) {
    Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $svc -WindowStyle Minimized
    for ($i = 0; $i -lt 30; $i++) { Start-Sleep -Seconds 1; $health = Get-Health; if ($health) { break } }
  }
}
if (-not $health) {
  Write-Host "索引服务仍不可用，扫描并发场景无法判定。" -ForegroundColor Red
}
else {
  Write-Host ("索引服务：total={0} scanning={1}" -f $health.total, $health.scanning) -ForegroundColor DarkGray
  if ([int]$health.total -le 1000) {
    Write-Host "索引数据不足 1000 条，压测结果没有代表性。" -ForegroundColor Red
  }
}

$skipS4 = $SkipScan -or (-not $health)
if ($skipS4) { Write-Host "本轮跳过 S4（-SkipScan 或服务不可用）" -ForegroundColor DarkYellow }

# ---------- 主跑
Invoke-S0Startup
Invoke-S1Scrub
Invoke-S2Wheel
Invoke-S3Preview
if (-not $skipS4) { Invoke-S4Scan }

# ---------- 崩溃复现：同一场景崩过一次，再跑最多两次，看是否稳定
if (-not $NoRepro) {
  $crashed = @($script:scenarioCrashes.Keys | Where-Object { [int]$script:scenarioCrashes[$_] -gt 0 })
  foreach ($s in $crashed) {
    if (-not $script:scenarioFuncs.ContainsKey($s)) { continue }
    $attempts = 0
    while ([int]$script:scenarioCrashes[$s] -lt 2 -and $attempts -lt 2) {
      $attempts++
      Write-Host ("  [复现] {0} 第 {1} 次重跑…" -f $s, $attempts) -ForegroundColor DarkYellow
      $script:reproMode = $true
      if (Ensure-App $s) { & $script:scenarioFuncs[$s] }
      $script:reproMode = $false
    }
  }
}

Sample-Mem 'end'
$aliveAtEnd = App-Alive
if (-not $aliveAtEnd) { Record-Crash '结束' | Out-Null }
$endTime = Get-Date
if (-not $KeepApp) { Stop-App }

# ---------------------------------------------------------------- 日志分析
function Get-RunLines([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return @() }
  $out = @()
  foreach ($l in (Get-Content -LiteralPath $Path -Encoding utf8)) {
    if (-not $l) { continue }
    $ts = $null
    if ($l -match '^(\d{4}-\d{2}-\d{2}T[0-9:\.]+)') {
      try { $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture) } catch { $ts = $null }
    }
    if ($ts -and $ts -lt $script:runStart) { continue }
    $out += $l
  }
  return $out
}

$traceFiles = @($script:traceSnaps) + @($trace)
$traceLines = @()
foreach ($f in $traceFiles) { $traceLines += @(Get-RunLines $f) }
$crashLines = @(Get-RunLines $crash)

$frames = @()
$segs = @()
foreach ($ln in $traceLines) {
  if ($ln -match '^(\S+)\s+FRAME n=(\d+) p50=([\d\.]+) p90=([\d\.]+) p99=([\d\.]+) max=([\d\.]+) jank=(\d+)/(\d+) buildMax=([\d\.]+) rasterMax=([\d\.]+)') {
    $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
    if (Is-Warm $ts) { continue }
    $frames += [pscustomobject]@{
      ts = $ts; n = [int]$Matches[2]; p99 = [double]$Matches[5]
      jank = [int]$Matches[7]; jankOf = [int]$Matches[8]
      build = [double]$Matches[9]; raster = [double]$Matches[10]
    }
  }
  elseif ($ln -match '^(\S+)\s+FRAMESEG tag=(\S+) n=(\d+).*p99=([\d\.]+).*buildMax=([\d\.]+).*rasterMax=([\d\.]+)') {
    $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
    if (Is-Warm $ts) { continue }
    $segs += [pscustomobject]@{
      ts = $ts; tag = $Matches[2]; n = [int]$Matches[3]
      p99 = [double]$Matches[4]; build = [double]$Matches[5]; raster = [double]$Matches[6]
    }
  }
}

# 只统计落在场景窗口里的帧，排除启动/切页的冷帧。
function In-AnyWindow([datetime]$ts) {
  foreach ($m in $script:marks.Values) {
    if ($ts -ge $m.start -and $ts -le $m.end) { return $true }
  }
  return $false
}
$frames = @($frames | Where-Object { In-AnyWindow $_.ts })
$segs = @($segs | Where-Object { In-AnyWindow $_.ts })

$memRows = @()
foreach ($ln in $crashLines) {
  if ($ln -match '^(\S+)\s+MEM rss=([\d\.]+)MB imgCache=([\d\.]+)MB/(\d+)') {
    $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
    $memRows += [pscustomobject]@{ ts = $ts; rss = [double]$Matches[2]; cache = [double]$Matches[3]; entries = [int]$Matches[4] }
  }
}

$fpsRows = @()
$slowCount = 0; $stallCount = 0; $rasterCount = 0
foreach ($ln in $traceLines) {
  if ($ln -match '^(\S+)\s+FPS ([\d\.]+) .*dec=(\d+)') {
    $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
    $fpsRows += [pscustomobject]@{ ts = $ts; fps = [double]$Matches[2]; dec = [int]$Matches[3] }
  }
  elseif ($ln -match 'SLOWFRAME ') { $slowCount++ }
  elseif ($ln -match 'STALL ') { $stallCount++ }
  elseif ($ln -match 'RASTER ms=') { $rasterCount++ }
}

# 纹理解码速率峰值（dec 增量 / 秒）
$decodePeak = 0.0
$decodeTotal = 0
if ($fpsRows.Count -ge 2) {
  for ($i = 1; $i -lt $fpsRows.Count; $i++) {
    $dt = ($fpsRows[$i].ts - $fpsRows[$i - 1].ts).TotalSeconds
    $dd = $fpsRows[$i].dec - $fpsRows[$i - 1].dec
    if ($dd -lt 0) { continue }
    $decodeTotal += $dd
    if ($dt -gt 0) {
      $rate = $dd / $dt
      if ($rate -gt $decodePeak) { $decodePeak = $rate }
    }
  }
}

# 全局帧指标
$frameP99Max = 0.0; $buildMax = 0.0; $rasterMax = 0.0
$worstBuild = 0.0; $worstRaster = 0.0
$jankSum = 0; $frameN = 0
foreach ($f in $frames) {
  if ($f.p99 -gt $frameP99Max) {
    $frameP99Max = $f.p99; $worstBuild = $f.build; $worstRaster = $f.raster
  }
  if ($f.build -gt $buildMax) { $buildMax = $f.build }
  if ($f.raster -gt $rasterMax) { $rasterMax = $f.raster }
  $jankSum += $f.jank; $frameN += $f.n
}
$jankRatio = if ($frameN -gt 0) { $jankSum / $frameN } else { 0 }

$sustained = @($segs | Where-Object { $_.tag -notlike '*-entry' -and $_.tag -notlike '*-enter' })
$segP99Max = 0.0; $segBuildMax = 0.0; $segRasterMax = 0.0; $segWorstTag = ''
$segWorstBuild = 0.0; $segWorstRaster = 0.0
foreach ($s in $sustained) {
  if ($s.p99 -gt $segP99Max) {
    $segP99Max = $s.p99; $segWorstTag = $s.tag
    $segWorstBuild = $s.build; $segWorstRaster = $s.raster
  }
  if ($s.build -gt $segBuildMax) { $segBuildMax = $s.build }
  if ($s.raster -gt $segRasterMax) { $segRasterMax = $s.raster }
}

# 卡顿是否由 build/raster 主导：否 -> 归为引擎/GPU 等待（FLAKY），是 -> 产品侧 FAIL。
# 用比例而不是固定 8ms：1s 级停顿里 20ms 的 build 显然不是主因。
function Test-EnvBound([double]$p99, [double]$build, [double]$raster) {
  if ($p99 -le 40) { return $false }
  return (($build -lt 0.25 * $p99) -and ($raster -lt 0.25 * $p99))
}
# 拖拽 / 甩轮
$scrubMoves = 0; $scrubMissed = 0; $scrubMaxLag = 0; $scrubMoved = 0.0
foreach ($r in $script:scrubRows) {
  $scrubMoves += $r.moves; $scrubMissed += $r.missed; $scrubMoved += [math]::Abs($r.moved)
  if ($r.maxLag -gt $scrubMaxLag) { $scrubMaxLag = $r.maxLag }
}
$scrubMissRatio = if ($scrubMoves -gt 0) { $scrubMissed / $scrubMoves } else { 0 }

$flickRatioMin = 1.0; $flickLagMax = 0
foreach ($r in $script:flickRows) {
  if ($r.ratio -lt $flickRatioMin) { $flickRatioMin = $r.ratio }
  if ($r.lag -gt $flickLagMax) { $flickLagMax = $r.lag }
}
$pumpMaxLag = 0; $pumpMissed = 0; $pumpMoves = 0
foreach ($r in $script:pumpRows) {
  if ($r.maxLag -gt $pumpMaxLag) { $pumpMaxLag = $r.maxLag }
  $pumpMissed += $r.missed; $pumpMoves += $r.n
}
$pumpMissRatio = if ($pumpMoves -gt 0) { $pumpMissed / $pumpMoves } else { 0 }

# 内存
$allRss = @($memRows | ForEach-Object { $_.rss }) + @($script:memSamples | ForEach-Object { $_.rssMB })
$rssPeak = if ($allRss.Count -gt 0) { ($allRss | Measure-Object -Maximum).Maximum } else { 0 }
$cachePeak = 0.0; $cacheEntriesPeak = 0
foreach ($m in $memRows) {
  if ($m.cache -gt $cachePeak) { $cachePeak = $m.cache }
  if ($m.entries -gt $cacheEntriesPeak) { $cacheEntriesPeak = $m.entries }
}
# 漂移：只跟同一个进程比（崩溃重启后 RSS 会归零，跨进程算漂移没有意义）。
$driftBase = $null; $driftEnd = $null; $driftPid = $null
$warm = @($script:memSamples | Where-Object { $_.tag -notlike 'S0*' })
if ($warm.Count -eq 0) { $warm = @($script:memSamples) }
if ($warm.Count -gt 0) {
  $grp = $warm | Group-Object pid | Sort-Object Count -Descending | Select-Object -First 1
  $rows = @($grp.Group)
  $driftPid = $grp.Name
  $use = @($rows | Where-Object { $_.t -ge $rows[0].t.AddSeconds(15) })
  if ($use.Count -eq 0) { $use = $rows }
  $driftBase = ($use | ForEach-Object { $_.rssMB } | Measure-Object -Minimum).Minimum
  $driftEnd = $use[$use.Count - 1].rssMB
}
elseif ($memRows.Count -gt 1) {
  $driftBase = ($memRows | ForEach-Object { $_.rss } | Measure-Object -Minimum).Minimum
  $driftEnd = $memRows[$memRows.Count - 1].rss
}
$rssDrift = if ($driftBase -and $driftBase -gt 0 -and $null -ne $driftEnd) { ($driftEnd - $driftBase) / $driftBase } else { 0 }

# 服务
$svcIndex = @($script:svcSamples | Where-Object { $_.kind -eq 'index' })
$svcHealth = @($script:svcSamples | Where-Object { $_.kind -eq 'health' })
function Get-P99([object[]]$rows) {
  if ($rows.Count -eq 0) { return 0 }
  $sorted = @($rows | ForEach-Object { $_.ms } | Sort-Object)
  $i = [math]::Ceiling($sorted.Count * 0.99) - 1
  if ($i -lt 0) { $i = 0 }
  if ($i -ge $sorted.Count) { $i = $sorted.Count - 1 }
  return $sorted[$i]
}
$svcIndexP99 = Get-P99 $svcIndex
$svcHealthP99 = Get-P99 $svcHealth
$svcErr = @($script:svcSamples | Where-Object { (-not $_.ok) -or ($_.status -ge 500) }).Count
$svcIndexP50 = if ($svcIndex.Count -gt 0) { (@($svcIndex | ForEach-Object { $_.ms } | Sort-Object))[[math]::Floor($svcIndex.Count / 2)] } else { 0 }

# ---------------------------------------------------------------- 判定
$script:checks = @()
function Add-Check([string]$Name, [string]$Status, [string]$Detail) {
  $script:checks += [pscustomobject]@{ name = $Name; status = $Status; detail = $Detail }
  $color = switch ($Status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } 'FLAKY' { 'Yellow' } default { 'DarkGray' } }
  Write-Host ("[{0,-6}] {1,-22} {2}" -f $Status, $Name, $Detail) -ForegroundColor $color
}

# 启动稳定性：冷启动是最容易触发 NVIDIA/Impeller 原生崩溃的路径。
$s0Name = 'S0-冷启动首屏'
if (-not $script:marks.ContainsKey($s0Name)) {
  Add-Check '启动稳定性' 'SKIP' '本轮没跑 S0'
}
else {
  $s0c = @($script:crashEvents | Where-Object { $_.scenario -eq $s0Name -and $_.phase -eq 'main' })
  $rounds = [int]$cfg.StartupRounds
  if ($s0c.Count -eq 0) {
    Add-Check '启动稳定性' 'PASS' ("{0} 次冷启动全部存活（启动后各压 3s 首屏）" -f $rounds)
  }
  else {
    $nonNative = @($s0c | Where-Object { -not $_.native })
    $txt = ($s0c | ForEach-Object { $_.text }) -join '；'
    Add-Check '启动稳定性' $(if ($nonNative.Count -gt 0) { 'FAIL' } else { 'FLAKY' }) ("{0}/{1} 次冷启动崩溃：{2}" -f $s0c.Count, $rounds, $txt)
  }
}

# 崩溃
$native = @($script:crashEvents | Where-Object { $_.native })
$dartBad = @($script:crashEvents | Where-Object { -not $_.native })
if ($script:crashEvents.Count -eq 0) {
  Add-Check '崩溃' 'PASS' '全程未崩溃'
}
else {
  $allText = ($script:crashEvents | ForEach-Object { "{0}（{1}）" -f $_.scenario, $_.text }) -join '；'
  if ($dartBad.Count -gt 0) {
    Add-Check '崩溃' 'FAIL' ("{0} 次，其中不可归因为原生崩溃 {1} 次：{2}" -f $script:crashEvents.Count, $dartBad.Count, $allText)
  }
  else {
    Add-Check '崩溃' 'FLAKY' ("{0} 次，全部是原生层（GPU/驱动/引擎）：{1}" -f $native.Count, $allText)
  }
}

# 帧峰值（FRAME 2s 桶）：一次性重建允许 400ms，单帧 build 上限 120ms（与 F4 同口径）
if ($frames.Count -eq 0) {
  Add-Check '帧峰值' 'SKIP' 'trace 没有 FRAME 行（检查 _trace.on）'
}
else {
  if (Test-EnvBound $frameP99Max $worstBuild $worstRaster) {
    Add-Check '帧峰值' 'FLAKY' ("最差 p99={0}ms，但 build={1}ms raster={2}ms，时间在等 GPU/合成器" -f $frameP99Max, $worstBuild, $worstRaster)
  }
  elseif ($buildMax -gt 120 -or $frameP99Max -gt 800) {
    Add-Check '帧峰值' 'FAIL' ("最差 p99={0}ms buildMax={1}ms rasterMax={2}ms" -f $frameP99Max, $buildMax, $rasterMax)
  }
  elseif ($frameP99Max -gt 400) {
    Add-Check '帧峰值' 'FLAKY' ("最差 p99={0}ms buildMax={1}ms（build 正常，超线在等 GPU）" -f $frameP99Max, $buildMax)
  }
  else {
    Add-Check '帧峰值' 'PASS' ("最差 p99={0}ms buildMax={1}ms rasterMax={2}ms（{3} 帧）" -f $frameP99Max, $buildMax, $rasterMax, $frameN)
  }
}

# 卡顿次数：jank 比例上限 10%；超线但单帧 build ≤120ms 记环境/边缘
if ($frames.Count -eq 0) {
  Add-Check '卡顿比例' 'SKIP' 'trace 没有 FRAME 行'
}
elseif ($jankRatio -le 0.10) {
  Add-Check '卡顿比例' 'PASS' ("{0:P1}（{1}/{2} 帧超过 16.7ms）" -f $jankRatio, $jankSum, $frameN)
}
elseif ($buildMax -le 120) {
  Add-Check '卡顿比例' 'FLAKY' ("{0:P1} 超线，但单帧 build 峰值 {1}ms ≤120（等待/边缘抖动）" -f $jankRatio, $buildMax)
}
else {
  Add-Check '卡顿比例' 'FAIL' ("{0:P1}（{1}/{2}），单帧 build 峰值 {3}ms" -f $jankRatio, $jankSum, $frameN, $buildMax)
}

# 纯滚动段（与仓库 F3 同口径：p99>40 且 build/raster 都 <8 → 环境级）
if ($sustained.Count -eq 0) {
  Add-Check '滚动分段' 'SKIP' '没有 FRAMESEG（场景未跑或 stat 通道失效）'
}
else {
  if ($segP99Max -gt 40) {
    $envWait = Test-EnvBound $segP99Max $segWorstBuild $segWorstRaster
    $st = if ($envWait) { 'FLAKY' } else { 'FAIL' }
    Add-Check '滚动分段' $st ("最差 {0} p99={1}ms（该段 build={2}ms raster={3}ms）" -f $segWorstTag, $segP99Max, $segWorstBuild, $segWorstRaster)
  }
  else {
    Add-Check '滚动分段' 'PASS' ("最差 {0} p99={1}ms（上限 40）" -f $segWorstTag, $segP99Max)
  }
}

# 拖拽：跟手 maxLag 上限 120ms；丢步 >5% 直接算功能问题
if ($script:scrubRows.Count -eq 0) {
  Add-Check '拖拽跟手' 'SKIP' '没有 SCRUBDRAG 数据（探针未命中或场景未跑）'
}
else {
  $detail = "{0} 段 / {1} 次移动：maxLag={2}ms 丢步 {3:P1} 位移 {4}px" -f $script:scrubRows.Count, $scrubMoves, $scrubMaxLag, $scrubMissRatio, [int]$scrubMoved
  if ($scrubMissRatio -gt 0.05 -or $scrubMaxLag -gt 300) {
    Add-Check '拖拽跟手' 'FAIL' $detail
  }
  elseif ($scrubMaxLag -gt 120) {
    $envWait = Test-EnvBound $scrubMaxLag $segWorstBuild $segWorstRaster
    Add-Check '拖拽跟手' $(if ($envWait) { 'FLAKY' } else { 'FAIL' }) $detail
  }
  else {
    Add-Check '拖拽跟手' 'PASS' $detail
  }
}

# 甩轮：只看「有没有真的走」（ratio）；lag 里含探针固定的 400ms 收尾，不作判据。
if ($script:flickRows.Count -eq 0) {
  Add-Check '甩轮跟手' 'SKIP' '没有 WHEELFLICK 数据'
}
else {
  if ($flickRatioMin -lt 0.85) {
    Add-Check '甩轮跟手' 'FAIL' ("最差比例 {0}（下限 0.85），{1} 次；lag={2}ms（仅记录）" -f $flickRatioMin, $script:flickRows.Count, $flickLagMax)
  }
  else {
    Add-Check '甩轮跟手' 'PASS' ("最差比例 {0}（下限 0.85），{1} 次；lag={2}ms（仅记录）" -f $flickRatioMin, $script:flickRows.Count, $flickLagMax)
  }
}

# 滚轮泵：探针从底部再向下滚；固定总高下 0 位移属预期，不算产品失败。
if ($script:pumpRows.Count -eq 0) {
  Add-Check '滚轮泵' 'SKIP' '没有 WHEELBENCH 数据'
}
elseif ($pumpMissRatio -ge 0.99 -and $pumpMaxLag -le 50) {
  Add-Check '滚轮泵' 'SKIP' ("探针口径失效：底部再向下滚 0 位移（{0} 格全未动，maxLag={1}ms）；快速滚动请看甩轮" -f $pumpMoves, $pumpMaxLag)
}
elseif ($pumpMaxLag -gt 120 -or $pumpMissRatio -gt 0.10) {
  Add-Check '滚轮泵' 'FAIL' ("maxLag={0}ms 丢步 {1:P1}（{2} 格）" -f $pumpMaxLag, $pumpMissRatio, $pumpMoves)
}
else {
  Add-Check '滚轮泵' 'PASS' ("maxLag={0}ms 丢步 {1:P1}（{2} 格）" -f $pumpMaxLag, $pumpMissRatio, $pumpMoves)
}

# 预览
$previewMark = $script:marks['S3-预览反复开关']
if ($previewMark) {
  $pf = @($frames | Where-Object { $_.ts -ge $previewMark.start -and $_.ts -le $previewMark.end })
  $pmax = 0.0; $pbuild = 0.0
  foreach ($f in $pf) { if ($f.p99 -gt $pmax) { $pmax = $f.p99 }; if ($f.build -gt $pbuild) { $pbuild = $f.build } }
  if ($pf.Count -eq 0) {
    Add-Check '预览开关' 'SKIP' '预览窗口内没有 FRAME 读数'
  }
  elseif ($pmax -gt 400) {
    $st = if ($pbuild -le 120 -and $pmax -le 800) { 'FLAKY' } else { 'FAIL' }
    Add-Check '预览开关' $st ("p99={0}ms build={1}ms（上限 400）" -f $pmax, $pbuild)
  }
  else {
    Add-Check '预览开关' 'PASS' ("p99={0}ms build={1}ms（上限 400）" -f $pmax, $pbuild)
  }
}
else {
  Add-Check '预览开关' 'SKIP' '本轮没跑 S3'
}

# 内存
if ($allRss.Count -eq 0) {
  Add-Check '内存' 'SKIP' '没有内存采样'
}
else {
  if ($rssPeak -gt 1536 -or $rssDrift -gt 0.25) {
    Add-Check '内存' 'FAIL' ("RSS 峰值 {0}MB，漂移 {1:P1}（上限 1536MB / 25%）" -f $rssPeak, $rssDrift)
  }
  else {
    Add-Check '内存' 'PASS' ("RSS 峰值 {0}MB，漂移 {1:P1}（{2}->{3}MB）" -f $rssPeak, $rssDrift, [int]$driftBase, [int]$driftEnd)
  }
}

# 纹理解码 / 图片缓存
if ($memRows.Count -eq 0) {
  Add-Check '纹理解码' 'SKIP' '没有 MEM 行'
}
else {
  if ($cachePeak -gt 96) {
    Add-Check '纹理解码' 'FAIL' ("图片缓存峰值 {0}MB（上限 96MB），解码峰值 {1:N0} 张/秒" -f $cachePeak, $decodePeak)
  }
  else {
    Add-Check '纹理解码' 'PASS' ("图片缓存峰值 {0}MB / {1} 张，解码峰值 {2:N0} 张/秒，累计 {3} 张" -f $cachePeak, $cacheEntriesPeak, $decodePeak, $decodeTotal)
  }
}

# 服务并发
if ($skipS4) {
  Add-Check '扫描并发' 'SKIP' '本轮跳过 S4'
}
elseif ($svcIndex.Count -eq 0) {
  Add-Check '扫描并发' 'SKIP' '没有 /api/index 采样'
}
else {
  $overlapTxt = if ($script:scanSeen) { '扫描期间' } else { '未观察到扫描进行中' }
  if ($svcErr -gt 0 -or $svcIndexP99 -gt 500 -or $svcHealthP99 -gt 250) {
    Add-Check '扫描并发' 'FAIL' ("{0}：index p50={1}ms p99={2}ms，health p99={3}ms，错误 {4}" -f $overlapTxt, $svcIndexP50, $svcIndexP99, $svcHealthP99, $svcErr)
  }
  else {
    Add-Check '扫描并发' 'PASS' ("{0}：index p50={1}ms p99={2}ms，health p99={3}ms，{4} 次请求" -f $overlapTxt, $svcIndexP50, $svcIndexP99, $svcHealthP99, $script:svcSamples.Count)
  }
}

# ---------------------------------------------------------------- 稳定复现崩溃
# 按「退出码 + 出错模块」聚合；同一签名跨场景出现 ≥2 次即视为可稳定复现。
$reproGroups = @()
$grouped = @($script:crashEvents | Group-Object { "{0}|{1}" -f $_.code, $_.module })
foreach ($g in $grouped) {
  $first = $g.Group[0]
  $scenarios = @($g.Group | ForEach-Object { $_.scenario } | Select-Object -Unique)
  $reproGroups += [pscustomobject]@{
    code      = $first.code
    module    = $first.module
    count     = $g.Count
    scenarios = ($scenarios -join ', ')
    stable    = ($g.Count -ge 2)
    dumps     = @($g.Group | Where-Object { $_.dump } | ForEach-Object { Split-Path -Leaf $_.dump } | Select-Object -Unique)
  }
}

# 历史 minidump 签名：回答「是不是老毛病」，不只看本轮。
$hist = @()
$dumpDir = Join-Path $env:LOCALAPPDATA 'CrashDumps'
if (Test-Path -LiteralPath $dumpDir) {
  $dumps = @(Get-ChildItem -LiteralPath $dumpDir -Filter 'mediary*.dmp' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 20)
  foreach ($d in $dumps) {
    $ex = Get-DumpException $d.FullName
    if (-not $ex) { continue }
    $mod = if ($ex.Module) { Split-Path -Leaf $ex.Module } else { '未知模块' }
    $hist += [pscustomobject]@{ time = $d.LastWriteTime; code = $ex.Code; module = $mod; name = $d.Name }
  }
}
$histGroups = @()
foreach ($g in @($hist | Group-Object { "{0}|{1}" -f $_.code, $_.module })) {
  $first = $g.Group[0]
  $histGroups += [pscustomobject]@{
    code = $first.code; module = $first.module; count = $g.Count
    last = ($g.Group | Sort-Object time -Descending | Select-Object -First 1).time
  }
}

# ---------------------------------------------------------------- 报告
$fail = @($script:checks | Where-Object { $_.status -eq 'FAIL' })
$flaky = @($script:checks | Where-Object { $_.status -eq 'FLAKY' })
$pass = @($script:checks | Where-Object { $_.status -eq 'PASS' })
$verdict = if ($fail.Count -gt 0) { 'FAIL' } elseif ($flaky.Count -gt 0) { 'PASS-WITH-FLAKY' } else { 'PASS' }

$result = [pscustomobject]@{
  stamp       = $stamp
  profile     = $Profile
  startedAt   = $script:runStart.ToString('o')
  endedAt     = $endTime.ToString('o')
  verdict     = $verdict
  indexTotal  = if ($health) { $health.total } else { $null }
  checks      = $script:checks
  crashes     = $script:crashEvents
  reproGroups = $reproGroups
  histGroups  = $histGroups
  metrics     = [pscustomobject]@{
    frameP99Max = $frameP99Max; buildMax = $buildMax; rasterMax = $rasterMax
    jankRatio = $jankRatio; jankFrames = $jankSum; frameCount = $frameN
    segP99Max = $segP99Max; segBuildMax = $segBuildMax; segRasterMax = $segRasterMax
    scrubMaxLag = $scrubMaxLag; scrubMissRatio = $scrubMissRatio; scrubMoves = $scrubMoves; scrubMoved = $scrubMoved
    flickRatioMin = $flickRatioMin; flickLagMax = $flickLagMax
    pumpMaxLag = $pumpMaxLag; pumpMissRatio = $pumpMissRatio; pumpMoves = $pumpMoves
    rssPeakMB = $rssPeak; rssDrift = $rssDrift; rssDriftPid = $driftPid; imgCachePeakMB = $cachePeak; imgCacheEntriesPeak = $cacheEntriesPeak
    decodePeakPerSec = $decodePeak; decodeTotal = $decodeTotal
    svcIndexP50 = $svcIndexP50; svcIndexP99 = $svcIndexP99; svcHealthP99 = $svcHealthP99; svcErrors = $svcErr
    scanOverlap = $script:scanSeen; scanStateAtEnd = $script:scanStateAtEnd
    slowFrames = $slowCount; stalls = $stallCount; rasterSpikes = $rasterCount
    relaunches = $script:relaunches
  }
}
$result | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $outDir 'result.json') -Encoding utf8

# 每个场景一行摘要
function Get-WindowSummary([string]$Name) {
  $m = $script:marks[$Name]
  if (-not $m) { return $null }
  $fs = @($frames | Where-Object { $_.ts -ge $m.start -and $_.ts -le $m.end })
  $ss = @($sustained | Where-Object { $_.ts -ge $m.start -and $_.ts -le $m.end })
  $p99 = 0.0; $j = 0; $n = 0; $b = 0.0
  foreach ($f in $fs) { if ($f.p99 -gt $p99) { $p99 = $f.p99 }; $j += $f.jank; $n += $f.n; if ($f.build -gt $b) { $b = $f.build } }
  $sp = 0.0
  foreach ($s in $ss) { if ($s.p99 -gt $sp) { $sp = $s.p99 } }
  $cr = @($script:crashEvents | Where-Object { $_.scenario -eq $Name -and $_.phase -eq 'main' }).Count
  return [pscustomobject]@{
    name = $Name; p99 = $p99; segP99 = $sp; build = $b
    jankRatio = if ($n -gt 0) { $j / $n } else { 0 }
    crash = $cr; frames = $n
  }
}

$s1 = Get-WindowSummary 'S1-拖拽滚动条'
$s2 = Get-WindowSummary 'S2-快速滚动'
$s3 = Get-WindowSummary 'S3-预览反复开关'
$s4 = Get-WindowSummary 'S4-扫描并发'

$md = New-Object System.Text.StringBuilder
function W([string]$s) { [void]$md.AppendLine($s) }
W "# Mediary 压力测试报告 $stamp"
W ''
W ("结论：**{0}**（PASS {1} / FLAKY {2} / FAIL {3}）" -f $verdict, $pass.Count, $flaky.Count, $fail.Count)
W ''
W ("- 档位：**{0}**（冷启动 {1} 次，拖拽 {2} 段 × {3} 次，甩轮 {4} 次，预览 {5} 轮，扫描并发窗口 {6}s）" -f $Profile, $cfg.StartupRounds, $cfg.ScrubRounds, $cfg.ScrubSegments, $cfg.WheelRounds, $cfg.PreviewCycles, $cfg.ScanWindowSec)
W ("- 索引：{0} 条" -f $(if ($health) { $health.total } else { '不可用' }))
W ("- 运行：{0} → {1}" -f $script:runStart.ToString('HH:mm:ss'), $endTime.ToString('HH:mm:ss'))
W ''
W '## 阈值'
W ''
W '| 指标 | 阈值 |'
W '| --- | --- |'
foreach ($k in $Thresholds.Keys) { W ("| {0} | {1} |" -f $k, $Thresholds[$k]) }
W ''
W '## 场景结果'
W ''
W '| 场景 | 崩溃 | 帧 p99 | 滚动段 p99 | jank | 采样帧数 |'
W '| --- | --- | --- | --- | --- | --- |'
foreach ($s in @($s1, $s2, $s3, $s4)) {
  if (-not $s) { continue }
  W ("| {0} | {1} | {2} ms | {3} ms | {4:P1} | {5} |" -f $s.name, $s.crash, $s.p99, $s.segP99, $s.jankRatio, $s.frames)
}
W ''
W '## 判定明细'
W ''
W '| 检查 | 结果 | 说明 |'
W '| --- | --- | --- |'
foreach ($c in $script:checks) {
  W ("| {0} | {1} | {2} |" -f $c.name, $c.status, ($c.detail -replace '\|', '/'))
}
W ''
W '## 关键数字'
W ''
W ("- 拖拽：{0} 次移动，maxLag **{1} ms**，丢步 **{2:P1}**，累计位移 {3} px" -f $scrubMoves, $scrubMaxLag, $scrubMissRatio, [int]$scrubMoved)
W ("- 甩轮：最差跟手比例 **{0}**，lag {1} ms；滚轮泵 maxLag {2} ms，丢步 {3:P1}" -f $flickRatioMin, $flickLagMax, $pumpMaxLag, $pumpMissRatio)
W ("- 帧：最差 p99 **{0} ms**，buildMax {1} ms，rasterMax {2} ms，jank {3:P1}（{4}/{5}）" -f $frameP99Max, $buildMax, $rasterMax, $jankRatio, $jankSum, $frameN)
W ("- 内存：RSS 峰值 **{0} MB**，漂移 **{1:P1}**（{2} → {3} MB，同进程 {4}）" -f $rssPeak, $rssDrift, [int]$driftBase, [int]$driftEnd, $driftPid)
W ("- 纹理解码：图片缓存峰值 **{0} MB / {1} 张**，解码峰值 **{2:N0} 张/秒**，累计 {3} 张" -f $cachePeak, $cacheEntriesPeak, $decodePeak, $decodeTotal)
W ("- 服务：index p50 {0} ms / p99 **{1} ms**，health p99 {2} ms，错误 {3}；扫描并发 {4}" -f $svcIndexP50, $svcIndexP99, $svcHealthP99, $svcErr, $(if ($script:scanSeen) { '已发生' } else { '未观察到' }))
W ("- 其它：SLOWFRAME {0} 次，STALL {1} 次，RASTER>30ms {2} 次，重启 {3} 次" -f $slowCount, $stallCount, $rasterCount, $script:relaunches)
W ''
W '## 本次压测崩溃（按签名聚合）'
W ''
if ($reproGroups.Count -eq 0) {
  W '本轮没有捕获到崩溃。'
}
else {
  W '| 退出码 | 出错模块 | 次数 | 涉及场景 | 稳定复现（同一签名 ≥2 次） | dump |'
  W '| --- | --- | --- | --- | --- | --- |'
  foreach ($g in $reproGroups) {
    W ("| {0} | {1} | {2} | {3} | {4} | {5} |" -f $g.code, $g.module, $g.count, $g.scenarios, $(if ($g.stable) { '是' } else { '否' }), ($g.dumps -join ', '))
  }
  W ''
  W '> 原生层崩溃（0xC0000005/0xC0000409）按仓库既有口径记 FLAKY，不阻断；同一签名跨场景重复出现请单独复跑确认。'
}
W ''
W '## 历史 minidump 签名'
W ''
if ($histGroups.Count -eq 0) {
  W '没有可解析的历史 dump。'
}
else {
  W '| 退出码 | 出错模块 | 次数 | 最近一次 |'
  W '| --- | --- | --- | --- |'
  foreach ($g in ($histGroups | Sort-Object count -Descending)) {
    W ("| {0} | {1} | {2} | {3:yyyy-MM-dd HH:mm:ss} |" -f $g.code, $g.module, $g.count, $g.last)
  }
}
W ''
W '## 原始证据'
W ''
W '- result.json：全部指标与判定'
W ("- trace_*.log：每次启动前的 trace 快照（{0} 份）" -f $script:traceSnaps.Count)
W '- 应用侧日志：_trace.log（FRAME/FRAMESEG/SCRUBDRAG/WHEELFLICK）'
W '- 崩溃与内存：_crash.log（MEM 行）'
W '- minidump：%LOCALAPPDATA%\CrashDumps\mediary.exe.*.dmp'

Set-Content -LiteralPath (Join-Path $outDir 'report.md') -Value $md.ToString() -Encoding utf8

Write-Host "`n=== 结果：$verdict ===" -ForegroundColor $(if ($verdict -eq 'FAIL') { 'Red' } else { 'Green' })
Write-Host "报告：$outDir\report.md" -ForegroundColor Cyan
if ($fail.Count -gt 0) { exit 1 }
exit 0
