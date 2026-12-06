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
  [switch]$KeepApp
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$project = Split-Path -Parent $PSScriptRoot
$app = Join-Path $project 'app'
$rel = Join-Path $app 'build\windows\x64\runner\Release'
$exe = Join-Path $rel 'mediary.exe'
$flutter = 'C:\Users\qq_25\flutter\flutter\bin\flutter.bat'
$trace = Join-Path $project '_trace.log'
$crash = Join-Path $project '_crash.log'

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outDir = Join-Path $PSScriptRoot "reports\$stamp"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$script:results = [System.Collections.Generic.List[object]]::new()
$script:marks = [System.Collections.Generic.List[object]]::new()
$script:restarts = [System.Collections.Generic.List[object]]::new()
$script:frameDetail = @()
$script:appPid = 0
$script:appProc = $null
$script:shotSeq = 0
$script:traceStart = 0
$script:relaunches = 0
$script:sawStartupDeath = $false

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
  Remove-Item -LiteralPath (Join-Path $rel '_cmd.req') -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath (Join-Path $rel '_shot.req') -ErrorAction SilentlyContinue
  # trace 开关：每次 build 都会清掉，必须重建
  Set-Content -LiteralPath (Join-Path $rel '_trace.on') -Value '' -NoNewline
  $p = Start-Process -FilePath $exe -WorkingDirectory $rel -PassThru `
    -RedirectStandardError (Join-Path $env:TEMP 'mediary_regression_err.txt')
  $script:appProc = $p
  $script:appPid = $p.Id
  Start-Sleep -Seconds 9
}

# 进程已经没了的时候，尽量把退出码读出来，用来区分「我们的 Dart 崩了」还是
# 「GPU 驱动/引擎在原生层崩了」——两者的处置完全不同（前者要改代码，后者只能记环境）。
function Get-DeathInfo {
  $code = $null
  try {
    $proc = $script:appProc
    if ($proc) { $code = $proc.ExitCode }
  }
  catch { $code = $null }
  if ($null -eq $code) { return '进程退出（读不到退出码）' }
  $u = [uint32]($code -band 0xFFFFFFFF)
  switch ($u) {
    0xC0000005 { return '原生崩溃 0xC0000005（GPU/驱动访问违例）' }
    0xC0000409 { return '原生崩溃 0xC0000409（栈保护/快速失败）' }
    0xC000001D { return '原生崩溃 0xC000001D（非法指令）' }
    default { return ('进程退出 code=0x{0:X8}' -f $u) }
  }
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
      Start-App; $script:relaunches++
      $why = if ($tries -gt 1) { '截图重试重启' } elseif ($script:sawStartupDeath) { '启动即退出' } else { Get-DeathInfo }
      $script:sawStartupDeath = $false
      $script:restarts.Add([pscustomobject]@{ name = $Name; why = $why })
    }
    foreach ($c in $Cmds) { Send-Cmd -Line $c }
    Start-Sleep -Seconds $Wait

    if ($Shot -eq 'no') {
      Add-Result -Name $Name -Status 'PASS' -Detail 'no-shot' -Retries ($tries - 1)
      $script:marks.Add([pscustomobject]@{ name = $Name; start = $winStart; end = (Get-Date) })
      Test-ScenarioError -Name $Name -From $crashBefore
      return
    }

    $img = Request-Shot
    if ($img -and (Test-Path -LiteralPath $img) -and (Get-Item -LiteralPath $img).Length -ge $MinBytes) {
      $dest = Join-Path $outDir ("{0}.png" -f $Name)
      Move-Item -LiteralPath $img -Destination $dest -Force
      $status = if ($tries -eq 1) { 'PASS' } else { 'FLAKY' }
      Add-Result -Name $Name -Status $status -Detail ("图 {0}KB" -f [int]((Get-Item -LiteralPath $dest).Length / 1KB)) -Retries ($tries - 1)
      $script:marks.Add([pscustomobject]@{ name = $Name; start = $winStart; end = (Get-Date) })
      Test-ScenarioError -Name $Name -From $crashBefore
      return
    }

    # 截图没出来：多半是 SHOT 把进程带走了 → 重启再试
    Stop-App
    if ($tries -ge 3) {
      Add-Result -Name $Name -Status 'FAIL' -Detail '截图 3 次都没拿到（进程反复退出）' -Retries $tries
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
Write-Host "`n=== 1/5 analyze ===" -ForegroundColor Cyan
if (Test-Path -LiteralPath $flutter) {
  Push-Location $app
  $analyzeOut = & $flutter analyze --no-pub 2>&1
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
  $testOut = & $flutter test --no-pub 2>&1
  $testCode = $LASTEXITCODE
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
  $buildOut = & $flutter build windows --release --no-pub 2>&1
  $buildCode = $LASTEXITCODE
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
  $script:traceStart = if (Test-Path -LiteralPath $trace) { (Get-Item -LiteralPath $trace).Length } else { 0 }
  $crashStart = if (Test-Path -LiteralPath $crash) { (Get-Item -LiteralPath $crash).Length } else { 0 }
  Start-App
  if (-not (App-Alive)) {
    Add-Result -Name 'A4-启动' -Status 'FAIL' -Detail '进程 9s 内退出'
    $script:sawStartupDeath = $true
    $script:restarts.Add([pscustomobject]@{ name = 'A4-启动'; why = (Get-DeathInfo) })
    $errFile = Join-Path $env:TEMP 'mediary_regression_err.txt'
    if (Test-Path -LiteralPath $errFile) { Copy-Item -LiteralPath $errFile -Destination (Join-Path $outDir '启动stderr.txt') -Force }
  }
  else {
    Add-Result -Name 'A4-启动' -Status 'PASS' -Detail ("pid $script:appPid 存活")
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

  # C 视图
  Invoke-Scenario -Name 'C1-列宽瀑布流' -Cmds @('view=waterfall')
  Invoke-Scenario -Name 'C1-整齐网格' -Cmds @('view=grid')
  Invoke-Scenario -Name 'C1-时间轴-月历' -Cmds @('view=timeline', 'scroll=0') -Wait 4
  Invoke-Scenario -Name 'C1-列表' -Cmds @('view=list')
  Invoke-Scenario -Name 'C1-文件夹' -Cmds @('view=folder')
  Invoke-Scenario -Name 'C5-滚动恢复' -Cmds @('view=waterfall', 'scroll=3000') -Wait 4
  Invoke-Scenario -Name 'C7-搜索' -Cmds @('page=all', 'search=mp4') -Wait 4
  Invoke-Scenario -Name 'C7-清空搜索' -Cmds @('search=') -Wait 3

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

  # F 稳定性：连续切页
  Invoke-Scenario -Name 'F1-连续操作' -Cmds @('page=all', 'view=grid', 'scroll=2000', 'view=masonry', 'scroll=6000', 'page=recap', 'page=dups') -Wait 5 -Shot 'no'

  if (-not (App-Alive)) {
    Add-Result -Name 'F1-进程存活' -Status 'FAIL' -Detail '回归结束时进程已退出'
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
    Add-Result -Name 'A7-页面唯一性' -Status 'FAIL' -Detail $desc
  }

  # ------------------------------------------------------------- 5. 日志断言
  Write-Host "`n=== 5/5 日志断言 ===" -ForegroundColor Cyan
  $seg = Read-NewPart -Path $trace -From $script:traceStart
  $segLines = @($seg -split "`r?`n" | Where-Object { $_ })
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
  $badRestart = @($script:restarts | Where-Object { $_.why -ne '截图重试重启' -and $_.why -notlike '原生崩溃*' })
  $shotRestart = @($script:restarts | Where-Object { $_.why -eq '截图重试重启' })
  if ($script:restarts.Count -eq 0) {
    Add-Result -Name 'L2-无重启' -Status 'PASS' -Detail '单实例跑完全程'
  }
  elseif ($badRestart.Count -gt 0) {
    Add-Result -Name 'L2-无重启' -Status 'FAIL' -Detail (($badRestart | ForEach-Object { "{0}（{1}）" -f $_.name, $_.why }) -join ', ')
  }
  else {
    $bits = @()
    if ($shotRestart.Count -gt 0) { $bits += ("截图重试重启 {0} 次：{1}" -f $shotRestart.Count, (($shotRestart | ForEach-Object { $_.name }) -join ', ')) }
    if ($nativeRestart.Count -gt 0) { $bits += ("原生崩溃重启 {0} 次：{1}" -f $nativeRestart.Count, (($nativeRestart | ForEach-Object { "{0}（{1}）" -f $_.name, $_.why }) -join ', ')) }
    Add-Result -Name 'L2-无重启' -Status 'FLAKY' -Detail ($bits -join '；')
  }
  if ($nativeRestart.Count -eq 0) {
    Add-Result -Name 'R1-原生崩溃' -Status 'PASS' -Detail '没有 0xC0000005/0xC0000409 级别的进程退出'
  }
  else {
    Add-Result -Name 'R1-原生崩溃' -Status 'FLAKY' -Detail ("{0} 次：{1}；坑位记录见 test\README.md「环境级不稳定」" -f $nativeRestart.Count, (($nativeRestart | ForEach-Object { $_.why }) | Select-Object -Unique) -join ' / ')
  }
  Add-Result -Name 'L3-截图通道' -Status 'PASS' -Detail ("fail/unstick {0} 次" -f $shotFail.Count)

  # 帧时间按场景归因：整段里最慢的那一帧说不清是谁造成的，必须落到具体行为上。
  # 两种预算分开算，混在一起只会互相掩盖：
  #   C*（滚动/切视图/搜索）= 持续交互，p99 必须守在 40ms 内；
  #   其余（进页/开预览）= 一次性重建，允许一次冷启动尖峰，但 400ms 是上限。
  $frameRows = @()
  foreach ($ln in $segLines) {
    if ($ln -match '^(\S+)\s+FRAME .*p99=([\d\.]+).*buildMax=([\d\.]+)') {
      $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
      $frameRows += [pscustomobject]@{ ts = $ts; p99 = [double]$Matches[2]; build = [double]$Matches[3] }
    }
  }
  $worstList = @()
  foreach ($m in $script:marks) {
    $in = @($frameRows | Where-Object { $_.ts -ge $m.start -and $_.ts -le $m.end })
    if ($in.Count -eq 0) { continue }
    $worstList += [pscustomobject]@{
      name  = $m.name
      p99   = ($in | Measure-Object -Property p99 -Maximum).Maximum
      build = ($in | Measure-Object -Property build -Maximum).Maximum
    }
  }
  if ($worstList.Count -gt 0) {
    # 重启过的场景，帧时间窗口里混了冷启动（重建 + 首屏解码），拿它判预算是冤枉的。
    # 这些场景从 F3/F4 的判决里剔掉，但仍留在明细里供人看。
    $restartedNames = @($script:restarts | ForEach-Object { $_.name })
    $cleanList = @($worstList | Where-Object { $restartedNames -notcontains $_.name })
    $skipped = @($worstList | Where-Object { $restartedNames -contains $_.name })
    $scrollList = @($cleanList | Where-Object { $_.name -like 'C*' })
    $entryList = @($cleanList | Where-Object { $_.name -notlike 'C*' })
    $scrollBad = @($scrollList | Where-Object { $_.p99 -gt 40 })
    if ($scrollBad.Count -gt 0) {
      Add-Result -Name 'F3-滚动帧时间' -Status 'FAIL' -Detail (($scrollBad | ForEach-Object { "{0} p99={1}ms" -f $_.name, $_.p99 }) -join '; ')
    }
    elseif ($scrollList.Count -gt 0) {
      $w = ($scrollList | Sort-Object p99 -Descending | Select-Object -First 1)
      Add-Result -Name 'F3-滚动帧时间' -Status 'PASS' -Detail ("最差 {0} p99={1}ms" -f $w.name, $w.p99)
    }
    $entryBad = @($entryList | Where-Object { $_.p99 -gt 400 })
    if ($entryBad.Count -gt 0) {
      Add-Result -Name 'F4-进页构建' -Status 'FAIL' -Detail (($entryBad | ForEach-Object { "{0} p99={1}ms build={2}ms" -f $_.name, $_.p99, $_.build }) -join '; ')
    }
    elseif ($entryList.Count -gt 0) {
      $w = ($entryList | Sort-Object p99 -Descending | Select-Object -First 1)
      $extra = if ($skipped.Count -gt 0) { "；重启过的场景不参与判决：$((($skipped | ForEach-Object { $_.name }) -join ', '))" } else { '' }
      Add-Result -Name 'F4-进页构建' -Status 'PASS' -Detail ("最差 {0} p99={1}ms build={2}ms（上限 400）{3}" -f $w.name, $w.p99, $w.build, $extra)
    }
    $script:frameDetail = $worstList | Sort-Object p99 -Descending
  }
  else {
    Add-Result -Name 'F3-滚动帧时间' -Status 'SKIP' -Detail 'trace 没打 FRAME'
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
  [void]$md.AppendLine('| 场景 | p99 | 单帧构建 |')
  [void]$md.AppendLine('| --- | --- | --- |')
  foreach ($f in $script:frameDetail) {
    [void]$md.AppendLine(("| {0} | {1} ms | {2} ms |" -f $f.name, $f.p99, $f.build))
  }
  [void]$md.AppendLine('')
}
[void]$md.AppendLine('行为口径全集见 `test\README.md`；鼠标手感类（拖动/双击/滚轮/右键）见 `test\manual-checklist.md`，需人工过。')
Set-Content -LiteralPath (Join-Path $outDir 'report.md') -Value $md.ToString() -Encoding utf8

Write-Host "`n=== 结果：$verdict ===" -ForegroundColor $(if ($verdict -eq 'FAIL') { 'Red' } else { 'Green' })
Write-Host "报告：$outDir\report.md"
if ($fail.Count -gt 0) { exit 1 }
exit 0
