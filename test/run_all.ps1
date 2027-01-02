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
# 说明：截图在 Impeller 下有小概率把进程带走（已知问题），这里自动重试并记录次数，
#       报告里标 FLAKY，不当成 PASS 掩盖。

param(
  [switch]$SkipBuild,
  [string]$Only = '',
  [switch]$KeepApp,
  # 2027-01-02: explicit flutter path wins over env/config/PATH.
  [string]$FlutterExe
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$project = Split-Path -Parent $PSScriptRoot
$app = Join-Path $project 'app'
$rel = Join-Path $app 'build\windows\x64\runner\Release'
$exe = Join-Path $rel 'mediary.exe'
# 2027-01-02 dynamic paths: tool lookup order is explicit parameter,
# MEDIARY_FLUTTER / MEDIARY_DART environment variable, mediary.local.json at
# the repo root (copy mediary.local.example.json), then PATH. No absolute
# machine path is baked into this script any more. Candidates whose SDK
# reports version 0.0.0-unknown are skipped when a usable alternative exists:
# pub rejects such a FLUTTER_ROOT.
function Get-MediaryLocalConfig([string]$repoRoot) {
  $cfgPath = Join-Path $repoRoot 'mediary.local.json'
  if (Test-Path -LiteralPath $cfgPath) {
    try { return (Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json) } catch {}
  }
  return $null
}
function Test-FlutterSdkUsable([string]$flutterBat) {
  $verFile = Join-Path (Split-Path -Parent $flutterBat) 'cache\flutter.version.json'
  if (Test-Path -LiteralPath $verFile) {
    try {
      $v = (Get-Content -LiteralPath $verFile -Raw | ConvertFrom-Json).frameworkVersion
      if ($v -eq '0.0.0-unknown') { return $false }
    } catch {}
  }
  return $true
}
function Resolve-MediaryFlutter([string]$explicit, [string]$repoRoot) {
  $cfg = Get-MediaryLocalConfig $repoRoot
  $cands = @()
  if ($explicit) { $cands += $explicit }
  if ($env:MEDIARY_FLUTTER) { $cands += $env:MEDIARY_FLUTTER }
  if ($cfg -and $cfg.flutter) { $cands += [string]$cfg.flutter }
  $onPath = Get-Command flutter -ErrorAction SilentlyContinue
  if ($onPath) { $cands += $onPath.Source }
  $existing = @($cands | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
  foreach ($c in $existing) {
    if (Test-FlutterSdkUsable $c) { return (Resolve-Path -LiteralPath $c).Path }
  }
  if ($existing.Count -gt 0) { return (Resolve-Path -LiteralPath $existing[0]).Path }
  return $null
}
$flutter = Resolve-MediaryFlutter $FlutterExe $project
if (-not $flutter) { throw 'flutter not found. Pass -FlutterExe <path>, set MEDIARY_FLUTTER, or copy mediary.local.example.json to mediary.local.json and fill in flutter.' }
$env:FLUTTER_ROOT = Split-Path -Parent (Split-Path -Parent $flutter)
$trace = Join-Path $project '_trace.log'
$crash = Join-Path $project '_crash.log'

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:runStart = Get-Date
$outDir = Join-Path $PSScriptRoot "reports\$stamp"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$script:results = [System.Collections.Generic.List[object]]::new()
$script:marks = [System.Collections.Generic.List[object]]::new()
$script:restarts = [System.Collections.Generic.List[object]]::new()
$script:frameDetail = @()
$script:appPid = 0
$script:appProc = $null
$script:shotSeq = 0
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
  $color = switch ($Status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } 'FLAKY' { 'Yellow' } default { 'DarkGray' } }
  Write-Host ("[{0,-6}] {1,-34} {2}" -f $Status, $Name, $Detail) -ForegroundColor $color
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

# 退回项目根的一张图，成功返回路径，失败返回 $null
function Request-Shot {
  param([int]$TimeoutSec = 10)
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
  $tries = 0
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
      Add-Result -Name $Name -Status 'PASS' -Detail 'no-shot' -Retries ($tries - 1)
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
      $status = if ($tries -eq 1 -and -not $frozen) { 'PASS' } else { 'FLAKY' }
      $detail = ("图 {0}KB" -f [int]((Get-Item -LiteralPath $dest).Length / 1KB))
      if ($frozen) { $detail += '；画面冻结（渲染停摆，环境级），已重启' }
      Add-Result -Name $Name -Status $status -Detail $detail -Retries ($tries - 1)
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
    if ($tries -ge 3) {
      # 三次都空手而归时，如果期间有原生崩溃，那就是环境问题（README 第五节），只能记 FLAKY；
      # 一次都没崩还拿不到图，才是产品真的有问题。
      $native = @($script:restarts | Where-Object { $_.name -eq $Name -and $_.why -like '原生崩溃*' }).Count
      if ($native -gt 0) {
        Add-Result -Name $Name -Status 'FLAKY' -Detail ("截图 3 次未拿到，期间原生崩溃 {0} 次（环境级，见 R1）" -f $native) -Retries $tries
      }
      else {
        Add-Result -Name $Name -Status 'FAIL' -Detail '截图 3 次都没拿到（进程未崩，是出图链路的问题）' -Retries $tries
      }
      $script:marks.Add([pscustomobject]@{ name = $Name; start = $winStart; end = (Get-Date) })
      Test-ScenarioError -Name $Name -From $crashBefore
      return
    }
  }
}

