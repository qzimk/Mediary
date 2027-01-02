# Mediary 全量回归 runner
#
#   用法：pwsh -File test\run_all.ps1 [-SkipBuild] [-Only <场景名通配>] [-KeepApp]
#
# 做的事：
#   1. flutter analyze（只把 error 当失败）
#   2. flutter test（有 test 目录就跑）
#   3. build windows --release
#   4. 启动 Release 版，按场景表逐条驱动界面（文件命令通道）+ 自截图
#   5. 读 _trace.log 的新增段做断言（无 CMD unknown / 无 SHOT fail / 无重启 / p99 达标）
#   6. 写 test\reports\<时间戳>\report.md + result.json，失败退出码 1
#
# 说明：判定只有 PASS / FAIL 两态。
#   · 截图/崩溃/重试一律 FAIL：进程消失、原生崩溃、画面冻结、截图拿不到，都算
#     没有证据或产品问题，不再记 FLAKY"环境级放行"。
#   · 指标超阈值就 FAIL：不再按 build/raster 占比或"冷启一条尖峰"降级。
#   · -RequireAll（门禁专用）：SKIP 也判 FAIL，避免"少跑一项就绿"。

param(
  [switch]$SkipBuild,
  [string]$Only = '',
  [switch]$KeepApp,
  [switch]$RequireAll,
  # 2027-01-02: explicit flutter path wins over env/config/PATH.
  [string]$FlutterExe
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$project = Split-Path -Parent $PSScriptRoot
$app = Join-Path $project 'app'
$rel = Join-Path $app 'build\windows\x64\runner\Release'
$exe = Join-Path $rel 'mediary.exe'
# 选 Flutter SDK：优先带真实版本号的；本机 \flutter\flutter 是一个 version=0.0.0-unknown
# 的克隆目录，拿它当 FLUTTER_ROOT 会让 pub 求解直接拒绝 flutter sdk 依赖。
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
# 2027-01-02: candidates now come from parameter, MEDIARY_FLUTTER,
# mediary.local.json, then PATH (see Resolve-MediaryTool order); the version
# check below is kept: an SDK reporting 0.0.0-unknown must not become
# FLUTTER_ROOT, so candidates are still screened before one is accepted.
function Get-FlutterSdk([string]$hint) {
  $cands = @()
  if ($hint) { $cands += $hint }
  if ($env:MEDIARY_FLUTTER) { $cands += $env:MEDIARY_FLUTTER }
  $cfg = Get-MediaryLocalConfig $project
  if ($cfg -and $cfg.flutter) { $cands += [string]$cfg.flutter }
  $onPath = Get-Command flutter -ErrorAction SilentlyContinue
  if ($onPath) { $cands += $onPath.Source }
  $firstExisting = $null
  foreach ($c in $cands) {
    if (-not (Test-Path -LiteralPath $c)) { continue }
    if (-not $firstExisting) { $firstExisting = $c }
    $root = Split-Path -Parent (Split-Path -Parent $c)
    $ver = Join-Path $root 'bin\cache\flutter.version.json'
    if ((Test-Path -LiteralPath $ver) -and ((Get-Content -LiteralPath $ver -Raw) -notmatch '0\.0\.0-unknown')) { return $c }
  }
  return $firstExisting
}

$flutter = Get-FlutterSdk $FlutterExe
if (-not $flutter) { throw 'flutter not found. Pass -FlutterExe <path>, set MEDIARY_FLUTTER, or copy mediary.local.example.json to mediary.local.json and fill in flutter.' }
$env:FLUTTER_ROOT = Split-Path -Parent (Split-Path -Parent $flutter)
$trace = Join-Path $project '_trace.log'
$crash = Join-Path $project '_crash.log'

# 单飞锁：同一时刻只允许一个 gate / stress / run_all 在跑（见 test\runlock.ps1）。
. (Join-Path $PSScriptRoot 'runlock.ps1')
Enter-RunLock -Script 'run_all'
Write-RunHeaderConsole

# 自动化姿态：窗口可见但不抢前台（runner 读 MEDIARY_NOACTIVATE 用
# SW_SHOWNOACTIVATE）。回归里每一次拉起都走这条，用户的前台不被顶掉。
$env:MEDIARY_NOACTIVATE = '1'

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:runStart = Get-Date
$outDir = Join-Path $PSScriptRoot "reports\$stamp"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$script:results = [System.Collections.Generic.List[object]]::new()
$script:marks = [System.Collections.Generic.List[object]]::new()
# 场景名 → 调用参数：F4 越线复跑时要按原样再跑一遍同一个场景（见 Invoke-F4Retry）。
$script:sceneParams = @{}
# 复跑那一轮写进报告时给场景名加的后缀，避免同名两行分不清。
$script:sceneSuffix = ''
$script:restarts = [System.Collections.Generic.List[object]]::new()
$script:frameDetail = @()
# 本轮所有「偶发」项：只出现在报告顶部的独立段落里，不进 PASS 计数。
$script:flaky = [System.Collections.Generic.List[object]]::new()
$script:appPid = 0
$script:appProc = $null
$script:shotSeq = 0
$script:videoWarmWaits = 0
$script:relaunches = 0
$script:traceSnaps = [System.Collections.Generic.List[object]]::new()
# 这台机器的 GPU 驱动除了偶发崩进程（R1），还会偶发「渲染停摆」：进程活着、命令还在处理，
# 但再不出帧，截图通道一直回同一帧。连续三次同一个 hash 就认定停摆 → 重启 + 记环境级。
$script:lastShotHash = ''
$script:sameHashStreak = 0
$script:frozenSeen = $false
# 每个实例的启动时刻：冷启动（着色器编译 + 图片缓存空）第一帧实测 0.9–2.4s，
# 那属于「进程刚起来」，不属于「进页构建」，判 F4 时必须把这段热身剔掉。
$script:instanceStarts = @()
$script:sawStartupDeath = $false
$script:appStartTime = $null
$script:crashDumps = [System.Collections.Generic.List[string]]::new()

function Add-Result {
  param([string]$Name, [string]$Status, [string]$Detail = '', [int]$Retries = 0)
  $script:results.Add([pscustomobject]@{
      name    = $Name
      status  = $Status
      detail  = $Detail
      retries = $Retries
    })
  $color = switch ($Status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } '偶发' { 'Yellow' } 'SKIP' { 'DarkGray' } default { 'DarkGray' } }
  Write-Host ("[{0,-6}] {1,-34} {2}" -f $Status, $Name, $Detail) -ForegroundColor $color
}

# ---------------------------------------------------------------- 偶发（FLAKY）档
#
# 用户裁定（2026-12-21）：单测与回归断言**首次失败后立即重试，最多 3 次**；任一次
# 通过就记「偶发」，并在报告顶部单独成段，写明用例名、重试次数、首次失败原因。
#
# 不套这一档的东西（照旧判红，一处不放宽）：
#   · 性能预算：F3 / F3b / F4 / F6、RSS 与内存漂移、压测的每一个场景；
#   · 崩溃与冻结：R1-原生崩溃、L2-无重启、X-异常@场景、画面冻结；
#   · 对同一条日志做的确定性判定（L1/L3/L4/L4b/P1/P2/F1-无未捕获异常）——
#     重试只会读出同一个结果，给它挂「偶发」等于自欺；
#   · analyze / build（编译与产物，出错就是出错）。
# 阈值与断言内容一律不动：这层只决定「第一次红了要不要再看两次」。
$flakyHistory = Join-Path $PSScriptRoot 'reports\flaky-history.jsonl'

function Get-FlakyStreak {
  param([string]$Case)
  # 连续第几轮命中同一个偶发用例：从历史往回数，断一轮就停（含本轮）。
  $streak = 1
  if (-not (Test-Path -LiteralPath $flakyHistory)) { return $streak }
  $rows = @(Get-Content -LiteralPath $flakyHistory -Encoding UTF8 -ErrorAction SilentlyContinue |
    Where-Object { $_.Trim().Length -gt 0 })
  for ($i = $rows.Count - 1; $i -ge 0; $i--) {
    try { $o = $rows[$i] | ConvertFrom-Json } catch { break }
    if (@($o.items) -contains $Case) { $streak++ } else { break }
  }
  return $streak
}

function Add-FlakyRecord {
  param([string]$Case, [int]$Retries, [string]$FirstReason)
  $streak = Get-FlakyStreak -Case $Case
  $script:flaky.Add([pscustomobject]@{
      name    = $Case
      retries = $Retries
      first   = $FirstReason
      streak  = $streak
    })
  Write-Host ("[偶发] {0}：首次失败（{1}），重试 {2} 次后通过；连续 {3} 轮命中" -f `
      $Case, $FirstReason, $Retries, $streak) -ForegroundColor Yellow
}

# 从 `flutter test` 的输出里挑出「哪几条用例红了、为什么」。
#
# 失败用例在输出里长这样（[E] 是测试器给的失败标记，后面跟一段原因）：
#   00:20 +4 -1: C:/…/app/test/task_priority_test.dart: 交互期 visible / bulk 不得新开 [E]
#     Expected: <[]>
#       Actual: <['visible']>
# 末尾还会再列一遍 `Failing tests:` 清单（没有原因）。两处都收，按用例名去重。
function Get-FailingTestCases {
  param([object[]]$Output)
  $lines = @($Output | ForEach-Object { [string]$_ })
  $cases = @()
  # 只认两种来源：① 带 [E] 的失败行（后面跟原因块）；② 末尾 `Failing tests:` 清单。
  # 不能拿「所有含 _test.dart 的行」当失败用例——flutter test 会把**正在跑**的用例
  # 也用同一种格式打出来，那样每次失败都会把整套用例当成失败，重试等于重跑全量。
  $tailFrom = -1
  for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^\s*Failing tests:\s*$') { $tailFrom = $i; break }
  }
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $ln = $lines[$i]
    if ($ln -notmatch '(\S+_test\.dart):\s*(.+?)\s*\[E\]\s*$') { continue }
    $file = $Matches[1]
    $case = $Matches[2].Trim()
    if ($case.Length -eq 0) { continue }
    if (@($cases | Where-Object { $_.name -eq $case }).Count -gt 0) { continue }
    $bits = @()
    for ($j = $i + 1; $j -lt $lines.Count -and $j -le $i + 20; $j++) {
      $s = $lines[$j]
      if ($s -match '^\d\d:\d\d \+') { break }
      if ($s -match '^\s*(Expected:|Actual:|Which:|[A-Za-z]*Exception|\S*Error)') {
        $bits += $s.Trim()
        if ($bits.Count -ge 2) { break }
      }
    }
    $reason = if ($bits.Count -gt 0) { $bits -join '；' } else { '见本轮 flutter test 输出' }
    $cases += [pscustomobject]@{ file = $file; name = $case; reason = $reason }
  }
  if ($tailFrom -ge 0) {
    for ($i = $tailFrom + 1; $i -lt $lines.Count; $i++) {
      if ($lines[$i] -notmatch '^\s+(\S+_test\.dart):\s*(.+?)\s*$') { continue }
      $file = $Matches[1]
      $case = $Matches[2].Trim()
      if ($case.Length -eq 0) { continue }
      if (@($cases | Where-Object { $_.name -eq $case }).Count -gt 0) { continue }
      $cases += [pscustomobject]@{ file = $file; name = $case; reason = '见本轮 flutter test 输出' }
    }
  }
  return $cases
}

function Stop-App {
  Get-Process mediary -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep -Milliseconds 700
  $script:appPid = 0
}

function Start-App {
  if (-not (Test-Path -LiteralPath $exe)) { throw "找不到 $exe，先构建" }
  Stop-App
  # 应用每次启动都会把 _trace.log 截断重写。重启过的轮次里，滚动阶段的 FRAMESEG 会被后来的
  # 启动冲掉，F3 于是误报「没有分段标记」。启动前先把上一实例的日志留一份快照。
  if (Test-Path -LiteralPath $trace) {
    $snap = Join-Path $outDir ("trace_{0}.log" -f ($script:traceSnaps.Count + 1))
    Copy-Item -LiteralPath $trace -Destination $snap -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $snap) { $script:traceSnaps.Add($snap) }
  }
  Remove-Item -LiteralPath (Join-Path $rel '_cmd.req') -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath (Join-Path $rel '_shot.req') -ErrorAction SilentlyContinue
  # trace 开关：每次 build 都会清掉，必须重建
  Set-Content -LiteralPath (Join-Path $rel '_trace.on') -Value '' -NoNewline
  $script:appStartTime = Get-Date
  $script:instanceStarts += $script:appStartTime
  $p = Start-Process -FilePath $exe -WorkingDirectory $rel -PassThru `
    -RedirectStandardError (Join-Path $env:TEMP 'mediary_regression_err.txt')
  $script:appProc = $p
  $script:appPid = $p.Id
  Start-Sleep -Seconds 9
}

# 进程已经没了的时候，尽量把退出码读出来，用来区分「我们的 Dart 崩了」还是
# 「GPU 驱动/引擎在原生层崩了」——两者的处置完全不同（前者要改代码，后者只能记环境）。
# Start-Process 的 Process 句柄在进程退出后经常读不到 ExitCode（"没有关联的进程"），
# 这时改用「本次启动之后是否新落了一份 WER dump」来佐证——那是硬证据，不是猜。
function Get-NewCrashDump {
  $dir = Join-Path $env:LOCALAPPDATA 'CrashDumps'
  if (-not (Test-Path -LiteralPath $dir)) { return $null }
  $since = if ($script:appStartTime) { $script:appStartTime } else { (Get-Date).AddMinutes(-3) }
  Get-ChildItem -LiteralPath $dir -Filter 'mediary.exe.*.dmp' -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -ge $since.AddSeconds(-5) } |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1
}

# 事件日志兜底：WER 有时既不落 dump 也不给退出码，只有一条 Application Error。
function Get-RecentCrashEvent {
  $since = if ($script:appStartTime) { $script:appStartTime.AddSeconds(-10) } else { (Get-Date).AddMinutes(-3) }
  try {
    $evts = Get-WinEvent -FilterHashtable @{
      LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $since
    } -MaxEvents 20 -ErrorAction Stop
  }
  catch { return $null }
  foreach ($e in $evts) {
    if ($e.Message -notmatch 'mediary\.exe') { continue }
    if ($e.Message -match '(?i)c0000005') { return '0xC0000005（GPU/驱动访问违例，事件日志）' }
    if ($e.Message -match '(?i)c0000409') { return '0xC0000409（栈保护/快速失败，事件日志）' }
  }
  return $null
}

function Get-DeathInfo {
  $code = $null
  try {
    $proc = $script:appProc
    if ($proc) { $code = $proc.ExitCode }
  }
  catch { $code = $null }
  if ($null -eq $code) {
    # WER 写 dump 是异步的：进程刚没的那一刻目录里往往还没有文件。等一小会儿
    # 再判，别把「GPU 崩了」误记成「我们的 Dart 崩了」——后者会挡住提交，前者
    # 只该记环境级。这两类混一起，门禁就成了掷骰子。
    $dump = Get-NewCrashDump
    for ($i = 0; $i -lt 5 -and -not $dump; $i++) {
      Start-Sleep -Milliseconds 500
      $dump = Get-NewCrashDump
    }
    if ($dump) {
      $script:crashDumps.Add($dump.FullName)
      return ("原生崩溃（无退出码，新 dump {0}）" -f $dump.Name)
    }
    $ev = Get-RecentCrashEvent
    if ($ev) { return ("原生崩溃 {0}" -f $ev) }
    return '进程退出（读不到退出码）'
  }
  # ExitCode 是 Int32，0xC0000005 这类值在 PS 里是负数；先扩成 Int64 再取低 32 位，
  # 否则 [uint32] 会抛 "Cannot convert value -1073741819"。
  $u = [uint32](([int64]$code) -band 0xFFFFFFFFL)
  # 不能直接 switch 十六进制字面量：0xC0000005 在 PS 里是 Int32 负数（-1073741819），
  # 与 uint32 比较永远不相等。统一转成 8 位十六进制字符串再比。
  $hex = '0x{0:X8}' -f $u
  if ($hex -eq '0xC0000005') { return '原生崩溃 0xC0000005（GPU/驱动访问违例）' }
  if ($hex -eq '0xC0000409') { return '原生崩溃 0xC0000409（栈保护/快速失败）' }
  if ($hex -eq '0xC000001D') { return '原生崩溃 0xC000001D（非法指令）' }
  return "进程退出 code=$hex"
}

function App-Alive {
  if ($script:appPid -eq 0) { return $false }
  return [bool](Get-Process -Id $script:appPid -ErrorAction SilentlyContinue)
}

function Send-Cmd {
  param([string]$Line)
  Set-Content -LiteralPath (Join-Path $rel '_cmd.req') -Value $Line -Encoding utf8
  Start-Sleep -Milliseconds 1400
}

# 视频预热有明确的 VWARM begin/end。截图在按快门前等它结束，而不是等截图
# 超时后再把失败豁免掉：后者会掩盖真正的出图故障，前者只是不在初始化时拍照。
function Wait-VideoWarmup {
  $waited = $false
  for ($i = 0; $i -lt 32; $i++) {
    if (-not (App-Alive)) { return }
    $txt = if (Test-Path -LiteralPath $trace) {
      Get-Content -LiteralPath $trace -Raw -Encoding utf8
    } else { '' }
    $begins = [regex]::Matches($txt, '(?m)^\S+\s+VWARM begin\b').Count
    $ends = [regex]::Matches($txt, '(?m)^\S+\s+VWARM end\b').Count
    if ($begins -le $ends) {
      if ($waited) { $script:videoWarmWaits++ }
      return
    }
    $waited = $true
    Start-Sleep -Milliseconds 250
  }
  # 等不到 end 不在这里放行：继续走原来的截图与超时判定。
  if ($waited) { $script:videoWarmWaits++ }
}

# 退回项目根的一张图，成功返回路径，失败返回 $null
function Request-Shot {
  param([int]$TimeoutSec = 10)
  Wait-VideoWarmup
  $name = "_reg_{0}.png" -f (++$script:shotSeq)
  $path = Join-Path $project $name
  Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath (Join-Path $rel '_shot.req') -ErrorAction SilentlyContinue
  Set-Content -LiteralPath (Join-Path $rel '_shot.req') -Value $name -Encoding utf8
  for ($i = 0; $i -lt $TimeoutSec; $i++) {
    Start-Sleep -Seconds 1
    if (Test-Path -LiteralPath $path) {
      for ($w = 0; $w -lt 10; $w++) {
        if ((Get-Item -LiteralPath $path).Length -gt 0) { break }
        Start-Sleep -Milliseconds 300
      }
      return $path
    }
    if (-not (App-Alive)) { return $null }
  }
  return $null
}