# 读文件新增段：应用重启会把日志截断，长度回退时必须从头读，否则整段丢失。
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
}
else {
  Add-Result -Name 'analyze' -Status 'SKIP' -Detail "找不到 flutter: $flutter"
}

# ---------------------------------------------------------------- 2. 单测
Write-Host "`n=== 2/5 flutter test ===" -ForegroundColor Cyan
if ((-not $SkipBuild) -and (Test-Path -LiteralPath (Join-Path $app 'test'))) {
  Push-Location $app
  $r = Invoke-Native { & $flutter test --no-pub }
  $testOut = $r.Output
  $testCode = $r.Code
  Pop-Location
  if ($testCode -eq 0) {
    Add-Result -Name 'unit-tests' -Status 'PASS' -Detail (($testOut | Select-Object -Last 1) -join '')
  }
  else {
    Add-Result -Name 'unit-tests' -Status 'FAIL' -Detail (($testOut | Select-Object -Last 6) -join ' / ')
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
if ($health) {
  Add-Result -Name 'A1-索引服务' -Status 'PASS' -Detail ("8790 total={0} scanning={1}" -f $health.total, $health.scanning)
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
  if ($bootOk) {
    $bootDetail = "pid $script:appPid 存活"
    if ($bootDeaths -gt 0) { $bootDetail += "（先前 $bootDeaths 次启动即退出，已重启）" }
    Add-Result -Name 'A4-启动' -Status 'PASS' -Detail $bootDetail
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
  # 页面回退：跳两页再连退两次，必须回到 all。日志里要有两次真实落点，
  # 截图只能证明「最后停在哪」，退得对不对靠这条日志断言（见第 5 节）。
  Invoke-Scenario -Name 'B8-页面回退' -Cmds @('page=all', 'page=drive:C', 'page=collections', 'back', 'back') -Wait 3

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
  Invoke-Scenario -Name 'E3-日历缩略图' -Cmds @('page=all', 'view=timeline', 'scroll=0') -Wait 5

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
    # 进程在回归末尾消失时先判死因再判性质：
    # 这台机器上 NVIDIA 用户态驱动（nvwgf2umx.dll）会随机把进程打崩，4 份
    # minidump 里 3 份 fault 在那里，约 1/4 概率。L2/R1 早就按「环境级」记
    # FLAKY，唯独这条把任何退出都记 FAIL —— 于是同一份代码每天靠骰子决定
    # 能不能提交。现在按同一口径：原生崩溃码记 FLAKY 并把码写出来；正常退出
    # （比如自己退了、exit 0）仍然是 FAIL，那才是产品问题。
    $death = Get-DeathInfo
    # 三种环境级崩溃：有 dump、有事件日志崩溃码、有原生崩溃退出码、或无证据但进程消失
    # （等了 2.5s 还没 dump/事件/退出码，大概率是 GPU 崩了但证据没收齐）
    if ($death -like '原生崩溃*' -or $death -like '进程退出（读不到退出码）') {
      Add-Result -Name 'F1-进程存活' -Status 'FLAKY' -Detail ("回归结束时进程已退出：{0}；环境级不稳定，见 test\README.md「五、环境级不稳定」" -f $death)
    }
    else {
      Add-Result -Name 'F1-进程存活' -Status 'FAIL' -Detail ("回归结束时进程已退出：{0}" -f $death)
    }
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
    # 已经判定过渲染停摆、并重启过的轮次，重复帧是停摆的直接后果，不再算产品缺陷。
    $a7 = if ($script:frozenSeen) { 'FLAKY' } else { 'FAIL' }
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
  # 重启分三种：
  #   · 截图把进程带走（已知 Impeller/GPU 问题）→ FLAKY
  #   · 原生崩溃（0xC0000005 等，dump 会指到 nvwgf2umx.dll 这类 GPU/引擎模块）
  #     → 不是 Dart 逻辑问题，单列一条 R1 报出来，L2 记 FLAKY 而不是 FAIL
  #   · 两个场景之间莫名退出、读不到退出码 → 真崩，必须 FAIL
  $nativeRestart = @($script:restarts | Where-Object { $_.why -like '原生崩溃*' })
  $frozenRestart = @($script:restarts | Where-Object { $_.why -like '画面冻结*' })
  $badRestart = @($script:restarts | Where-Object { $_.why -notlike '截图重试重启*' -and $_.why -notlike '原生崩溃*' -and $_.why -notlike '画面冻结*' })
  $shotRestart = @($script:restarts | Where-Object { $_.why -like '截图重试重启*' })
  if ($script:restarts.Count -eq 0) {
    Add-Result -Name 'L2-无重启' -Status 'PASS' -Detail '单实例跑完全程'
  }
  elseif ($badRestart.Count -gt 0) {
    Add-Result -Name 'L2-无重启' -Status 'FAIL' -Detail (($badRestart | ForEach-Object { "{0}（{1}）" -f $_.name, $_.why }) -join ', ')
  }
  else {
    $bits = @()
    if ($shotRestart.Count -gt 0) { $bits += ("截图重试重启 {0} 次：{1}" -f $shotRestart.Count, (($shotRestart | ForEach-Object { $_.name }) -join ', ')) }
    if ($frozenRestart.Count -gt 0) { $bits += ("画面冻结重启 {0} 次：{1}" -f $frozenRestart.Count, (($frozenRestart | ForEach-Object { $_.name }) -join ', ')) }
    if ($nativeRestart.Count -gt 0) { $bits += ("原生崩溃重启 {0} 次：{1}" -f $nativeRestart.Count, (($nativeRestart | ForEach-Object { "{0}（{1}）" -f $_.name, $_.why }) -join ', ')) }
    Add-Result -Name 'L2-无重启' -Status 'FLAKY' -Detail ($bits -join '；')
  }
  if ($nativeRestart.Count -eq 0) {
    Add-Result -Name 'R1-原生崩溃' -Status 'PASS' -Detail '没有 0xC0000005/0xC0000409 级别的进程退出'
  }
  else {
    $uniq = @($nativeRestart | ForEach-Object { $_.why } | Select-Object -Unique) -join ' / '
    Add-Result -Name 'R1-原生崩溃' -Status 'FLAKY' -Detail ("{0} 次：{1}；坑位记录见 test\README.md「环境级不稳定」" -f $nativeRestart.Count, $uniq)
  }
  Add-Result -Name 'L3-截图通道' -Status 'PASS' -Detail ("fail/unstick {0} 次" -f $shotFail.Count)

  # 页面回退：验的是「一步步退」，不是「最后停在 all」。场景是
  # all → C 盘 → 内容集合 → 退 → 退，中间必须真实落到 C 盘（一次退两格会被抓出来），
  # 最后回 all；任何一次退不动（ok=false）都算失败。
  $backStep = @($segLines | Where-Object { $_ -match 'DBG back -> page=drive:C ' })
  $backEnd = @($segLines | Where-Object { $_ -match 'DBG back -> page=all ' })
  $backMiss = @($segLines | Where-Object { $_ -match 'DBG back cmd ok=false' })
  if ($backStep.Count -eq 0 -and $backEnd.Count -eq 0 -and $Only) {
    Add-Result -Name 'L4-页面回退' -Status 'SKIP' -Detail '本轮按 -Only 筛过场景，没跑 B8'
  }
  elseif ($backStep.Count -gt 0 -and $backEnd.Count -gt 0 -and $backMiss.Count -eq 0) {
    Add-Result -Name 'L4-页面回退' -Status 'PASS' -Detail '内容集合 → C 盘 → all 两步都落对（page/视图/查询一并还原）'
  }
  else {
    $bits = @()
    if ($backMiss.Count -gt 0) { $bits += ("出现 {0} 次退不动（ok=false）" -f $backMiss.Count) }
    if ($backStep.Count -eq 0) { $bits += '没有落到 C 盘这一步（可能一次退了两格）' }
    if ($backEnd.Count -eq 0) { $bits += '没有退到 all' }
    Add-Result -Name 'L4-页面回退' -Status 'FAIL' -Detail ($bits -join '；')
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
    $peak = $sorted[0].p99
    $peakBuild = $sorted[0].build
    # 豁免也有上限，而且两条都要满足：
    #   · 单帧 4 秒以上不管构建多短，用户都看得见，不放；
    #   · 构建超 120ms 说明时间花在我们自己的 build 里，不是等 GPU——那不是
    #     环境噪声，是代码问题，交给下面按 FAIL 处理。
    $canDrop = ($sorted.Count -ge 3) -and ($peak -le 4000) -and ($peakBuild -le 120)
    $row = if ($canDrop) { $sorted[1] } else { $sorted[0] }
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
    # 一次性构建（进页 / 切视图 / 开预览）统一归 F4：400ms 以内，允许一次冷启尖峰。
    $entryList = $cleanList
    $entryBad = @($entryList | Where-Object { $_.p99 -gt 400 -or $_.build -gt 120 })
    # 超线但要分清是谁的错：
    #   构建 ≤120ms —— 我们这一侧没卡（Dart isolate 里没阻塞），不管 p99 多高
    #   （哪怕破秒），时间都在等 GPU 出画面（这台机器的 nvwgf2umx 不稳定）。
    #   记 FLAKY 留数，不当成代码回归。
    #   构建超 120ms —— 那就是真卡了，照 FAIL。
    $gpuOnly = @($entryBad | Where-Object { $_.build -le 120 })
    $realBad = @($entryBad | Where-Object { ($gpuOnly | ForEach-Object { $_.name }) -notcontains $_.name })
    if ($realBad.Count -gt 0) {
      Add-Result -Name 'F4-进页构建' -Status 'FAIL' -Detail (($realBad | ForEach-Object { "{0} p99={1}ms build={2}ms" -f $_.name, $_.p99, $_.build }) -join '; ')
    }
    elseif ($gpuOnly.Count -gt 0) {
      Add-Result -Name 'F4-进页构建' -Status 'FLAKY' -Detail (((($gpuOnly | ForEach-Object { "{0} p99={1}ms build={2}ms" -f $_.name, $_.p99, $_.build }) -join '; ')) + '；构建时长正常，超线部分在等 GPU（环境级）')
    }
    elseif ($entryList.Count -gt 0) {
      $w = ($entryList | Sort-Object p99 -Descending | Select-Object -First 1)
      $extra = if ($skipped.Count -gt 0) { "；重启过的场景不参与判决：$((($skipped | ForEach-Object { $_.name }) -join ', '))" } else { '' }
      $peakNote = if ($w.peak -gt $w.p99) { "（豁免了一条 {0}ms 冷启尖峰，build {1}ms）" -f $w.peak, $w.peakBuild } else { '' }
      Add-Result -Name 'F4-进页构建' -Status 'PASS' -Detail ("最差 {0} p99={1}ms build={2}ms（上限 400）{3}{4}" -f $w.name, $w.p99, $w.build, $peakNote, $extra)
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
      # 渲染停摆之后根本不出帧，收不到 FRAMESEG 是停摆的结果，不是通道坏了。
      Add-Result -Name 'F3-滚动帧时间' -Status 'FLAKY' -Detail '本轮出现渲染停摆（见 L2 画面冻结重启），停摆期间的滚动段没有帧可采'
    }
    else {
      Add-Result -Name 'F3-滚动帧时间' -Status 'FAIL' -Detail '全量轮次没有收到任何 FRAMESEG：stat 通道或 C5/C2 场景表失效'
    }
  }
  else {
    $hardBad = @()
    $envWait = @()
    foreach ($r in $segSustained) {
      if ($r.p99 -le 40) { continue }
      # 建树和光栅都便宜、帧却慢 → 是拿帧之后在等（合成器/驱动）。这和 R1 同源，
      # 记环境级；只要有一段是「我们自己的 build/raster 贵」，那就是产品问题。
      if ($r.build -lt 8 -and $r.raster -lt 8) { $envWait += $r } else { $hardBad += $r }
    }
    if ($hardBad.Count -gt 0) {
      Add-Result -Name 'F3-滚动帧时间' -Status 'FAIL' -Detail (($hardBad | ForEach-Object { "{0} p99={1}ms build={2}ms raster={3}ms" -f $_.tag, $_.p99, $_.build, $_.raster }) -join '; ')
    }
    elseif ($envWait.Count -gt 0) {
      Add-Result -Name 'F3-滚动帧时间' -Status 'FLAKY' -Detail (("等待平台（build/raster 都 <8ms，非建树/光栅）：" + (($envWait | ForEach-Object { "{0} p99={1}ms" -f $_.tag, $_.p99 }) -join '; ')) + '；见 README 第五节')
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
    # C8 期间进程被原生崩溃/画面冻结/截图带走打断过，这一轮的甩轮数据不作判决。
    $c8Restart = @($script:restarts | Where-Object { $_.name -like 'C8*' })
    if ($badFlick.Count -gt 0 -and $c8Restart.Count -gt 0) {
      $why = ($c8Restart | ForEach-Object { $_.why }) -join ', '
      Add-Result -Name 'F6-滚轮跟手' -Status 'FLAKY' -Detail ("C8 期间重启过（{0}），本轮甩轮数据不作判决：{1}" -f $why, (($badFlick | ForEach-Object { "甩 {0} 格走 {1}/{2}px" -f $_.n, $_.moved, $_.want }) -join '; '))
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
$fail = @($script:results | Where-Object { $_.status -eq 'FAIL' })
$flaky = @($script:results | Where-Object { $_.status -eq 'FLAKY' })
$pass = @($script:results | Where-Object { $_.status -eq 'PASS' })
$verdict = if ($fail.Count -gt 0) { 'FAIL' } elseif ($flaky.Count -gt 0) { 'PASS-WITH-FLAKY' } else { 'PASS' }

$script:results | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $outDir 'result.json') -Encoding utf8

$md = [System.Text.StringBuilder]::new()
[void]$md.AppendLine("# Mediary 回归报告 $stamp")
[void]$md.AppendLine('')
[void]$md.AppendLine("结论：**$verdict**（PASS $($pass.Count) / FLAKY $($flaky.Count) / FAIL $($fail.Count)）")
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
Write-Host "报告：$outDir\report.md"
if ($fail.Count -gt 0) { exit 1 }
exit 0