function Invoke-Scenario {
  param(
    [string]$Name,
    [string[]]$Cmds = @(),
    [string[]]$Cmds2 = @(),
    [int]$Settle = 3,
    [string]$Shot = 'yes',
    [int]$Wait = 3,
    [int]$MinBytes = 15000
  )
  if ($Only -and $Name -notlike $Only) { return }
  # 记下这次的调用参数：F4 越线复跑要按原样重放这个场景。
  if (-not $script:sceneParams.ContainsKey($Name)) {
    $script:sceneParams[$Name] = [pscustomobject]@{
      cmds = $Cmds; cmds2 = $Cmds2; settle = $Settle; shot = $Shot
      wait = $Wait; minBytes = $MinBytes
    }
  }
  $label = $Name + $script:sceneSuffix
  $tries = 0
  # 第一次为什么没过：只写第一次的，后面重试成功时要把它连「重试几次」一起写进报告。
  $firstReason = ''
  $winStart = Get-Date
  $crashBefore = if (Test-Path -LiteralPath $crash) { (Get-Item -LiteralPath $crash).Length } else { 0 }
  while ($true) {
    $tries++
    if (-not (App-Alive)) {
      # 先读死因，再 Start-App——Start-App 会把 $script:appProc 换成新进程，反了就再也读不到旧退出码。
      $death = Get-DeathInfo
      Start-App; $script:relaunches++
      $why = if ($death -like '原生崩溃*') { $death }
             elseif ($tries -gt 1) { "截图重试重启（$death）" }
             else { $death }
      $script:sawStartupDeath = $false
      $script:restarts.Add([pscustomobject]@{ name = $Name; why = $why })
      if ($tries -eq 1 -and $firstReason -eq '') { $firstReason = "第一次进来时进程已不在：$why" }
    }
    foreach ($c in $Cmds) { Send-Cmd -Line $c }
    if ($Cmds2.Count -gt 0) {
      # 三段式量法：
      #   ① 进页/切视图的一次性重建 —— 标记成 -entry，直接丢弃（归 F4 判）；
      #   ② 整串滚动跳转 —— 每一跳都会新建一片没建过的区域，单帧 build 峰值单独量（F3b，≤120ms）；
      #   ③ 后续滚动 —— 这才是「持续交互」，p99 判 40ms（F3）。
      # 不分这三段的话，首屏重建和新区首建都会被算进「滚动掉帧」，红得没有意义。
      Start-Sleep -Seconds $Settle
      Send-Cmd -Line ("stat=seg:{0}-entry" -f $Name)
      Start-Sleep -Milliseconds 200
      # ① 每一次跳转都要新建一片没建过的区域，所以整串跳转都归 -enter，由 F3b 判单帧 build 峰值。
      foreach ($c in $Cmds2) { Send-Cmd -Line $c }
      Send-Cmd -Line ("stat=seg:{0}-enter" -f $Name)
      # ② 回程：在已经建过的区域里往回滚，不新建单元格——这才是「持续滚动」的公平样本，归 F3。
      $back = @($Cmds2)
      [array]::Reverse($back)
      foreach ($c in $back) { Send-Cmd -Line $c }
    }
    Start-Sleep -Seconds $Wait

    if ($Shot -eq 'no') {
      Add-Result -Name $label -Status 'PASS' -Detail 'no-shot' -Retries ($tries - 1)
      $script:marks.Add([pscustomobject]@{ name = $Name; start = $winStart; end = (Get-Date) })
      Test-ScenarioError -Name $Name -From $crashBefore
      return
    }

    if ($Cmds2.Count -gt 0) {
      # 收口：把「只含滚动」的那一段落盘成 FRAMESEG，供 F3 判。
      Send-Cmd -Line ("stat=seg:{0}" -f $Name)
      Start-Sleep -Milliseconds 400
    }

    $img = Request-Shot
    if ($img -and (Test-Path -LiteralPath $img) -and (Get-Item -LiteralPath $img).Length -ge $MinBytes) {
      $dest = Join-Path $outDir ("{0}.png" -f $Name)
      Move-Item -LiteralPath $img -Destination $dest -Force
      $hash = (Get-FileHash -LiteralPath $dest -Algorithm MD5).Hash
      if ($hash -eq $script:lastShotHash) { $script:sameHashStreak++ } else { $script:sameHashStreak = 1; $script:lastShotHash = $hash }
      $frozen = $script:sameHashStreak -ge 3
      if ($frozen) {
        $script:frozenSeen = $true
        $script:restarts.Add([pscustomobject]@{ name = $Name; why = '画面冻结（渲染停摆，连续 3 次同一帧）' })
        Write-Host ("[画面冻结] {0}：连续 3 次同一帧，重启进程后继续" -f $Name) -ForegroundColor Yellow
      }
      $detail = ("图 {0}KB" -f [int]((Get-Item -LiteralPath $dest).Length / 1KB))
      if ($frozen) {
        # 冻结不是「偶发」：进程活着但再不出帧，用户看到的就是卡死。照旧判 FAIL。
        $status = 'FAIL'
        $detail += '；画面冻结（渲染停摆），已重启 —— 判 FAIL'
      }
      elseif ($tries -eq 1) {
        $status = 'PASS'
      }
      else {
        # 第一次没拿到图、重试后拿到了：判「偶发」——单列成段，不算 PASS，也不算 FAIL。
        # 唯一例外：期间发生过原生崩溃，那不算偶发，照旧 FAIL（R1/L2 也会各判一次红）。
        $native = @($script:restarts | Where-Object { $_.name -eq $Name -and $_.why -like '原生崩溃*' }).Count -gt 0
        if ($native) {
          $status = 'FAIL'
          $detail += '；期间原生崩溃，重试拿到图也不消除（判 FAIL）'
        }
        else {
          $status = '偶发'
          $whyFirst = if ($firstReason) { $firstReason } else { '第一次未取到截图' }
          Add-FlakyRecord -Case $Name -Retries ($tries - 1) -FirstReason $whyFirst
          $detail += ("；第 1 次失败（{0}），第 {1} 次通过" -f $whyFirst, $tries)
        }
      }
      Add-Result -Name $label -Status $status -Detail $detail -Retries ($tries - 1)
      $script:marks.Add([pscustomobject]@{ name = $Name; start = $winStart; end = (Get-Date) })
      Test-ScenarioError -Name $Name -From $crashBefore
      if ($frozen) {
        # 停摆后这个进程再也出不了新帧，留着只会把后面所有场景都拍成同一张图 → 立刻换新进程。
        Start-App; $script:relaunches++
        $script:lastShotHash = ''; $script:sameHashStreak = 0
      }
      return
    }

    # 截图没出来：多半是 SHOT 把进程带走了 → 重启再试
    Stop-App
    if ($tries -eq 1 -and $firstReason -eq '') { $firstReason = '第一次没拿到截图（超时或进程被带走）' }
    if ($tries -ge 3) {
      # 三次都拿不到图：进程期间崩过就是崩溃（判 FAIL），没崩也拿不到是出图链路坏了，
      # 同样是 FAIL。没有"环境级"通道了。
      $native = @($script:restarts | Where-Object { $_.name -eq $Name }).Count
      Add-Result -Name $label -Status 'FAIL' -Detail ("截图 3 次未拿到（期间进程异常 {0} 次）" -f $native) -Retries $tries
      $script:marks.Add([pscustomobject]@{ name = $Name; start = $winStart; end = (Get-Date) })
      Test-ScenarioError -Name $Name -From $crashBefore
      return
    }
  }
}

# 读文件新增段：应用重启会把日志截断，长度回退时必须从头读，否则整段丢失。
# 某一场景窗口里最差的 FRAME 桶。口径与主分析里的 $frameRows 一致：启动 12s 内
# 的桶算冷启动热身，整段丢掉。F4 越线复跑要用它重新量一遍那个场景。
function Measure-SceneWindow {
  param([datetime]$From, [datetime]$To)
  if (-not (Test-Path -LiteralPath $trace)) { return $null }
  $rows = @()
  foreach ($ln in (Get-Content -LiteralPath $trace -Encoding utf8)) {
    if ($ln -notmatch '^(\S+)\s+FRAME .*p99=([\d\.]+).*buildMax=([\d\.]+)') { continue }
    $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
    if ($ts -lt $From -or $ts -gt $To) { continue }
    $warm = $false
    foreach ($st in $script:instanceStarts) {
      if ($ts -ge $st -and $ts -le $st.AddSeconds(12)) { $warm = $true; break }
    }
    if ($warm) { continue }
    $rows += [pscustomobject]@{ p99 = [double]$Matches[2]; build = [double]$Matches[3] }
  }
  if ($rows.Count -eq 0) { return $null }
  return ($rows | Sort-Object p99 -Descending)[0]
}

function Read-NewPart {
  param([string]$Path, [long]$From)
  if (-not (Test-Path -LiteralPath $Path)) { return '' }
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

# 每个场景单独核对崩溃日志：异常必须能指到具体行为上，不能只写一句「日志不干净」。
function Test-ScenarioError {
  param([string]$Name, [long]$From)
  $seg = Read-NewPart -Path $crash -From $From
  if (-not $seg) { return }
  $bad = @($seg -split "`r?`n" | Where-Object { $_ -match '\[frame\]|\[zone\]|EXCEPTION|Unhandled' })
  if ($bad.Count -eq 0) { return }
  $file = Join-Path $outDir ("异常-{0}.txt" -f $Name)
  Set-Content -LiteralPath $file -Value $seg -Encoding utf8
  $first = ($bad[0] -replace '^\S+\s+', '')
  Add-Result -Name ("X-异常@{0}" -f $Name) -Status 'FAIL' -Detail ("{0} 条，首条：{1}" -f $bad.Count, $first)
}

# ---------------------------------------------------------------- 1. 静态检查
# PS5 下 $ErrorActionPreference='Stop' 会把原生命令的 stderr 当成终止错误；
# flutter analyze/test/build 即便只有 info 也会非 0 退出并写 stderr，必须降级捕获。
function Invoke-Native([scriptblock]$Block) {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $code = 0
  try {
    $out = & $Block 2>&1
    $code = $LASTEXITCODE
  }
  finally { $ErrorActionPreference = $old }
  return [pscustomobject]@{ Output = @($out); Code = $code }
}

Write-Host "`n=== 1/5 analyze ===" -ForegroundColor Cyan
if (Test-Path -LiteralPath $flutter) {
  Push-Location $app
  $r = Invoke-Native { & $flutter analyze --no-pub }
  $analyzeOut = $r.Output
  Pop-Location
  $errors = @($analyzeOut | Where-Object { $_ -match '^\s*error\s+-' })
  if ($errors.Count -gt 0) {
    Add-Result -Name 'analyze' -Status 'FAIL' -Detail ("$($errors.Count) 个 error：" + ($errors[0..([Math]::Min(2, $errors.Count - 1))] -join ' | '))
  }
  else {
    Add-Result -Name 'analyze' -Status 'PASS' -Detail 'no error'
  }
  # Mediary 文件级私有规则独立执行，避免 legacy 插件未被分析器装载时漏检。
  $dartExe = Join-Path (Split-Path -Parent $flutter) 'cache\dart-sdk\bin\dart.exe'
  # custom_lint 内部会跑 pub get；用 dart 调用时必须给 FLUTTER_ROOT 才能解析 sdk: flutter。
  $flutterRootOld = $env:FLUTTER_ROOT
  $env:FLUTTER_ROOT = Split-Path -Parent (Split-Path -Parent $flutter)
  if (Test-Path -LiteralPath $dartExe) {
    Push-Location $app
    $lint = Invoke-Native { & $dartExe run custom_lint }
    Pop-Location
    if ($lint.Code -eq 0) {
      Add-Result -Name 'custom_lint' -Status 'PASS' -Detail '文件契约与 direct 预算'
    }
    else {
      $detail = (@($lint.Output | Select-Object -Last 4) -join ' | ')
      Add-Result -Name 'custom_lint' -Status 'FAIL' -Detail $detail
    }
    Push-Location (Join-Path $project 'service')
    $serviceContract = Invoke-Native { & $dartExe test test/file_contract_test.dart }
    Pop-Location
    if ($serviceContract.Code -eq 0) {
      Add-Result -Name 'service_file_contract' -Status 'PASS' -Detail '后端生产文件契约完整'
    }
    else {
      $detail = (@($serviceContract.Output | Select-Object -Last 4) -join ' | ')
      Add-Result -Name 'service_file_contract' -Status 'FAIL' -Detail $detail
    }
  }
  else {
    Add-Result -Name 'custom_lint' -Status 'FAIL' -Detail "找不到 Dart: $dartExe"
  }
  $env:FLUTTER_ROOT = $flutterRootOld
}
else {
  $st = 'SKIP'
  if ($RequireAll) { $st = 'FAIL' }
  Add-Result -Name 'analyze' -Status $st -Detail "找不到 flutter: $flutter（静态检查缺失，门禁不放行）"
}

# ---------------------------------------------------------------- 2. 单测
Write-Host "`n=== 2/5 flutter test ===" -ForegroundColor Cyan
if ((-not $SkipBuild) -and (Test-Path -LiteralPath (Join-Path $app 'test'))) {
  # 首次失败后立刻重试，最多 3 次（用户裁定 2026-12-21「偶发」档）。
  # 重试只跑**失败的那几个测试文件**，不跑全量套件：既快，也能把「第二次为什么绿」
  # 说清楚。三次都红才判 FAIL；解析不出一条用例（编译错、工具报错）不重试。
  $cases = @()
  $firstCases = @()
  $testCode = -1
  $testOut = @()
  $attempts = 0
  while ($attempts -lt 3) {
    $attempts++
    $targets = @()
    if ($attempts -gt 1) { $targets = @($cases | ForEach-Object { $_.file } | Select-Object -Unique) }
    Push-Location $app
    $r = Invoke-Native {
      if ($targets.Count -gt 0) { & $flutter test --no-pub @targets } else { & $flutter test --no-pub }
    }
    $testOut = $r.Output
    $testCode = $r.Code
    Pop-Location
    if ($testCode -eq 0) { break }
    $cases = @(Get-FailingTestCases -Output $testOut)
    if ($attempts -eq 1) { $firstCases = $cases }
    if ($cases.Count -eq 0) { break }
    if ($attempts -ge 3) { break }
    Write-Host ("[重试] 第 {0} 次失败（{1} 条用例：{2}），立即重试失败文件" -f `
        $attempts, $cases.Count, (($cases | ForEach-Object { $_.name }) -join ' / ')) -ForegroundColor Yellow
  }
  if ($testCode -eq 0) {
    if ($attempts -eq 1) {
      Add-Result -Name 'unit-tests' -Status 'PASS' -Detail (($testOut | Select-Object -Last 1) -join '')
    }
    else {
      # 报「第一次」那批用例与原因：偶发档要说清的是首次为什么红，
      # 而不是最后一次重试的现场。
      $showCases = if ($firstCases.Count -gt 0) { $firstCases } else { $cases }
      foreach ($c in $showCases) {
        Add-FlakyRecord -Case ("单测:{0}" -f $c.name) -Retries ($attempts - 1) -FirstReason $c.reason
      }
      Add-Result -Name 'unit-tests' -Status '偶发' -Retries ($attempts - 1) `
        -Detail ("第 1 次失败、第 {0} 次通过（只重跑失败文件）：{1}；首次原因：{2}" -f `
          $attempts, (($showCases | ForEach-Object { $_.name }) -join ' / '), $showCases[0].reason)
    }
  }
  else {
    $detail = if ($cases.Count -gt 0) {
      (($cases | ForEach-Object { "{0}（{1}）" -f $_.name, $_.reason }) -join ' ; ')
    }
    else { (($testOut | Select-Object -Last 6) -join ' / ') }
    Add-Result -Name 'unit-tests' -Status 'FAIL' -Detail ("试了 {0} 次都没过：{1}" -f $attempts, $detail)
  }
}

# ---------------------------------------------------------------- 3. 构建
Write-Host "`n=== 3/5 build ===" -ForegroundColor Cyan
if ($SkipBuild) {
  Add-Result -Name 'build' -Status 'SKIP' -Detail '-SkipBuild'
}
else {
  Push-Location $app
  $r = Invoke-Native { & $flutter build windows --release --no-pub }
  $buildOut = $r.Output
  $buildCode = $r.Code
  Pop-Location
  if ($buildCode -eq 0) {
    Add-Result -Name 'build' -Status 'PASS' -Detail (($buildOut | Select-Object -Last 1) -join '')
  }
  else {
    Add-Result -Name 'build' -Status 'FAIL' -Detail (($buildOut | Select-Object -Last 8) -join ' / ')
    Write-Host "构建失败，后面的界面回归没有意义，直接结束。" -ForegroundColor Red
  }
}

# ---------------------------------------------------------------- 4. 界面行为
# 索引服务不在，界面全是空状态——这时候截图、切页、断言全部照样「通过」，
# 是最危险的假绿。所以先确认服务在跑、库里真有数据。
Write-Host "`n=== 0/5 索引服务 ===" -ForegroundColor Cyan
$healthUrl = 'http://127.0.0.1:8790/api/health'
function Get-Health {
  try { (Invoke-WebRequest -Uri $healthUrl -TimeoutSec 3 -UseBasicParsing).Content | ConvertFrom-Json } catch { $null }
}
$health = Get-Health
if (-not $health) {
  $svc = Join-Path $project 'service\run_service.ps1'
  if (Test-Path -LiteralPath $svc) {
    Write-Host '服务没起，先拉起来…' -ForegroundColor Yellow
    Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $svc -WindowStyle Minimized
    for ($i = 0; $i -lt 30; $i++) {
      Start-Sleep -Seconds 1
      $health = Get-Health
      if ($health) { break }
    }
  }
}

# 服务第一次不应答时再看几眼：这属于「回归断言」的偶发档（服务刚起、首次握手失败）。
# 三次都无响应照旧 FAIL；阈值、数据量判定一个不动。
$svcFlaky = $false
if (-not $health) {
  for ($i = 0; $i -lt 3 -and -not $health; $i++) {
    Start-Sleep -Seconds 2
    $health = Get-Health
  }
  if ($health) { $svcFlaky = $true }
}

if ($health) {
  if ($svcFlaky) {
    Add-FlakyRecord -Case 'A1-索引服务' -Retries 1 -FirstReason '首次探 8790 无响应'
    Add-Result -Name 'A1-索引服务' -Status '偶发' -Retries 1 -Detail ("重试后才有响应：total={0} scanning={1}" -f $health.total, $health.scanning)
  }
  else {
    Add-Result -Name 'A1-索引服务' -Status 'PASS' -Detail ("8790 total={0} scanning={1}" -f $health.total, $health.scanning)
  }
  if ([int]$health.total -gt 1000) {
    Add-Result -Name 'A2-索引数据' -Status 'PASS' -Detail ("total {0}" -f $health.total)
  }
  else {
    Add-Result -Name 'A2-索引数据' -Status 'FAIL' -Detail ("total 只有 {0}，界面会是空的" -f $health.total)
  }
}
else {
  Add-Result -Name 'A1-索引服务' -Status 'FAIL' -Detail '8790 无响应，先跑 service\run_service.ps1'
  Add-Result -Name 'A2-索引数据' -Status 'SKIP' -Detail '服务未起'
}

if ((Test-Path -LiteralPath $exe) -and (Test-Path -LiteralPath (Join-Path $rel 'libmpv-2.dll'))) {
  Write-Host "`n=== 4/5 UI 行为 ===" -ForegroundColor Cyan
  $crashStart = if (Test-Path -LiteralPath $crash) { (Get-Item -LiteralPath $crash).Length } else { 0 }
  # 启动最多重试 3 次：这台机器的 GPU 驱动会偶发在启动瞬间把进程带走（见 README 第五节），
  # 一次没起来不等于产品坏，但要留证据——每次死亡的退出码都记进 $script:restarts。
  $bootOk = $false
  $bootDeaths = 0
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    Start-App
    if (App-Alive) { $bootOk = $true; break }
    $bootDeaths++
    $why = Get-DeathInfo
    $script:sawStartupDeath = $true
    $script:restarts.Add([pscustomobject]@{ name = 'A4-启动'; why = $why })
    Write-Host ("[启动第 $attempt 次失败] $why") -ForegroundColor Yellow
    $errFile = Join-Path $env:TEMP 'mediary_regression_err.txt'
    if (Test-Path -LiteralPath $errFile) { Copy-Item -LiteralPath $errFile -Destination (Join-Path $outDir ("启动stderr_$attempt.txt")) -Force }
    Start-Sleep -Milliseconds 1200
  }
  if ($bootOk -and $bootDeaths -eq 0) {
    Add-Result -Name 'A4-启动' -Status 'PASS' -Detail ("pid {0} 存活" -f $script:appPid)
  }
  elseif ($bootOk) {
    # 前几次启动即退出、重试后才起来：属于「回归断言」的偶发档。
    # 唯一例外是原生崩溃——那不是抖动，L2/R1 也会各判一次红，这里同样判 FAIL。
    $bootNative = @($script:restarts | Where-Object { $_.name -eq 'A4-启动' -and $_.why -like '原生崩溃*' }).Count -gt 0
    if ($bootNative) {
      Add-Result -Name 'A4-启动' -Status 'FAIL' -Detail ("先前 {0} 次启动即退出，且是原生崩溃（重试起来也不消除）" -f $bootDeaths)
    }
    else {
      $whyFirst = (@($script:restarts | Where-Object { $_.name -eq 'A4-启动' }) | Select-Object -First 1).why
      Add-FlakyRecord -Case 'A4-启动' -Retries $bootDeaths -FirstReason $whyFirst
      Add-Result -Name 'A4-启动' -Status '偶发' -Retries $bootDeaths -Detail ("先前 {0} 次启动即退出（{1}），重试后才起来" -f $bootDeaths, $whyFirst)
    }
  }
  else {
    Add-Result -Name 'A4-启动' -Status 'FAIL' -Detail '连续 3 次 9s 内退出'
  }

  # A/B 导航
  Invoke-Scenario -Name 'B6-侧栏展开' -Cmds @('side=expand') -Wait 2
  Invoke-Scenario -Name 'B3-智能首页' -Cmds @('page=recap')
  Invoke-Scenario -Name 'B3-全部文件' -Cmds @('page=all')
  Invoke-Scenario -Name 'B1-设备盘符' -Cmds @('page=drive:C')
  Invoke-Scenario -Name 'B3-内容集合' -Cmds @('page=collections')
  Invoke-Scenario -Name 'B3-重复图片' -Cmds @('page=dups') -Wait 4
  Invoke-Scenario -Name 'B3-收藏' -Cmds @('page=favorites')
  Invoke-Scenario -Name 'B3-最近浏览' -Cmds @('page=recent')
  Invoke-Scenario -Name 'B3-设置' -Cmds @('page=settings')
  Invoke-Scenario -Name 'B4-视觉' -Cmds @('page=center:visual')
  Invoke-Scenario -Name 'B4-听觉' -Cmds @('page=center:audio')
  Invoke-Scenario -Name 'B4-其它可预览' -Cmds @('page=center:other')
  # 页面回退（新语义 2026-12-16）：只有「同一栏里继续往下一层」才留一层可退。
  #   ① 栏内下钻：C 盘 → Users（drill，depth=1）→ Public（drill，depth=2），
  #      再连按两次 back，必须一次只退一级：Public → Users → C 盘。
  #   ② 第一性导航：侧栏切盘/切集合/切中心进的是「另一栏的起点」，不留层级，
  #      canGoBack=false（返回键不渲染），此时按 back 只能是 ok=false 的空操作。
  Invoke-Scenario -Name 'B8-页面回退' -Cmds @('page=drive:C', 'page=path:C:/Users', 'page=path:C:/Users/Public', 'back', 'back') -Wait 3
  Invoke-Scenario -Name 'B8-第一性导航无返回' -Cmds @('page=drive:C', 'back', 'page=collections', 'back', 'page=center:visual', 'back', 'page=all', 'back') -Wait 3

  # C 视图
  Invoke-Scenario -Name 'C1-列宽瀑布流' -Cmds @('view=waterfall')
  Invoke-Scenario -Name 'C1-整齐网格' -Cmds @('view=grid')
  Invoke-Scenario -Name 'C1-时间轴-月历' -Cmds @('view=timeline', 'scroll=0') -Wait 4
  Invoke-Scenario -Name 'C1-列表' -Cmds @('view=list')
  Invoke-Scenario -Name 'C1-文件夹' -Cmds @('view=folder')
  # 这两条是「纯滚动」口径：先落页并结算首屏，再连滚三段，量出的 p99 才算滚动。
  Invoke-Scenario -Name 'C5-滚动恢复' -Cmds @('page=all', 'view=waterfall') -Settle 4 `
    -Cmds2 @('scroll=1200', 'scroll=2600', 'scroll=4200') -Wait 4
  Invoke-Scenario -Name 'C2-连续滚动' -Cmds @('page=all') -Settle 4 `
    -Cmds2 @('scroll=3000', 'scroll=6000', 'scroll=9000') -Wait 4
  Invoke-Scenario -Name 'C7-搜索' -Cmds @('page=all', 'search=mp4') -Wait 4
  Invoke-Scenario -Name 'C7-清空搜索' -Cmds @('search=') -Wait 3
  # 滚轮跟手：固定总高下从顶部连甩三次，每一甩都必须真的走完（判据见 F6）。
  # 这是「大库里滚轮事件被长任务或旧分页夹掉」那条 UX 问题的回归闸门：
  # 新虚拟网格的 maxScrollExtent 不随滚动增长，因此先明确回到顶部，再验实际位移。
  Invoke-Scenario -Name 'C8-滚轮跟手' -Cmds @('page=all', 'view=masonry',
    'scroll=0', 'wheelflick=24', 'wheelflick=24', 'wheelflick=24') -Wait 3

  # D 预览
  Invoke-Scenario -Name 'D1-图片预览' -Cmds @('openfirst=image') -Wait 4
  Invoke-Scenario -Name 'D7-视频内嵌' -Cmds @('page=all', 'close', 'openvideo') -Wait 6
  Invoke-Scenario -Name 'D9-音频预览' -Cmds @('close', 'openfirst=audio') -Wait 4
  Invoke-Scenario -Name 'D10-PDF预览' -Cmds @('close', 'openfirst=pdf') -Wait 4
  Invoke-Scenario -Name 'D10-HTML预览' -Cmds @('close', 'openfirst=html') -Wait 4
  Invoke-Scenario -Name 'D11-关闭预览' -Cmds @('close') -Wait 2

  # E 集合 / 日历（必须先 close，预览是模态层，不关掉切页不生效）
  Invoke-Scenario -Name 'E1-集合封面' -Cmds @('close', 'page=collections') -Wait 4
  # E3 和 C1-时间轴-月历 是同一个界面：视图枚举里没有独立的「日历」值，月历就是
  # timeline。两条都停在 page=all + 月视图时截图必然逐字节相同（C1/E3/P2 三张同图，
  # A7 因此 FAIL）。这里把 E3 落到**单个盘的 scope** 上：验的还是「每个有内容的
  # 日子出当天前 3 张 32px 缩略图」，同时补上一件原来没人验的事——月历的天数/张数
  # 统计是否跟着 scope 走，而不是仍然数全库。
  Invoke-Scenario -Name 'E3-日历缩略图' -Cmds @('page=drive:C', 'view=timeline', 'scroll=0') -Wait 5

  # U 高频操作分案例（口径见 test\drills.md）
  # U1：预览里连按「下一张」。验的是「上一张还在取，下一张已经来了」时界面
  # 还在动、张数真的往后走、底栏会自己说「载入中」。
  Invoke-Scenario -Name 'U1-预览连切' -Cmds @('page=all', 'openfirst=image', 'step=6', 'pace=1') -Wait 5
  # U2：关掉之后 200ms 内不重开。第二次 open 应当被忽略（预览不出现）。
  Invoke-Scenario -Name 'U2-开关防抖' -Cmds @('close', 'openfirst=image', 'close', 'openfirst=image') -Wait 4
  # P1：焦点在的时候，visible / bulk 两档必须归零（构视图降速让路）。
  # 这里不去比较「pct 涨了多少」——扫描可能早就跑完了，比数字会得出假的结论；
  # 只认 pace 那行里 focus=1 与 vis=0 bulk=0 同时出现。
  Invoke-Scenario -Name 'P1-焦点降档' -Cmds @('close', 'page=settings', 'preempt=2500', 'pace=1') -Wait 5
  # P2：切到另一个真实列表再回来要走缓存。不能用 recap 当中转：
  # 首页不调用 filtered()，视图 key 根本不会变化，命中数自然应当保持不变。
  Invoke-Scenario -Name 'P2-视图缓存' -Cmds @('page=all', 'page=drive:C', 'page=all', 'pace=1') -Wait 5

  # F 稳定性：连续切页
  Invoke-Scenario -Name 'F1-连续操作' -Cmds @('page=all', 'view=grid', 'scroll=2000', 'view=masonry', 'scroll=6000', 'page=recap', 'page=dups') -Wait 5 -Shot 'no'

  if (-not (App-Alive)) {
    # 进程在回归末尾消失：不管是原生崩溃、正常退出还是读不到退出码，都判 FAIL。
    # 「读不到退出码 = 大概率 GPU 崩了」这种推断不再当作放行理由。
    $death = Get-DeathInfo
    Add-Result -Name 'F1-进程存活' -Status 'FAIL' -Detail ("回归结束时进程已消失：{0}" -f $death)
  }
  else {
    Add-Result -Name 'F1-进程存活' -Status 'PASS' -Detail '全程未崩'
  }

  # 页面唯一性：不同页面截出字节完全相同的图，说明切页/命令根本没生效
  # （空界面全绿那次就是这么发现问题的）。三张及以上同图直接判失败。
  $shots = @(Get-ChildItem -LiteralPath $outDir -Filter '*.png' -ErrorAction SilentlyContinue |
    Get-FileHash -Algorithm MD5 | Group-Object Hash | Where-Object { $_.Count -ge 3 })
  if ($shots.Count -eq 0) {
    Add-Result -Name 'A7-页面唯一性' -Status 'PASS' -Detail '没有三张一模一样的截图'
  }
  else {
    $desc = ($shots | ForEach-Object {
        "{0} 处相同：{1}" -f $_.Count, ((@($_.Group | ForEach-Object { Split-Path -Leaf $_.Path })) -join '/')
      }) -join ' ; '
    # 画面冻结后的重复帧是停摆的直接后果，但停摆本身已经不是"环境噪声"：
    # 用户看到的就是卡死，照 FAIL。
    $a7 = 'FAIL'
    $desc += if ($script:frozenSeen) { '；本轮有过画面冻结重启（见 L2）' } else { '' }
    Add-Result -Name 'A7-页面唯一性' -Status $a7 -Detail $desc
  }

  # ------------------------------------------------------------- 5. 日志断言
  Write-Host "`n=== 5/5 日志断言 ===" -ForegroundColor Cyan
  # 不能靠「读文件长度差」切本轮日志：应用每次启动会把 _trace.log 截断重写，
  # 本轮长度可能已经超过启动时记下的 offset，于是从头读反而越过本轮最早那批行
  # （FRAME 就集中在滚动阶段），F3 因此误报「trace 没打 FRAME」。
  # 改成按行首时间戳筛本轮：应用写的是带 ISO 时间的行，比字节偏移可靠。
  $segAll = @()
  foreach ($f in @($script:traceSnaps) + @($trace)) {
    if ($f -and (Test-Path -LiteralPath $f)) { $segAll += @(Get-Content -LiteralPath $f -Encoding utf8) }
  }
  $segLines = @($segAll | Where-Object {
      if (-not $_) { return $false }
      if ($_ -match '^(\d{4}-\d{2}-\d{2}T[\d:\.]+)') {
        $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
        return ($ts -ge $script:runStart)
      }
      return $true
    })
  $cmdUnknown = @($segLines | Where-Object { $_ -match 'CMD unknown' })
  if ($cmdUnknown.Count -eq 0) {
    Add-Result -Name 'L1-命令通道' -Status 'PASS' -Detail '无未知命令'
  }
  else {
    Add-Result -Name 'L1-命令通道' -Status 'FAIL' -Detail (($cmdUnknown | Select-Object -First 3) -join ' | ')
  }

  $boots = @()
  if ((Test-Path -LiteralPath $crash) -and $crashStart -lt (Get-Item -LiteralPath $crash).Length) {
    $crashAll = Get-Content -LiteralPath $crash
    $boots = @($crashAll | Select-Object -Skip -0 | Where-Object { $_ -match ' BOOT ' })
  }
  $shotFail = @($segLines | Where-Object { $_ -match 'SHOT fail|SHOT unstick' })
  # 重启只有一种性质：进程没活下来。截图失败、画面冻结、原生崩溃、读不到退出码，
  # 全部按 FAIL 处理，不再有"环境级"分支。
  $nativeRestart = @($script:restarts | Where-Object { $_.why -like '原生崩溃*' })
  $frozenRestart = @($script:restarts | Where-Object { $_.why -like '画面冻结*' })
  $badRestart = @($script:restarts | Where-Object { $_.why -notlike '截图重试重启*' -and $_.why -notlike '原生崩溃*' -and $_.why -notlike '画面冻结*' })
  $shotRestart = @($script:restarts | Where-Object { $_.why -like '截图重试重启*' })
  if ($script:restarts.Count -eq 0) {
    Add-Result -Name 'L2-无重启' -Status 'PASS' -Detail '单实例跑完全程'
  }
  else {
    $bits = @()
    if ($shotRestart.Count -gt 0) { $bits += ("截图失败重启 {0} 次：{1}" -f $shotRestart.Count, (($shotRestart | ForEach-Object { $_.name }) -join ', ')) }
    if ($frozenRestart.Count -gt 0) { $bits += ("画面冻结重启 {0} 次：{1}" -f $frozenRestart.Count, (($frozenRestart | ForEach-Object { $_.name }) -join ', ')) }
    if ($nativeRestart.Count -gt 0) { $bits += ("原生崩溃重启 {0} 次：{1}" -f $nativeRestart.Count, (($nativeRestart | ForEach-Object { "{0}（{1}）" -f $_.name, $_.why }) -join ', ')) }
    if ($badRestart.Count -gt 0) { $bits += ("其它异常退出 {0} 次：{1}" -f $badRestart.Count, (($badRestart | ForEach-Object { "{0}（{1}）" -f $_.name, $_.why }) -join ', ')) }
    Add-Result -Name 'L2-无重启' -Status 'FAIL' -Detail ($bits -join '；')
  }
  if ($nativeRestart.Count -eq 0) {
    Add-Result -Name 'R1-原生崩溃' -Status 'PASS' -Detail '没有 0xC0000005/0xC0000409 级别的进程退出'
  }
  else {
    $uniq = @($nativeRestart | ForEach-Object { $_.why } | Select-Object -Unique) -join ' / '
    Add-Result -Name 'R1-原生崩溃' -Status 'FAIL' -Detail ("{0} 次：{1}；驱动/引擎层崩溃同样判 FAIL（不再是 FLAKY）" -f $nativeRestart.Count, $uniq)
  }
  if ($shotFail.Count -eq 0) {
    Add-Result -Name 'L3-截图通道' -Status 'PASS' -Detail '没有 SHOT fail/unstick'
  }
  else {
    Add-Result -Name 'L3-截图通道' -Status 'FAIL' -Detail ("SHOT fail/unstick {0} 次：{1}" -f $shotFail.Count, ($shotFail[0] -replace '^\S+\s+', ''))
  }

  # 页面回退：验的是「栏内下钻后一次退一级」，不是「最后停在 all」。
  # 新语义（2026-12-16）：侧栏切盘/切集合/切中心属于第一性导航，进页面时不进栈，
  # canGoBack=false，返回键在工具栏里根本不渲染（toolbar.dart 用 lib.canGoBack
  # 做三元门控，不是置灰/透明）；只有盘 → 该盘目录、目录 → 子目录才 push 一层。
  #
  # 证据来自应用侧日志（唯一能读到栈深的地方）：
  #   DBG back -> page=<落点> view=<视图> depth=<剩余栈深>
  #   DBG back cmd ok=<true|false> page=<当前页> depth=<当前栈深>
  $backUp1 = @($segLines | Where-Object { $_ -match 'DBG back -> page=path:C:[/\\]Users ' -and $_ -match 'depth=1' })
  $backUp2 = @($segLines | Where-Object { $_ -match 'DBG back -> page=drive:C ' -and $_ -match 'depth=0' })
  $backAll = @($segLines | Where-Object { $_ -match 'DBG back -> ' })
  # 第一性导航后按 back：必须 ok=false 且 depth=0（= canGoBack 为 false）。
  $backNoop = @($segLines | Where-Object { $_ -match 'DBG back cmd ok=false page=\S+ depth=0' })
  $noopPages = @()
  foreach ($ln in $backNoop) {
    if ($ln -match 'DBG back cmd ok=false page=(\S+) depth=0') { $noopPages += $Matches[1] }
  }
  $noopWant = @('drive:C', 'collections', 'center:visual', 'all')
  # 不是由命令引起的换页（`DBG page a -> b` 的前一行不是 `CMD page=…`）。
  #
  # 门禁跑在用户的桌面上，应用窗口就摆在那儿：鼠标点一下侧栏，页面就走了。
  # 那种情况下 back 仍然 ok=false/depth=0（产品语义是对的），但落点会变成被点
  # 中的那一页，看起来像「page= 命令没生效」。这两件事必须分开说，否则下次还得
  # 从 780KB 的 trace 里一行行翻。
  $foreignPage = @()
  for ($i = 1; $i -lt $segLines.Count; $i++) {
    if ($segLines[$i] -notmatch 'DBG page (\S+) -> (\S+)') { continue }
    if ($segLines[$i - 1] -match 'CMD page=') { continue }
    $foreignPage += ('{0}→{1}' -f $Matches[1], $Matches[2])
  }
  # 第一性导航要是错误地进了栈，back 就会"退成功"，落点必然是上一个第一性页面。
  $backWrong = @($segLines | Where-Object { $_ -match 'DBG back -> page=(collections|center:visual|all) ' })

  if ($backUp1.Count -eq 0 -and $backUp2.Count -eq 0 -and $backNoop.Count -eq 0 -and $Only) {
    Add-Result -Name 'L4-页面回退' -Status 'SKIP' -Detail '本轮按 -Only 筛过场景，没跑 B8'
    Add-Result -Name 'L4b-第一性导航无返回' -Status 'SKIP' -Detail '本轮按 -Only 筛过场景，没跑 B8'
  }
  else {
    # ① 栏内下钻再回退：两次落点 + 总成功次数必须正好 2（多出来的就是"平级跳也进了栈"）
    $bits = @()
    if ($backUp1.Count -eq 0) { $bits += '没有从 Public 退回 Users（下钻那一步没进栈，或一次退了两级）' }
    if ($backUp2.Count -eq 0) { $bits += '没有从 Users 退回 C 盘（depth 没回到 0）' }
    if ($backAll.Count -ne 2) { $bits += ("成功回退 {0} 次（应为 2：Public→Users→C 盘）" -f $backAll.Count) }
    if ($bits.Count -gt 0) {
      Add-Result -Name 'L4-页面回退' -Status 'FAIL' -Detail ($bits -join '；')
    }
    else {
      Add-Result -Name 'L4-页面回退' -Status 'PASS' -Detail 'C 盘 → Users → Public 下钻两层，连续两次 back 依次落回 Users(depth=1) / C 盘(depth=0)'
    }

    # ② 第一性导航无返回：ok=false + depth=0，且落点顺序对得上；不渲染返回键
    #    （toolbar 用 lib.canGoBack 门控，depth=0 ⇒ 该槽位 child 为 null）。
    $bbits = @()
    if ($backNoop.Count -eq 0) {
      $bbits += '没有拿到第一性导航后的 back 证据（DBG back cmd ok=false … depth=0）'
    }
    elseif ($backNoop.Count -ne $noopWant.Count) {
      $bbits += ("空回退 {0} 次（应为 {1} 次：{2}）" -f $backNoop.Count, $noopWant.Count, ($noopWant -join ' / '))
    }
    elseif (($noopPages -join ',') -ne ($noopWant -join ',')) {
      $bbits += ("空回退落点顺序是 {0}（应为 {1}）" -f ($noopPages -join ' / '), ($noopWant -join ' / '))
      if ($foreignPage.Count -gt 0) {
        $bbits += ("期间有 {0} 次不是命令触发的换页（{1}）：门禁期间别动应用窗口，重跑" -f `
            $foreignPage.Count, (($foreignPage | Select-Object -Unique) -join ' / '))
      }
    }
    if ($backWrong.Count -gt 0) {
      $bbits += ("第一性导航错误入栈：back 退到了 {0}" -f (($backWrong | ForEach-Object { if ($_ -match 'page=(\S+) ') { $Matches[1] } }) -join ' / '))
    }
    if ($bbits.Count -gt 0) {
      Add-Result -Name 'L4b-第一性导航无返回' -Status 'FAIL' -Detail ($bbits -join '；')
    }
    else {
      Add-Result -Name 'L4b-第一性导航无返回' -Status 'PASS' -Detail '切盘/切集合/切中心后 canGoBack=false（depth=0），back 全是空操作，返回键不渲染'
    }
  }

  # 帧时间按场景归因：整段里最慢的那一帧说不清是谁造成的，必须落到具体行为上。
  # 两种预算分开算，混在一起只会互相掩盖：
  #   C*（滚动/切视图/搜索）= 持续交互，p99 必须守在 40ms 内；
  #   其余（进页/开预览）= 一次性重建，允许一次冷启动尖峰，但 400ms 是上限。
  $frameRows = @()
  foreach ($ln in $segLines) {
    if ($ln -match '^(\S+)\s+FRAME .*p99=([\d\.]+).*buildMax=([\d\.]+)') {
      $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
      # 启动 12s 内的桶整段丢掉：那是冷启动热身（首帧实测 0.9–2.4s，其中 build 只有 0–30ms，
      # 时间全花在等 raster），把它算进任何场景都是冤枉，见 README 第五节。
      $warm = $false
      foreach ($st in $script:instanceStarts) {
        if ($ts -ge $st -and $ts -le $st.AddSeconds(12)) { $warm = $true; break }
      }
      if ($warm) { continue }
      $frameRows += [pscustomobject]@{ ts = $ts; p99 = [double]$Matches[2]; build = [double]$Matches[3] }
    }
  }
  $worstList = @()
  foreach ($m in $script:marks) {
    $in = @($frameRows | Where-Object { $_.ts -ge $m.start -and $_.ts -le $m.end })
    if ($in.Count -eq 0) { continue }
    # 注释里承诺的「允许一次冷启尖峰」，这里才真正兑现：每个场景最多豁免
    # 一条最差读数（≥3 条读数时才豁免，短场景不放水）。
    # 尖峰长什么样：`p99=4453ms build=73ms` —— 构建只有几十毫秒，时间全花在
    # 等 GPU 管线（首帧着色器编译）。exe 每次重建都会让着色器缓存失效，
    # 所以它跟代码改动的性能好坏无关，只跟「这一轮编了」有关。
    $sorted = @($in | Sort-Object p99 -Descending)
    # 不再豁免"最差那一条冷启尖峰"：用户看到的就是这一帧，超线就是超线。
    $row = $sorted[0]
    $peak = $row.p99
    $peakBuild = $row.build
    $worstList += [pscustomobject]@{
      name      = $m.name
      p99       = $row.p99
      build     = $row.build
      peak      = $peak
      peakBuild = $peakBuild
    }
  }
  if ($worstList.Count -gt 0) {
    # 重启过的场景，帧时间窗口里混了冷启动（重建 + 首屏解码），拿它判预算是冤枉的。
    # 这些场景从判决里剔掉，但仍留在明细里供人看。
    $restartedNames = @($script:restarts | ForEach-Object { $_.name })
    $cleanList = @($worstList | Where-Object { $restartedNames -notcontains $_.name })
    $skipped = @($worstList | Where-Object { $restartedNames -contains $_.name })
    # 一次性构建（进页 / 切视图 / 开预览）统一归 F4：400ms 以内，build 120ms 以内。
    # 不再按 build/raster 占比判"是在等 GPU"——等 GPU 也是用户等，一样 FAIL。
    $entryList = $cleanList
    # 越线复跑（业主 2026-12-26 裁定）：p99 越线但 build ≤ 20ms 的，说明时间不在我们
    # 的构建代码里（现场：p99=714ms build=2.3ms，raster 那一下 700–800ms，本机四个
    # 显示适配器 + 两块屏，混合显卡首帧光栅就是会这样）。这类场景单独重跑一次，
    # 两轮取更低的 p99；复跑那轮还越线就判红。build 本身越线（我们代码贵）不给机会。
    $f4Retry = @()
    $f4Bad = @($entryList | Where-Object { $_.p99 -gt 400 -and $_.build -le 20 })
    foreach ($b in $f4Bad) {
      if ($f4Retry.Count -ge 2) { break }
      $p = $script:sceneParams[$b.name]
      if ($null -eq $p) { continue }
      Write-Host ("[复跑] {0} 进页 p99={1}ms 但 build={2}ms（不是构建代码贵），单场景重跑一次" -f $b.name, $b.p99, $b.build) -ForegroundColor DarkYellow
      $script:sceneSuffix = '（复跑）'
      try {
        Invoke-Scenario -Name $b.name -Cmds $p.cmds -Cmds2 $p.cmds2 -Settle $p.settle `
          -Shot $p.shot -Wait $p.wait -MinBytes $p.minBytes
      }
      catch { Write-Host ("[复跑异常] {0}：{1}" -f $b.name, $_.Exception.Message) -ForegroundColor Red }
      finally { $script:sceneSuffix = '' }
      $mk = @($script:marks | Where-Object { $_.name -eq $b.name })
      if ($mk.Count -eq 0) { continue }
      $row2 = Measure-SceneWindow $mk[$mk.Count - 1].start $mk[$mk.Count - 1].end
      if ($null -eq $row2) {
        $f4Retry += ("{0}：复跑没采到帧，仍按第一轮判" -f $b.name)
        continue
      }
      if ($row2.p99 -lt $b.p99) {
        $f4Retry += ("{0}：第一轮 p99={1}ms（build={2}ms）→ 复跑 p99={3}ms（build={4}ms），判定取复跑那轮" -f `
            $b.name, $b.p99, $b.build, $row2.p99, $row2.build)
        $b.p99 = $row2.p99; $b.build = $row2.build; $b.peak = $row2.p99; $b.peakBuild = $row2.build
      }
      else {
        $f4Retry += ("{0}：第一轮 p99={1}ms → 复跑 p99={2}ms 更差，判定取第一轮" -f $b.name, $b.p99, $row2.p99)
      }
    }
    $entryBad = @($entryList | Where-Object { $_.p99 -gt 400 -or $_.build -gt 120 })
    if ($entryBad.Count -gt 0) {
      Add-Result -Name 'F4-进页构建' -Status 'FAIL' -Detail (($entryBad | ForEach-Object { "{0} p99={1}ms build={2}ms" -f $_.name, $_.p99, $_.build }) -join '; ')
    }
    elseif ($entryList.Count -gt 0) {
      $w = ($entryList | Sort-Object p99 -Descending | Select-Object -First 1)
      $extra = if ($skipped.Count -gt 0) { "；重启过的场景不参与判决：$((($skipped | ForEach-Object { $_.name }) -join ', '))" } else { '' }
      $rex = if ($f4Retry.Count -gt 0) { "；越线复跑：" + ($f4Retry -join '；') } else { '' }
      Add-Result -Name 'F4-进页构建' -Status 'PASS' -Detail ("最差 {0} p99={1}ms build={2}ms（上限 400）{3}{4}" -f $w.name, $w.p99, $w.build, $extra, $rex)
    }
    $script:frameDetail = $worstList | Sort-Object p99 -Descending
  }
  else {
    Add-Result -Name 'F4-进页构建' -Status 'SKIP' -Detail 'trace 没打 FRAME'
  }

  # ---- P 系列：焦点降档与视图缓存（判定口径见 test\drills.md 末尾表）----
  # 这两条不去比「扫描进度涨了多少」：扫描可能早就跑完了，比进度会得出假结论。
  # 只认 pace 那行里的事实——焦点在时 vis/bulk 是否为 0、缓存有没有命中过。
  $paceLines = @()
  if (Test-Path -LiteralPath $trace) {
    $paceLines = @(Select-String -LiteralPath $trace -Pattern 'DBG pace ' | ForEach-Object { $_.Line })
  }
  if ($paceLines.Count -eq 0) {
    Add-Result -Name 'P1-焦点降档' -Status 'SKIP' -Detail 'trace 里没有 DBG pace（这轮没跑 U/P 场景）'
    Add-Result -Name 'P2-视图缓存' -Status 'SKIP' -Detail 'trace 里没有 DBG pace（这轮没跑 U/P 场景）'
  }
  elseif ($Only -and $Only -notlike 'P*') {
    # 按 -Only 只跑了别的场景时，缓存根本没被访问过，报 FAIL 是冤枉它。
    Add-Result -Name 'P1-焦点降档' -Status 'SKIP' -Detail ("本轮 -Only ""{0}"" 没跑 P 场景" -f $Only)
    Add-Result -Name 'P2-视图缓存' -Status 'SKIP' -Detail ("本轮 -Only ""{0}"" 没跑 P 场景" -f $Only)
  }
  else {
    $focusZero = @($paceLines | Where-Object { $_ -match 'focus=1 vis=0 bulk=0' })
    if ($focusZero.Count -gt 0) {
      Add-Result -Name 'P1-焦点降档' -Status 'PASS' -Detail ("焦点期 visible/bulk 均为 0（{0}/{1} 条读数）" -f $focusZero.Count, $paceLines.Count)
    }
    else {
      Add-Result -Name 'P1-焦点降档' -Status 'FAIL' -Detail '焦点期 visible/bulk 没有归零，降档没生效'
    }

    $cacheHit = @($paceLines | Where-Object { $_ -match 'cache=([1-9]\d*)' })
    if ($cacheHit.Count -gt 0) {
      Add-Result -Name 'P2-视图缓存' -Status 'PASS' -Detail ("缓存命中过（{0} 条读数 >0）" -f $cacheHit.Count)
    }
    else {
      Add-Result -Name 'P2-视图缓存' -Status 'FAIL' -Detail '整轮没有一次缓存命中，切页仍在重扫'
    }
  }

  # F3 只认应用侧分段标记出来的「纯滚动」段落（FRAMESEG），不吃整窗的桶统计——
  # 否则进页那一大坨重建会被算进滚动预算，量出来的红也不是滚动的问题。
  $segRows = @()
  foreach ($ln in $segLines) {
    if ($ln -match '^\S+\s+FRAMESEG tag=(\S+) n=(\d+)') {
      $segTag = $Matches[1]
      if ([int]$Matches[2] -eq 0) { continue }
      if ($ln -notmatch 'p99=([\d\.]+).*buildMax=([\d\.]+).*rasterMax=([\d\.]+)') { continue }
      $segRows += [pscustomobject]@{
        tag    = $segTag
        p99    = [double]$Matches[1]
        build  = [double]$Matches[2]
        raster = [double]$Matches[3]
      }
    }
  }
  $segSustained = @($segRows | Where-Object { $_.tag -notlike '*-entry' -and $_.tag -notlike '*-enter' })
  $segEnter = @($segRows | Where-Object { $_.tag -like '*-enter' })
  if ($segEnter.Count -gt 0) {
    $slow = @($segEnter | Where-Object { $_.build -gt 120 })
    if ($slow.Count -gt 0) {
      Add-Result -Name 'F3b-滚动首建峰值' -Status 'FAIL' -Detail (($slow | ForEach-Object { "{0} buildMax={1}ms" -f $_.tag, $_.build }) -join '; ')
    }
    else {
      $w = ($segEnter | Sort-Object build -Descending | Select-Object -First 1)
      Add-Result -Name 'F3b-滚动首建峰值' -Status 'PASS' -Detail ("最差 {0} buildMax={1}ms（单帧上限 120）" -f $w.tag, $w.build)
    }
  }
  if ($segSustained.Count -eq 0) {
    # 全量轮次一定跑到 C5/C2 这两条三段式场景，它们必然写 FRAMESEG。
    # 全量时「没有分段标记」= 通道或场景表坏了，不能算 SKIP 蒙过去。
    if ($Only) {
      Add-Result -Name 'F3-滚动帧时间' -Status 'SKIP' -Detail ('本轮按 -Only "' + $Only + '" 筛过场景，没有纯滚动段')
    }
    elseif ($script:frozenSeen) {
      # 渲染停摆之后根本不出帧，收不到 FRAMESEG 是停摆的结果——停摆本身就是 FAIL。
      Add-Result -Name 'F3-滚动帧时间' -Status 'FAIL' -Detail '本轮出现渲染停摆（见 L2 画面冻结重启），滚动段没有帧可采'
    }
    else {
      Add-Result -Name 'F3-滚动帧时间' -Status 'FAIL' -Detail '全量轮次没有收到任何 FRAMESEG：stat 通道或 C5/C2 场景表失效'
    }
  }
  else {
    $hardBad = @($segSustained | Where-Object { $_.p99 -gt 40 })
    if ($hardBad.Count -gt 0) {
      Add-Result -Name 'F3-滚动帧时间' -Status 'FAIL' -Detail (($hardBad | ForEach-Object { "{0} p99={1}ms build={2}ms raster={3}ms" -f $_.tag, $_.p99, $_.build, $_.raster }) -join '; ')
    }
    else {
      $w = ($segSustained | Sort-Object p99 -Descending | Select-Object -First 1)
      Add-Result -Name 'F3-滚动帧时间' -Status 'PASS' -Detail ("最差 {0} p99={1}ms build={2}ms raster={3}ms" -f $w.tag, $w.p99, $w.build, $w.raster)
    }
  }

  # F6 滚轮跟手：从顶部甩轮，视口必须真的走。
  # 新虚拟网格的总高度固定，不再以“已全部加载”豁免零位移；那只会掩盖
  # 控制器被旧恢复拉回、滚轮事件被长任务吞掉等真实回归。
  $flickRows = @()
  foreach ($ln in $segLines) {
    if ($ln -match 'WHEELFLICK n=(\d+) moved=(-?\d+) want=(\d+) ratio=([\d\.]+)') {
      $flickRows += [pscustomobject]@{
        n     = [int]$Matches[1]
        moved = [double]$Matches[2]
        want  = [double]$Matches[3]
        ratio = [double]$Matches[4]
      }
    }
  }
  if ($flickRows.Count -eq 0) {
    Add-Result -Name 'F6-滚轮跟手' -Status 'SKIP' -Detail '本轮没跑 C8-滚轮跟手（-Only 筛掉了）'
  }
  else {
    $badFlick = @($flickRows | Where-Object { $_.ratio -lt 0.85 })
    # C8 期间重启过：这一轮的甩轮数据同样不作数，但不是"跳过往过"——
    # 进程都死了，判 FAIL 并把原因写清楚。
    $c8Restart = @($script:restarts | Where-Object { $_.name -like 'C8*' })
    if ($badFlick.Count -gt 0 -and $c8Restart.Count -gt 0) {
      $why = ($c8Restart | ForEach-Object { $_.why }) -join ', '
      Add-Result -Name 'F6-滚轮跟手' -Status 'FAIL' -Detail ("C8 期间进程异常（{0}），甩轮数据不可信：{1}" -f $why, (($badFlick | ForEach-Object { "甩 {0} 格走 {1}/{2}px" -f $_.n, $_.moved, $_.want }) -join '; '))
    }
    elseif ($badFlick.Count -gt 0) {
      Add-Result -Name 'F6-滚轮跟手' -Status 'FAIL' -Detail (($badFlick | ForEach-Object { "甩 {0} 格只走 {1}/{2}px（{3}）" -f $_.n, $_.moved, $_.want, $_.ratio }) -join '; ')
    }
    else {
      $w = ($flickRows | Sort-Object ratio | Select-Object -First 1)
      Add-Result -Name 'F6-滚轮跟手' -Status 'PASS' -Detail ("{0} 甩全部跟上，最差 {1}/{2}px（{3}，下限 0.85）" -f $flickRows.Count, $w.moved, $w.want, $w.ratio)
    }
  }

  # 崩溃日志：本次回归新增段不能出现异常（逐场景已单独核对，这里兜底汇总）
  $crashSeg = Read-NewPart -Path $crash -From $crashStart
  $badCrash = @($crashSeg -split "`r?`n" | Where-Object { $_ -match '\[frame\]|\[zone\]|EXCEPTION|Unhandled' })
  if ($badCrash.Count -eq 0) {
    Add-Result -Name 'F1-无未捕获异常' -Status 'PASS' -Detail 'crash log 干净'
  }
  else {
    Add-Result -Name 'F1-无未捕获异常' -Status 'FAIL' -Detail ("{0} 条：{1}" -f $badCrash.Count, (($badCrash | Select-Object -First 1) -replace '^\S+\s+', ''))
  }

  if (-not $KeepApp) { Stop-App }
}
else {
  Add-Result -Name '4-UI行为' -Status 'SKIP' -Detail '没有 Release 产物或缺 libmpv-2.dll'
}

# ---------------------------------------------------------------- 报告
# -RequireAll：门禁模式下，"没跑 / 被跳过"也是失败——没有证据不能放行。
if ($RequireAll) {
  $requiredPatterns = @(
    'analyze', 'A1-索引服务', 'A2-索引数据', 'A4-启动',
    'F1-进程存活', 'F1-无未捕获异常', 'L1-命令通道', 'L3-截图通道',
    'L2-无重启', 'R1-原生崩溃', 'A7-页面唯一性', 'F4-进页构建'
  )
  if ($Only) {
    # 按场景筛过时，只要求"这次真跑到的东西"：纯滚动段（F3）在 C8 子集里
    # 本来就不存在，要求它等于让快档永远红——那是口径设计错误，不是产品问题。
    $requiredPatterns += $Only
    $requiredPatterns += @('F6-滚轮跟手')
  }
  else {
    $requiredPatterns += @('build', 'unit-tests', 'B*', 'C*', 'D*', 'E*', 'U*', 'P*', 'F3-滚动帧时间')
  }
  foreach ($pat in $requiredPatterns) {
    $rows = @($script:results | Where-Object { $_.name -like $pat })
    if ($rows.Count -eq 0) {
      Add-Result -Name ("必需:{0}" -f $pat) -Status 'FAIL' -Detail '本轮没有这项检查（无证据）'
      continue
    }
    $skipped = @($rows | Where-Object { $_.status -eq 'SKIP' })
    if ($skipped.Count -gt 0) {
      Add-Result -Name ("必需:{0}" -f $pat) -Status 'FAIL' -Detail '这项检查被跳过（SKIP），门禁不放行'
    }
  }
}

$fail = @($script:results | Where-Object { $_.status -eq 'FAIL' })
$pass = @($script:results | Where-Object { $_.status -eq 'PASS' })
$skip = @($script:results | Where-Object { $_.status -eq 'SKIP' })
$flaky = @($script:flaky)
$verdict = 'PASS'
if ($fail.Count -gt 0) { $verdict = 'FAIL' }

$script:results | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $outDir 'result.json') -Encoding utf8

# 偶发的落盘与跨轮历史。门禁（gate.ps1）读 flaky.json 往自己的报告顶部搬一份；
# 历史按轮追加，用来回答「同一个用例连着几轮都在偶发」。
$flakyOut = [pscustomobject]@{
  stamp = $stamp
  items = @($flaky | ForEach-Object { $_.name })
  rows  = $flaky
}
$flakyOut | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $outDir 'flaky.json') -Encoding utf8
$histLine = [pscustomobject]@{ stamp = $stamp; items = @($flaky | ForEach-Object { $_.name }) } | ConvertTo-Json -Compress -Depth 4
# 只给「跑全量」的轮次记历史：-Only 子集轮次（提交档的快跑）本来就不跑单测，
# 把它写进历史会把「连续几轮」冲断，读起来像偶发已经停了。
if (-not $Only) {
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $flakyHistory) | Out-Null
  Add-Content -LiteralPath $flakyHistory -Value $histLine -Encoding utf8
}

$md = [System.Text.StringBuilder]::new()
[void]$md.AppendLine("# Mediary 回归报告 $stamp")
[void]$md.AppendLine('')
[void]$md.AppendLine("结论：**$verdict**（PASS $($pass.Count) / FAIL $($fail.Count) / 偶发 $($flaky.Count) / SKIP $($skip.Count)）")
[void]$md.AppendLine('')
foreach ($l in (Get-RunHeaderLines -End (Get-Date))) { [void]$md.AppendLine($l) }
[void]$md.AppendLine('')

# 「偶发」单独成段，紧跟在结论下面：它不是 PASS，不许混进绿项里悄悄通过。
[void]$md.AppendLine('## 偶发（不是 PASS，也不是 FAIL）')
[void]$md.AppendLine('')
if ($flaky.Count -eq 0) {
  [void]$md.AppendLine('- 本轮没有偶发项。')
}
else {
  [void]$md.AppendLine(("共 **{0}** 项：首次失败、重试后通过（最多 3 次）。性能预算与压测场景不套这一档，红了就是红。" -f $flaky.Count))
  [void]$md.AppendLine('')
  [void]$md.AppendLine('| 用例 | 重试次数 | 首次失败原因 | 连续轮次 |')
  [void]$md.AppendLine('| --- | --- | --- | --- |')
  foreach ($f in $flaky) {
    $streakText = if ($f.streak -ge 2) { "连续 {0} 轮命中" -f $f.streak } else { '本轮首次出现' }
    [void]$md.AppendLine(("| {0} | {1} | {2} | {3} |" -f $f.name, $f.retries, ($f.first -replace '\|', '/'), $streakText))
  }
  $repeat = @($flaky | Where-Object { $_.streak -ge 2 })
  if ($repeat.Count -gt 0) {
    [void]$md.AppendLine('')
    [void]$md.AppendLine(("- **连续多轮命中**：{0}。同一用例连续出现说明它一直在抖，不要当噪声看。" -f `
        (($repeat | ForEach-Object { "{0}（连续 {1} 轮）" -f $_.name, $_.streak }) -join '；')))
  }
}
[void]$md.AppendLine('')
[void]$md.AppendLine('判定口径：PASS / FAIL 两态，外加单列的「偶发」段；进程消失、原生崩溃、画面冻结、截图丢失、指标超线全部 FAIL；偶发只在「单测/回归断言首次失败、重试后通过」时成立，性能预算与压测场景不套；-RequireAll 下 SKIP 也 FAIL。')
[void]$md.AppendLine(("视频预热：截图前等待 VWARM end 共 {0} 次；只错开按快门的时机，不豁免超时、崩溃或冻结。" -f $script:videoWarmWaits))
[void]$md.AppendLine('')
[void]$md.AppendLine('| 场景 | 结果 | 说明 | 重试 |')
[void]$md.AppendLine('| --- | --- | --- | --- |')
foreach ($r in $script:results) {
  [void]$md.AppendLine(("| {0} | {1} | {2} | {3} |" -f $r.name, $r.status, ($r.detail -replace '\|', '/'), $r.retries))
}
[void]$md.AppendLine('')
if ($script:frameDetail -and $script:frameDetail.Count -gt 0) {
  [void]$md.AppendLine('## 帧时间明细（按场景归因，取该场景内最差 p99）')
  [void]$md.AppendLine('')
  [void]$md.AppendLine('| 场景 | p99（判决值） | 最差单帧 | 该帧构建 | 判决帧构建 |')
  [void]$md.AppendLine('| --- | --- | --- | --- | --- |')
  foreach ($f in $script:frameDetail) {
    [void]$md.AppendLine(("| {0} | {1} ms | {2} ms | {3} ms | {4} ms |" -f $f.name, $f.p99, $f.peak, $f.peakBuild, $f.build))
  }
  [void]$md.AppendLine('')
}
[void]$md.AppendLine('行为口径全集见 `test\README.md`；鼠标手感类（拖动/双击/滚轮/右键）见 `test\manual-checklist.md`，需人工过。')
Set-Content -LiteralPath (Join-Path $outDir 'report.md') -Value $md.ToString() -Encoding utf8

Write-Host "`n=== 结果：$verdict ===" -ForegroundColor $(if ($verdict -eq 'FAIL') { 'Red' } else { 'Green' })
if ($flaky.Count -gt 0) {
  Write-Host ("偶发 {0} 项（单列，不算 PASS）：{1}" -f $flaky.Count, (($flaky | ForEach-Object { $_.name }) -join ' / ')) -ForegroundColor Yellow
}
Write-Host "报告：$outDir\report.md"
Exit-RunLock
if ($fail.Count -gt 0) { exit 1 }
exit 0
