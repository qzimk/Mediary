# Mediary 压力测试 runner
#
#   用法（PowerShell 5.1 或 pwsh 均可）：
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\stress.ps1
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\stress.ps1 -Profile full
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\stress.ps1 -Only 'S5*'
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\stress.ps1 -RequireAll   # 门禁用
#
# 场景（每个场景都有独立指标与阈值，报告逐场景标红）：
#   S0  冷启动首屏            多次重启：启动→BOOT→首帧、启动后存活
#   S1  拖拽滚动条            scrub 探针：跟手 maxLag / 丢步
#   S2  快速滚动 + 触底       甩轮跟手比例、滚轮泵、滚到底分批加载
#   S3  预览反复开关          图片/视频/PDF/音频循环，每次开关一段
#   S4  扫描并发              /api/rescan 期间打 /api/index + 界面操作
#   S5  中心与视图切换        7 个中心/页面 × 6 种视图，逐次一次进入
#   S6  分组与排序切换        视图重排 + 持久化偏好换排序/分组后重启
#   S7  连续打开预览          卡片连开、连翻、关闭
#   S8  元数据回写            /api/patch 单条重探回写 + 同时滚动
#   S9  窗口缩放与拖拽        SetWindowPos 连续改尺寸/移动
#   S10 磁盘切换              drive:C ↔ drive:E ↔ all
#   S11 侧栏折叠展开          collapse/expand 循环
#   S12 PDF 视频 音频首帧     逐类打开，量首帧构建与"打开失败"
#   S13 长时 soak             混合操作持续 N 秒，量 RSS 漂移
#   S14 内存压力下滚动        另起进程压内存，再拖拽/甩轮
#
# 判定口径（本文件是压测的唯一判定依据）：
#   · 只有 PASS / FAIL 两态。`PASS-WITH-FLAKY` 已删除，FLAKY 这个状态不存在了。
#   · 任何进程消失都判 FAIL：原生崩溃（0xC0000005 / 0xC0000409）不豁免；
#     "读不到退出码、没有 dump、没有事件日志"同样判 FAIL——没有证据不能当通过。
#   · 指标超阈值一律 FAIL：不按 build/raster 占比降级，不豁免"尖峰桶/尖峰段"，
#     不豁免"最差一条"。
#   · 越线复跑（业主 2026-12-26 裁定）：只有「整段平均越线、但没有单帧卡死」的项
#     单独重跑一次，两轮取更好的那轮——帧预算 B 越线但最差桶 p99 / buildMax /
#     rasterMax 都达标；或拖拽丢步率 > 5% 但 maxLag ≤ 20ms（界面跟手）。复跑那轮
#     仍越线就判红；p99 / build / maxLag 越线、崩溃、采样不足一律不给第二次机会。
#   · 每个场景必须有采样证据：帧数为 0、应有分段却没有，都判 FAIL（不是 SKIP）。
#   · -RequireAll（门禁专用）：未运行的场景也判 FAIL，避免"少跑几项就绿"。
#
# 退出码：0 = 全部 PASS；1 = 有 FAIL。

param(
  [ValidateSet('gate', 'quick', 'full')][string]$Profile = 'quick',
  [string]$Only = '',
  [switch]$SkipScan,
  [switch]$KeepApp,
  [switch]$NoRepro,
  [switch]$RequireAll,
  [int]$PreviewCycles = 0,
  [int]$SoakSec = 0,
  [int]$MemPressureGB = 0
)

$ErrorActionPreference = 'Stop'

$project = Split-Path -Parent $PSScriptRoot
$rel = Join-Path $project 'app\build\windows\x64\runner\Release'
$exe = Join-Path $rel 'mediary.exe'
$trace = Join-Path $project '_trace.log'
$crash = Join-Path $project '_crash.log'
$svcBase = 'http://127.0.0.1:8790'

# 单飞锁：同一时刻只允许一个 gate / stress / run_all 在跑（见 test\runlock.ps1）。
# 被 gate 拉起时继承父锁，不重复抢；直接调用时抢不到就 exit 2。
. (Join-Path $PSScriptRoot 'runlock.ps1')
Enter-RunLock -Script 'stress'
Write-RunHeaderConsole
$null = Stop-StrayApp

# ---------------------------------------------------------------- 运行参数
$profiles = @{
  gate = @{
    WarmupSec = 3; SettleSec = 1; StartupRounds = 2
    ScrubRounds = 2; ScrubSegments = 6
    WheelRounds = 2; FlickTicks = 20; PumpTicks = 30
    PreviewCycles = 6; ScanWindowSec = 15
    OpenRounds = 4; SortVariants = 2; ResizeSteps = 3; ViewRounds = 1
    PatchRounds = 4; SoakSec = 25; MemPressureGB = 4
    SoakDriftMax = 0.15
  }
  quick = @{
    WarmupSec = 5; SettleSec = 2; StartupRounds = 3
    ScrubRounds = 3; ScrubSegments = 8
    WheelRounds = 3; FlickTicks = 24; PumpTicks = 40
    PreviewCycles = 10; ScanWindowSec = 25
    OpenRounds = 8; SortVariants = 3; ResizeSteps = 4; ViewRounds = 1
    PatchRounds = 8; SoakSec = 60; MemPressureGB = 4
    SoakDriftMax = 0.15
  }
  full = @{
    WarmupSec = 8; SettleSec = 3; StartupRounds = 5
    ScrubRounds = 6; ScrubSegments = 12
    WheelRounds = 4; FlickTicks = 36; PumpTicks = 70
    PreviewCycles = 20; ScanWindowSec = 60
    OpenRounds = 14; SortVariants = 4; ResizeSteps = 6; ViewRounds = 2
    PatchRounds = 16; SoakSec = 240; MemPressureGB = 6
    SoakDriftMax = 0.15
  }
}
$cfg = $profiles[$Profile]
if ($PreviewCycles -gt 0) { $cfg.PreviewCycles = $PreviewCycles }
if ($SoakSec -gt 0) { $cfg.SoakSec = $SoakSec }
if ($MemPressureGB -gt 0) { $cfg.MemPressureGB = $MemPressureGB }

# ---------------------------------------------------------------- 自动化姿态
#
# 用户裁定（2026-12-19）：压测/门禁拉起实例不许抢前台，姿态定为「置后」——
# runner 在首帧回调里用 SetWindowPos(HWND_BOTTOM, SWP_NOACTIVATE|SWP_SHOWWINDOW)
# 把窗口显示到所有窗口下面：可见（否则拿不到 vsync、帧采样恒为 0）、不激活、
# 也不挡用户的屏幕。子进程继承 MEDIARY_NOACTIVATE，Start-App 不用改。
$env:MEDIARY_NOACTIVATE = '1'

# ---------------------------------------------------------------- 阈值（报告用总表）
$Thresholds = [ordered]@{
  '持续交互帧 p99（FRAMESEG 非 entry 段）' = '≤ 40 ms'
  '一次性操作帧 p99（进入/开关/缩放/切页段）' = '≤ 400 ms'
  '单帧峰值（FRAME 2s 桶最差 p99）' = '≤ 400 ms（S0 首屏另计 ≤ 8000 ms）'
  '单帧 build 峰值' = '≤ 120 ms'
  '帧预算 B（Σ 超标时长 ÷ 场景跨度）' = '≤ 5 %'
  '卡线容差（p99 / B / RSS 峰值这类连续量）' = '阈值 ~ +5% 记 WARN；> +10% 或连续两轮越过 +5% 才判红（布尔项不套）'
  '慢帧占比（>16.7ms 的帧，旧口径）' = '≤ 10 %，仅参考不判定'
  '慢帧/秒（慢帧数 ÷ 场景跨度）' = '仅参考不判定'
  '崩溃 / 进程消失' = '= 0（原生崩溃不豁免；无证据退出也算失败）'
  'RSS 峰值' = '≤ 420 MB（实测峰值 365MB × 1.15；仅峰值口径，2026-12-23 业主授权）'
  'RSS 漂移（热身后同进程）' = '仅记录不判定；soak 段仍看 ≤ 15 %'
  '图片缓存峰值' = '≤ 96 MB'
  '服务 /api/index p99' = '≤ 500 ms'
  '服务 /api/health p99' = '≤ 250 ms'
  '服务 /api/patch p99' = '≤ 2000 ms'
  '服务 5xx / 连接错误' = '= 0'
  '窗口缩放 / 拖拽每步' = '≤ 400 ms，且窗口尺寸真的变了'
  '内存压力下滚动' = 'B ≤ 5 %，持续段 p99 ≤ 40 ms，压力真的建立'
}

# 帧预算：B = Σ max(0, frame.total − 16.7ms) ÷ 场景跨度。
# 场景跨度取该场景 FRAMESEG 的首末时间（中间空档计入分母：空闲本来就是"没在卡"的好时间）。
# 没有分段标记的场景（S13 soak）退回场景墙钟窗口，口径写在每条的说明里。
$FrameBudget = 0.05

# ---------------------------------------------------------------- 卡线容差（2026-12-26 业主批准）
#
# 依据：S2 的持续段 p99 连跑三轮是 39.6 / 41.4 / 40.9ms——极差 4.4%，这就是同一份
# 二进制在这台机器上的噪声地板（见 `test/门禁阈值对标参考.md` 第七点五节）。
# 阈值贴着地板时，单轮判红测到的是抖动，不是回退。
#
# 规则（只作用于连续量：p99 / B / RSS 峰值）：
#   · ≤ 阈值                  → PASS
#   · 阈值 ~ 阈值×1.05         → WARN（噪声带内，不判红）
#   · 阈值×1.05 ~ 阈值×1.10    → 单轮 WARN；上一轮也越过 1.05 带 → FAIL
#   · > 阈值×1.10              → FAIL（真回退，不靠连轮）
# 崩溃 / 进程消失 / 服务 5xx / 采样不足这些布尔项不套容差：1 次就是 1 次。
$BandPct = 0.05
$HardPct = 0.10
$script:bandPrev = @{}
$script:bandNow = @{}
$script:bandFile = Join-Path $PSScriptRoot 'reports\band-streak.json'
$script:historyFile = Join-Path $PSScriptRoot 'reports\frame-history.csv'

function Initialize-Band {
  $script:bandPrev = @{}
  $script:bandNow = @{}
  if (Test-Path -LiteralPath $script:bandFile) {
    try {
      $j = Get-Content -LiteralPath $script:bandFile -Raw -Encoding UTF8 | ConvertFrom-Json
      foreach ($p in $j.PSObject.Properties) { $script:bandPrev[$p.Name] = [bool]$p.Value }
    } catch { $script:bandPrev = @{} }
  }
}

function Save-Band {
  try {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:bandFile) | Out-Null
    ($script:bandNow | ConvertTo-Json -Compress) | Set-Content -LiteralPath $script:bandFile -Encoding UTF8
  } catch {}
}

# 连续量判定：PASS / WARN / FAIL。$Key 要稳定（场景 + 指标名）。
function Get-BandVerdict {
  param([string]$Key, [double]$Value, [double]$Limit)
  if ($Limit -le 0) { return 'PASS' }
  if ($Value -le $Limit) { return 'PASS' }
  if ($Value -gt $Limit * (1 + $HardPct)) {
    $script:bandNow[$Key] = $true
    return 'FAIL'
  }
  if ($Value -gt $Limit * (1 + $BandPct)) {
    $script:bandNow[$Key] = $true
    if ([bool]$script:bandPrev[$Key]) { return 'FAIL' }
    return 'WARN'
  }
  return 'WARN'
}

# ---------------------------------------------------------------- 每场景阈值
# Enter      = 一次性操作段 p99 上限（ms）
# Sustained  = 持续交互段 p99 上限（ms）
# Peak       = 该场景窗口内 FRAME 桶最差 p99 上限（ms）
# Jank       = 慢帧占比（>16.7ms 的帧 ÷ 总帧），只作参考数字输出，不再判定
# ExpectEnter / ExpectSustained = 该场景必须收到对应分段，收不到判 FAIL
$script:ScenarioSpecs = [ordered]@{
  'S0-冷启动首屏'      = @{ Enter = $null; Sustained = $null; Peak = 8000; Jank = 0.10; ExpectEnter = $false; ExpectSustained = $false }
  'S1-拖拽滚动条'      = @{ Enter = $null; Sustained = 40;    Peak = 400;  Jank = 0.10; ExpectEnter = $false; ExpectSustained = $true }
  'S2-快速滚动'        = @{ Enter = $null; Sustained = 40;    Peak = 400;  Jank = 0.10; ExpectEnter = $false; ExpectSustained = $true }
  'S3-预览反复开关'    = @{ Enter = 400;   Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $false }
  'S4-扫描并发'        = @{ Enter = $null; Sustained = 40;    Peak = 400;  Jank = 0.10; ExpectEnter = $false; ExpectSustained = $true }
  'S5-中心与视图切换'  = @{ Enter = 400;   Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $false }
  'S6-分组与排序切换'  = @{ Enter = 400;   Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $false }
  'S7-连续打开预览'    = @{ Enter = 400;   Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $false }
  'S8-元数据回写'      = @{ Enter = 400;   Sustained = 40;    Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $true }
  'S9-窗口缩放与拖拽'  = @{ Enter = 400;   Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $false }
  'S10-磁盘切换'       = @{ Enter = 400;   Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $false }
  'S11-侧栏折叠展开'   = @{ Enter = 400;   Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $false }
  'S12-PDF视频音频首帧' = @{ Enter = 400;  Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $false }
  'S13-长时soak'       = @{ Enter = $null; Sustained = $null; Peak = 400;  Jank = 0.10; ExpectEnter = $false; ExpectSustained = $false }
  'S14-内存压力下滚动' = @{ Enter = 400;   Sustained = 40;    Peak = 400;  Jank = 0.10; ExpectEnter = $true;  ExpectSustained = $true }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:runStart = Get-Date
$outDir = Join-Path $PSScriptRoot "reports\stress-$stamp"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

# ---------------------------------------------------------------- 前台采样
#
# 用户裁定：压测期间 mediary 一次都不许出现在前台。独立进程每 400ms 采一次
# GetForegroundWindow，任何一次命中 mediary 就 FAIL（不是「持续多久」）。
# 采样序列写进报告，便于事后核对时间点。
$fgOut = Join-Path $outDir 'foreground.txt'
$fgStop = Join-Path $outDir 'foreground.stop'
Remove-Item -LiteralPath $fgStop -Force -ErrorAction SilentlyContinue
$psSelf = 'powershell.exe'
if (Get-Command pwsh -ErrorAction SilentlyContinue) { $psSelf = 'pwsh' }
$fgArgs = @('-NoProfile')
if ($psSelf -eq 'powershell.exe') { $fgArgs += @('-ExecutionPolicy', 'Bypass') }
$script:fgProc = Start-Process -FilePath $psSelf -PassThru -WindowStyle Hidden -ArgumentList (@($fgArgs) + @(
  '-File', (Join-Path $PSScriptRoot 'foreground_sampler.ps1'),
  '-Out', $fgOut, '-StopFile', $fgStop, '-IntervalMs', '400'))

function Stop-FgSampler {
  if ($null -eq $script:fgProc) { return }
  try { New-Item -ItemType File -Path $fgStop -Force | Out-Null } catch {}
  for ($i = 0; $i -lt 24; $i++) {
    if ($script:fgProc.HasExited) { break }
    Start-Sleep -Milliseconds 150
  }
  if (-not $script:fgProc.HasExited) { try { $script:fgProc.Kill() } catch {} }
  $script:fgProc = $null
}

function Get-FgVerdict {
  $rows = @()
  if (Test-Path -LiteralPath $fgOut) {
    $rows = @(Get-Content -LiteralPath $fgOut -Encoding UTF8 | Where-Object { $_.Trim().Length -gt 0 })
  }
  # 归因（用户 2026-12-19 裁定）：采样器每行末位带 u / a / -。
  #   a = 命中 mediary 且最近 800ms 没有任何键鼠输入 → 自动化自己抢的，判 FAIL
  #   u = 命中 mediary 但刚有过输入（用户点了托盘/任务栏）→ 记下来，不判红
  $hits = @($rows | Where-Object { $_ -match '\|[^|]*\|mediary\|' })
  $bad = @($hits | Where-Object { $_ -match '\|a$' })
  $user = @($hits | Where-Object { $_ -match '\|u$' })
  return [pscustomobject]@{ total = $rows.Count; bad = $bad; user = $user; hits = $hits; rows = $rows }
}

# ---------------------------------------------------------------- 运行状态
$script:appPid = 0
$script:appProc = $null
$script:appStart = $null
$script:instanceStarts = @()
$script:launchStates = @()
$script:traceSnaps = @()
$script:traceOffset = 0L
$script:traceQueue = New-Object 'System.Collections.Generic.List[string]'

$script:marks = @{}
$script:scenarioCrashes = @{}
$script:crashEvents = @()
# 本轮已宽容的驱动族崩溃次数（上限 1）。见 Test-DriverCrashTolerable。
$script:toleratedCount = 0
$script:memSamples = @()
$script:scrubRows = @()
$script:flickRows = @()
$script:pumpRows = @()
$script:svcSamples = @()
$script:scanSeen = $false
$script:scanStateAtEnd = $null
$script:reproMode = $false
$script:harnessErrors = @()
$script:relaunches = 0
$script:everStarted = $false
$script:allowColdStart = $false
$script:extras = @{}
# 越线复跑：场景名 → 两轮预算与判定取哪轮（见 Invoke-BudgetRetry）。
$script:retries = @{}
$script:retryCount = 0
# 当前正在采样的轮次：main = 正式那一轮，retry = 越线复跑那一轮。
$script:roundTag = 'main'
# 场景前缀（S1/S2…）→ 判定取哪一轮，给逐条样本过滤用。
$script:retryRound = @{}
$script:traceText = ''

# 窗口环境事件（只有最小化 / 不可见）：见 Get-WindowEnv 上面的说明。
# 「被完全遮挡」只计数、不剔除，理由在 Get-WindowEnv 里写清楚了。
$script:envEvents = @()
$script:envOpen = $null
$script:envLast = 'ok'
$script:occludedPolls = 0
$script:hiddenPolls = 0

function Set-Extra([string]$Scenario, [string]$Key, $Value) {
  if (-not $script:extras.ContainsKey($Scenario)) { $script:extras[$Scenario] = @{} }
  $script:extras[$Scenario][$Key] = $Value
}
function Add-Extra([string]$Scenario, [string]$Key, $Delta) {
  if (-not $script:extras.ContainsKey($Scenario)) { $script:extras[$Scenario] = @{} }
  $cur = 0
  if ($script:extras[$Scenario].ContainsKey($Key)) { $cur = $script:extras[$Scenario][$Key] }
  $script:extras[$Scenario][$Key] = ([double]$cur + [double]$Delta)
}

# ---------------------------------------------------------------- 基础工具
function Write-CmdLine([string]$Line) {
  $path = Join-Path $rel '_cmd.req'
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $sent = $false
  for ($try = 0; $try -lt 3 -and -not $sent; $try++) {
    try { [System.IO.File]::WriteAllText($path, "$Line`n", $utf8); $sent = $true }
    catch { Start-Sleep -Milliseconds 120 }
  }
  if (-not $sent) {
    Write-Host ("  [通道] 写不进去：{0}" -f $Line) -ForegroundColor DarkYellow
    return
  }
  if (-not (App-Alive)) { return }
  # 应用每 300ms 轮询一次、读完就删文件。如果不等它消费就写下一条，后一条会
  # 覆盖前一条（文件通道只有一行位置），命令和分段标记都会静默丢失。这里
  # 等到文件被删（=已消费）再返回，最多等 4s。
  # 用 File.Exists 而不是 Test-Path：文件被杀毒/索引器短暂占住时 Test-Path 会抛
  # Access denied，$ErrorActionPreference='Stop' 下会直接把整轮压测带崩
  # （2026-12-17 15:26 那一轮就是挂在 S4）。
  $deadline = (Get-Date).AddSeconds(4)
  while ((Get-Date) -lt $deadline) {
    try { if (-not [System.IO.File]::Exists($path)) { return } } catch { return }
    Start-Sleep -Milliseconds 20
  }
  Write-Host ("  [通道] 命令未被消费：{0}" -f $Line) -ForegroundColor DarkYellow
}

function Send-Cmd([string]$Line, [int]$WaitMs = 380) {
  Write-CmdLine $Line
  Start-Sleep -Milliseconds $WaitMs
  # 每条命令后采一次窗口状态：命令通道贯穿所有场景，这里采样的密度足够把
  # 「最小化 / 被遮挡」的时段框出来（见 Get-WindowEnv）。
  Poll-WindowEnv
}

# 分段标记：用「先清、再操作、再标」把一次操作隔离成独立 FRAMESEG。
# 标记本身要等应用消费命令，所以给足 250ms。
function Mark-Segment([string]$Tag) {
  Write-CmdLine ("stat=seg:{0}" -f $Tag)
  Start-Sleep -Milliseconds 250
  Poll-WindowEnv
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

# 等一份 SCRUBDRAG 汇总（`n=<segs> moves=`）。
#
# 应用侧对拖拽探针做了单飞：同一时刻只跑一份，后到的命令回
# `SCRUBDRAG 未就绪：上一次还在跑`。这里遇到这句就**继续等**，不要再发一条——
# 以前一看到「未就绪」就重发，等于在一条还在跑的探针上再压一条，命令越堆越多、
# 采到的轮次对不上号（现场：16 条命令、6 次实际运行）。
function Wait-ScrubSummary([int]$Segs, [int]$TimeoutSec = 40) {
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    $left = [int][math]::Max(1, ($deadline - (Get-Date)).TotalSeconds)
    $lines = Wait-Trace ("SCRUBDRAG (n={0} moves=|未就绪)" -f $Segs) ([math]::Min(6, $left))
    if ($null -eq $lines) { break }
    $busy = @($lines | Where-Object { $_ -match '上一次还在跑' })
    if ($lines.Count -eq $busy.Count) {
      Start-Sleep -Milliseconds 300
      continue
    }
    return $lines
  }
  return $null
}

function App-Alive {  if ($script:appPid -eq 0) { return $false }
  return [bool](Get-Process -Id $script:appPid -ErrorAction SilentlyContinue)
}

function Stop-App {
  # 等进程真的退干净再拉起下一个实例：GPU 资源没释放完就重启，会把
  # "重启瞬间被带走"混进崩溃统计里，那既不是产品行为也不好复现。
  foreach ($p in @(Get-Process mediary -ErrorAction SilentlyContinue)) {
    try { $p.Kill(); $null = $p.WaitForExit(5000) } catch {}
  }
  Start-Sleep -Milliseconds 1200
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

# 解析 minidump：ExceptionStream(6) + ModuleListStream(4) + ThreadListStream(3)，
# 定位出错模块、故障地址，并检查故障线程的栈上有没有应用 / 引擎帧。
#
# 后者只服务于「驱动族宽容」这一条窄口径（见 Test-DriverCrashTolerable）：
# 只有 nvwgf2umx.dll 内部、近空指针（访存地址 < 64KB）的崩溃才可能被标成
# TOLERATED；调用栈上有没有应用/引擎帧**不作为判据**（实测驱动崩溃栈上必然
# 有 flutter_windows 帧），StackAppFrame 仍然解析并写进证据，但只作旁证。
# 其余一切崩溃照旧判 FAIL。读不到可靠签名时一律不宽容——不猜。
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
      $tid = $null
      $faultAddr = $null
      if ($streams.ContainsKey(6)) {
        $fs.Position = $streams[6][1]
        $tid = [int]$br.ReadUInt32()
        $null = $br.ReadUInt32()
        $c = $br.ReadUInt32()
        $null = $br.ReadUInt32()
        $null = $br.ReadUInt64()
        $addr = $br.ReadUInt64()
        $null = $br.ReadUInt32()   # NumberParameters
        $null = $br.ReadUInt32()   # __unusedAlignment
        # ExceptionInformation[0]：访问违例的访存地址。空指针型 = 很小的值。
        $faultAddr = $br.ReadUInt64()
        $code = ('0x{0:X8}' -f $c)
      }
      $module = $null
      $offset = $null
      $stackApp = $null          # $null = 读不到（不当"没有应用帧"，直接不宽容）
      if ($streams.ContainsKey(4)) {
        $fs.Position = $streams[4][1]
        $count = [int]$br.ReadUInt32()
        $mods = @()
        $named = @()
        for ($i = 0; $i -lt $count; $i++) {
          $base = $br.ReadUInt64()
          $size = [int]$br.ReadUInt32()
          $null = $br.ReadUInt32()
          $null = $br.ReadUInt32()
          $nameRva = [int]$br.ReadUInt32()
          $br.BaseStream.Position += 84
          $mods += [pscustomobject]@{ Base = $base; Size = $size; NameRva = $nameRva; Name = $null }
        }
        # 模块名只对应用 / 引擎两个模块有用；其余只为定位故障地址服务。
        foreach ($m in $mods) {
          if ($m.NameRva -le 0) { continue }
          $mark = $fs.Position
          $fs.Position = $m.NameRva
          $len = [int]$br.ReadUInt32()
          if ($len -gt 0 -and $len -le 1024) {
            $m.Name = [System.IO.Path]::GetFileName([System.Text.Encoding]::Unicode.GetString($br.ReadBytes($len)))
          }
          $fs.Position = $mark
          if ($m.Name -and ($m.Name -ieq 'mediary.exe' -or $m.Name -ieq 'flutter_windows.dll')) {
            $named += $m
          }
        }
        foreach ($m in $mods) {
          if ($null -ne $addr -and $addr -ge $m.Base -and $addr -lt ($m.Base + $m.Size)) {
            $module = $m.Name
            $offset = ('+0x{0:X}' -f ($addr - $m.Base))
            break
          }
        }
        # 故障线程的栈：扫 8 字节对齐的值，命中应用 / 引擎模块范围就说明栈上有
        # 我们自己的帧。宁可多判 FAIL，也不放过从 Dart/引擎调进驱动的崩溃。
        if ($streams.ContainsKey(3) -and $null -ne $tid -and $named.Count -gt 0) {
          $fs.Position = $streams[3][1]
          $nThreads = [int]$br.ReadUInt32()
          $stackStart = [uint64]0
          $stackSize = 0
          $stackRva = 0
          $found = $false
          for ($i = 0; $i -lt $nThreads; $i++) {
            $tId = [int]$br.ReadUInt32()
            $null = $br.ReadUInt32()
            $null = $br.ReadUInt32()
            $null = $br.ReadUInt32()
            $null = $br.ReadUInt64()
            $st = $br.ReadUInt64()
            $ds = [int]$br.ReadUInt32()
            $rv = [int]$br.ReadUInt32()
            $null = $br.ReadUInt32()
            $null = $br.ReadUInt32()
            if ($tId -eq $tid) {
              $stackStart = $st
              $stackSize = $ds
              $stackRva = $rv
              $found = $true
            }
          }
          if ($found -and $stackSize -gt 0) {
            $take = [Math]::Min($stackSize, 262144)
            # 栈的字节可能在两种位置：per-thread 的 RVA，或者（WER 的全内存 dump）
            # Memory64ListStream 里连续存放的一段。第二种情形 Thread.Rva 是 0，
            # 只按第一种读会静默读不到 —— 那样签名就"不可读"，按约定不宽容。
            $pos = -1
            if ($stackRva -gt 0) { $pos = [int64]$stackRva }
            elseif ($streams.ContainsKey(9)) {
              $fs.Position = $streams[9][1]
              $nranges = [int][int64]$br.ReadUInt64()
              $acc = [uint64]$br.ReadUInt64()
              $hitAt = -1
              for ($j = 0; $j -lt $nranges; $j++) {
                $rs = $br.ReadUInt64()
                $rsz = $br.ReadUInt64()
                if ($hitAt -lt 0 -and $stackStart -ge $rs -and $stackStart -lt ($rs + $rsz)) {
                  $hitAt = [int64]($acc + ($stackStart - $rs))
                }
                $acc = $acc + $rsz
              }
              if ($hitAt -ge 0) { $pos = $hitAt }
            }
            if ($pos -ge 0) {
              $fs.Position = $pos
              $buf = $br.ReadBytes($take)
              if ($buf.Length -ge 8) {
                $hit = $false
                for ($p = 0; $p + 8 -le $buf.Length; $p += 8) {
                  $v = [System.BitConverter]::ToUInt64($buf, $p)
                  if ($v -lt 0x10000) { continue }
                  foreach ($m in $named) {
                    if ($v -ge $m.Base -and $v -lt ($m.Base + $m.Size)) { $hit = $true; break }
                  }
                  if ($hit) { break }
                }
                $stackApp = $hit
              }
            }
          }
        }
      }
      return [pscustomobject]@{
        Code = $code; Address = $addr; Module = $module; Offset = $offset
        FaultAddr = $faultAddr; ThreadId = $tid; StackAppFrame = $stackApp
      }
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
  if ($null -eq $code) {
    # WER 异步落盘：等最多 2.5s。收不到证据时的结论是"无证据退出"，
    # 它和原生崩溃一样判 FAIL，不再当环境噪声放行。
    $dump = $null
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
        Text = ("原生崩溃 {0}（{1}{2}，dump {3}）" -f $ec, $mod, $off, $dump.Name)
        Code = $ec; Module = $mod; Dump = $dump.FullName; Native = $true; Evidence = $true
        Fault = $ex; DumpName = $dump.Name
      }
    }
    $ev = Get-RecentCrashEvent
    if ($ev) {
      return [pscustomobject]@{
        Text = ("原生崩溃 $ev（事件日志）"); Code = $ev; Module = '事件日志'; Dump = $null; Native = $true; Evidence = $true
        Fault = $null; DumpName = ''
      }
    }
    return [pscustomobject]@{
      Text = '进程退出（无 dump、无事件日志、读不到退出码）'; Code = '?'; Module = '?'; Dump = $null; Native = $false; Evidence = $false
      Fault = $null; DumpName = ''
    }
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
      Code = $hex; Module = $(if ($mod) { $mod } else { '?' }); Dump = $latest.FullName; Native = $native; Evidence = $true
      Fault = $ex; DumpName = $latest.Name
    }
  }
  return [pscustomobject]@{
    Text = ("{0}{1}" -f $(if ($native) { '原生崩溃 ' } else { '进程退出 ' }), $hex)
    Code = $hex; Module = '?'; Dump = $null; Native = $native; Evidence = $true
    Fault = $null; DumpName = ''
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

  # 拉起姿态留证：窗口应当是「可见、未最小化、前台不是它」。
  # 这一行会被写进报告，用户不需要相信脚本，自己看一眼就知道。
  try {
    Initialize-Win32
    $h = [IntPtr]::Zero
    for ($w = 0; $w -lt 20; $w++) {
      $h = Get-AppWindow
      if ($h -ne [IntPtr]::Zero) { break }
      Start-Sleep -Milliseconds 200
    }
    $fg = [MediaryWin32]::GetForegroundWindow()
    $fgPid = 0
    [void][MediaryWin32]::GetWindowThreadProcessId($fg, [ref]$fgPid)
    $script:launchStates += ('pid={0} hwnd={1} iconic={2} visible={3} fgIsApp={4}' -f `
        $proc.Id, $h, [MediaryWin32]::IsIconic($h), [MediaryWin32]::IsWindowVisible($h), ($fgPid -eq $proc.Id))
  } catch {
    $script:launchStates += ('pid={0} 状态读取失败: {1}' -f $proc.Id, $_.Exception.Message)
  }

  $hit = Wait-Trace 'BOOT pid-start' 20
  if ($null -eq $hit -and -not (App-Alive)) { return $false }
  Start-Sleep -Seconds $cfg.WarmupSec
  # 除 S0 以外，所有场景都要在"热身窗口"（启动后 12s）之外量，否则冷启的
  # 着色器编译/首屏解码会被算进交互预算；同时 Is-Warm 会把这段帧整段丢掉，
  # 短场景会因此变成"没有采样"。这里把等待补足到 12s。
  if (-not $script:allowColdStart) {
    $elapsed = ((Get-Date) - $script:appStart).TotalSeconds
    if ($elapsed -lt 12) { Start-Sleep -Milliseconds ([int]((12 - $elapsed) * 1000)) }
  }
  return (App-Alive)
}

# 驱动族崩溃宽容（用户裁定的窄边界，只此一条）：
#   ① 出错模块是 nvwgf2umx.dll，且故障指令的访存地址落在 0..64KB（近空指针）；
#      —— **不看调用栈**。实测 nvwgf2umx 的崩溃正是引擎调进驱动时炸的，栈上必然
#      有 flutter_windows / mediary.exe 帧，拿"栈上干净"当条件等于把这条宽容废掉。
#   ② 出错模块是 flutter_windows.dll（尤其 +0xF8BE3C 那一族，缩略图管线）→ FAIL；
#   ③ 签名读不到（没有 dump / 解析失败 / 地址不在任何模块内 / 读不到访存地址）→ FAIL。
# 每轮（一次压测运行）最多 1 次；标 TOLERATED，不是 PASS。
function Test-DriverCrashTolerable([object]$Death) {
  if ($script:toleratedCount -ge 1) { return @{ ok = $false; why = '本轮已宽容过 1 次（上限）' } }
  if (-not $Death.Evidence -or -not $Death.Dump) { return @{ ok = $false; why = '签名不可读（没有 dump）' } }
  $f = $Death.Fault
  if (-not $f) { return @{ ok = $false; why = '签名不可读（dump 解析失败）' } }
  if (-not $f.Module) { return @{ ok = $false; why = '签名不可读（故障地址不在任何模块内）' } }
  if ($f.Module -ieq 'flutter_windows.dll') {
    return @{ ok = $false; why = ("出错模块 {0}{1} 属于引擎模块，不宽容" -f $f.Module, $f.Offset) }
  }
  if ($f.Module -ine 'nvwgf2umx.dll') { return @{ ok = $false; why = ("出错模块 {0} 不属于驱动族" -f $f.Module) } }
  if ($f.Code -ne '0xC0000005') { return @{ ok = $false; why = ("异常码 {0} 不是访问违例" -f $f.Code) } }
  if ($null -eq $f.FaultAddr) { return @{ ok = $false; why = '签名不可读（读不到访存地址）' } }
  if ([uint64]$f.FaultAddr -ge 0x10000) { return @{ ok = $false; why = ("访存地址 0x{0:X} 不在近空指针区（<64KB）" -f [uint64]$f.FaultAddr) } }
  $sig = '{0}{1} {2} addr=0x{3:X}' -f $f.Module, $f.Offset, $f.Code, [uint64]$f.FaultAddr
  return @{ ok = $true; why = '驱动族近空指针（按裁定不检查调用栈）'; signature = $sig }
}

function Record-Crash([string]$Scenario) {
  $death = Get-DeathInfo
  $deathPid = $script:appPid
  # 同一个 dump / 同一个 pid 只计一次：崩溃后重启接着跑，后续场景里的 0 帧
  # 不能重复记成新的崩溃。
  foreach ($c in $script:crashEvents) {
    if ($death.Dump -and $c.dump -eq $death.Dump) { return $c }
    if ($deathPid -gt 0 -and [int]$c.pid -eq [int]$deathPid -and -not $death.Dump) { return $c }
  }
  $tol = Test-DriverCrashTolerable $death
  $ev = [pscustomobject]@{
    scenario  = $Scenario
    time      = (Get-Date)
    text      = $death.Text
    code      = $death.Code
    module    = $death.Module
    dump      = $death.Dump
    dumpName  = $death.DumpName
    signature = $(if ($tol.ok) { $tol.signature } else { $death.Module })
    native    = $death.Native
    evidence  = $death.Evidence
    pid       = $deathPid
    tolerated = [bool]$tol.ok
    tolNote   = $tol.why
    phase     = $(if ($script:reproMode) { 'repro' } else { 'main' })
  }
  if ($ev.tolerated) { $script:toleratedCount = $script:toleratedCount + 1 }
  $script:crashEvents += $ev
  if (-not $script:scenarioCrashes.ContainsKey($Scenario)) { $script:scenarioCrashes[$Scenario] = 0 }
  $script:scenarioCrashes[$Scenario] = [int]$script:scenarioCrashes[$Scenario] + 1
  if ($ev.tolerated) {
    Write-Host ("  [崩溃/TOLERATED] {0}：{1} —— {2}（dump {3}，签名 {4}）" -f $Scenario, $death.Text, $tol.why, $death.DumpName, $tol.signature) -ForegroundColor Yellow
  }
  else {
    Write-Host ("  [崩溃/消失] {0}：{1}（不宽容：{2}）" -f $Scenario, $death.Text, $tol.why) -ForegroundColor Red
  }
  return $ev
}

# 确保应用活着；死了就记录并重启。返回是否可用。
# 首次进入场景时应用本来就还没启动，不能记成崩溃。
function Ensure-App([string]$Scenario) {
  if (App-Alive) { return $true }
  $firstStart = (-not $script:everStarted)
  if ($script:appProc -and -not $firstStart) { Record-Crash $Scenario | Out-Null }
  $script:everStarted = $true
  $script:relaunches++
  $ok = Start-App
  if ($ok) {
    # 等库装好再发命令。
    #
    # 之前是「拉起就发 page=all / scroll」：应用刚 BOOT、集合任务还在跑，第一条
    # 交互就把 `COLL` 抢占掉（trace：`COLL retry why=preempted n=205502`），
    # 结果是 `COUNTS done items=0` —— 空网格没有任何帧可采，S3/S4/S5 就报
    # 「帧采样 0 帧」。这一等把「启动退化态」从量测窗口里剔出去；等不到就写
    # 明确的 harness 错误（不是悄悄放过）。
    if (-not (Wait-AppReady 90)) {
      $script:harnessErrors += ("{0}: 拉起后 90s 内没有出现 COUNTS done items>0（库没装好就开测，本场景结论不可用）" -f $Scenario)
    }
  }
  if (-not $ok) {
    if ($script:appProc) { Record-Crash $Scenario | Out-Null }
    $script:appProc = $null
    $script:appPid = 0
    Write-Host ("  [重启失败] {0}" -f $Scenario) -ForegroundColor Red
  }
  return $ok
}

function Wait-AppReady([int]$TimeoutSec = 90) {
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  $lastLine = ''
  while ((Get-Date) -lt $deadline) {
    if (-not (App-Alive)) { return $false }
    try {
      $m = Select-String -Path $trace -Pattern 'COUNTS done items=(\d+)' -ErrorAction SilentlyContinue |
        Select-Object -Last 1
      if ($m) {
        $lastLine = $m.Line
        if ($lastLine -match 'COUNTS done items=(\d+)' -and [int]$Matches[1] -gt 0) { return $true }
      }
    } catch {}
    Start-Sleep -Milliseconds 400
  }
  Write-Host ("  [未就绪] 等库超时 {0}s，最后一行：{1}" -f $TimeoutSec, $lastLine) -ForegroundColor Yellow
  return $false
}

function Sample-Mem([string]$Tag) {
  if ($script:reproMode) { return }
  if (-not (App-Alive)) { return }
  try {
    $proc = Get-Process -Id $script:appPid -ErrorAction Stop
    $script:memSamples += [pscustomobject]@{
      t      = (Get-Date)
      rssMB  = [math]::Round($proc.WorkingSet64 / 1MB, 1)
      privMB = [math]::Round($proc.PrivateMemorySize64 / 1MB, 1)
      pid    = $script:appPid
      tag    = $Tag
    }
  }
  catch {}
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

function Get-P99([object[]]$rows) {
  if ($rows.Count -eq 0) { return 0 }
  $sorted = @($rows | ForEach-Object { $_.ms } | Sort-Object)
  $i = [math]::Ceiling($sorted.Count * 0.99) - 1
  if ($i -lt 0) { $i = 0 }
  if ($i -ge $sorted.Count) { $i = $sorted.Count - 1 }
  return $sorted[$i]
}

# ---------------------------------------------------------------- 窗口操作（S9）
function Initialize-Win32 {
  $exists = [System.Management.Automation.PSTypeName]'MediaryWin32'
  if ($exists.Type) { return }
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class MediaryWin32 {
  [DllImport("user32.dll")]
  public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int X, int Y, int cx, int cy, uint flags);
  [DllImport("user32.dll")]
  public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")]
  public static extern bool IsIconic(IntPtr hWnd);
  [DllImport("user32.dll")]
  public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")]
  public static extern IntPtr GetAncestor(IntPtr hWnd, uint flags);
  [DllImport("user32.dll")]
  public static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")]
  public static extern bool ShowWindow(IntPtr hWnd, int cmd);
  [DllImport("user32.dll")]
  public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")]
  public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll")]
  public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  public static IntPtr FindByPid(uint target) {
    IntPtr found = IntPtr.Zero;
    EnumWindows(delegate(IntPtr h, IntPtr l) {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == target) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
  [StructLayout(LayoutKind.Sequential)]
  public struct POINT { public int X; public int Y; }
}
'@
}

# ---------------------------------------------------------------- 窗口环境状态
#
# 为什么要这个东西：窗口被最小化 / 被别的窗口完全盖住时，Windows 不再给出 vsync，
# 引擎的出帧泵会停（实测最小化时 FPS 0.4–4、采样 0 帧）。这不是产品的行为，
# 但如果不管，压测会把它读成「这段没有帧 = 没有采样」甚至「卡死了」，把用户
# 最小化窗口当成代码缺陷。
#
# 这里每分钟（每次发命令）采一次窗口状态，状态一变就开/闭一条「环境事件」。
# 事件覆盖到的时间段在统计里**整段剔除**，并在报告里单列（起止时间 + 原因）。
# 剔除之后样本不足原有 60% 的场景，结论直接作废（「样本不足、结论不成立」），
# 不允许当 PASS——阈值一个数字都不动，这是排除污染，不是放宽口径。

function Get-WindowEnv {
  $h = Get-AppWindow
  if ($h -eq [IntPtr]::Zero) { return '' }
  Initialize-Win32
  try {
    if ([MediaryWin32]::IsIconic($h)) { return '最小化' }
    # 「不可见」不算环境事件：自动化姿态本身就是隐藏窗口启动（runner 里
    # MEDIARY_NOACTIVATE 走 ShowNoActivate → 不显示），实测隐藏态出帧正常
    # （U1 段 n=246、p50 13ms）。这里只计数。
    if (-not [MediaryWin32]::IsWindowVisible($h)) { $script:hiddenPolls++; return 'ok' }
    $r = New-Object MediaryWin32+RECT
    if (-not [MediaryWin32]::GetWindowRect($h, [ref]$r)) { return 'ok' }
    # 客户区取三个采样点（中心 + 左上 1/4 + 右下 1/4）：三个点都落在别的顶层
    # 窗口上才算「被完全遮挡」。只用中心点会把「工具栏那一角被盖住」误判成遮挡。
    $pts = @(
      @([int](($r.Left + $r.Right) / 2), [int](($r.Top + $r.Bottom) / 2)),
      @([int]($r.Left + ($r.Right - $r.Left) * 0.25), [int]($r.Top + ($r.Bottom - $r.Top) * 0.25)),
      @([int]($r.Left + ($r.Right - $r.Left) * 0.75), [int]($r.Top + ($r.Bottom - $r.Top) * 0.75))
    )
    $covered = 0
    foreach ($pt in $pts) {
      $p = New-Object MediaryWin32+POINT
      $p.X = $pt[0]; $p.Y = $pt[1]
      $w = [MediaryWin32]::WindowFromPoint($p)
      if ($w -eq [IntPtr]::Zero) { continue }
      $root = [MediaryWin32]::GetAncestor($w, 2)
      if ($root -ne $h) { $covered++ }
    }
    if ($covered -ge 3) {
      # 遮挡**不再算环境事件**（2026-12-19 实测改口径）。
      #
      # 姿态实测：窗口被 topmost 全屏窗完全盖死时 FPS 13–31、应用内 toImage
      # 拿到的是换页后的新帧；真正让出帧泵停下来的只有「最小化 / 不可见」。
      # 之前把遮挡也整段剔除，结果门禁里浏览器/终端盖在上面时整轮 0 帧保留，
      # 全部变成「样本不足、结论不成立」——那是把口径用错了，不是有污染。
      # 这里只记数并写进报告备注，不剔除。
      $script:occludedPolls++
      return 'ok'
    }
    return 'ok'
  }
  catch { return '' }
}

function Poll-WindowEnv {
  if ($script:reproMode) { return }
  $st = Get-WindowEnv
  if ([string]::IsNullOrEmpty($st)) { return }
  $now = Get-Date
  if ($st -eq $script:envLast) { return }
  if ($null -ne $script:envOpen) {
    $script:envOpen.to = $now
    $dur = ($script:envOpen.to - $script:envOpen.from).TotalMilliseconds
    # 一闪而过的遮挡（<600ms）不算环境事件：那更可能是一次正常的窗口切换。
    if ($dur -ge 600) { $script:envEvents += $script:envOpen }
    $script:envOpen = $null
  }
  if ($st -ne 'ok') {
    $script:envOpen = [pscustomobject]@{ from = $now; to = $now; reason = $st }
  }
  $script:envLast = $st
}

function Close-WindowEnv {
  if ($null -ne $script:envOpen) {
    $script:envOpen.to = Get-Date
    if (($script:envOpen.to - $script:envOpen.from).TotalMilliseconds -ge 600) {
      $script:envEvents += $script:envOpen
    }
    $script:envOpen = $null
  }
}

# 某个时刻是否落在环境事件里；落在里面就返回原因，否则返回空。
function Get-EnvReasonAt([datetime]$At) {
  foreach ($e in $script:envEvents) {
    if ($At -ge $e.from -and $At -le $e.to) { return $e.reason }
  }
  return ''
}

function Get-AppWindow {
  $p = Get-Process -Id $script:appPid -ErrorAction SilentlyContinue
  if (-not $p) { return [IntPtr]::Zero }
  $p.Refresh()
  $h = $p.MainWindowHandle
  if ($h -ne [IntPtr]::Zero) { return $h }
  # 隐藏窗口（自动化姿态）不算 MainWindow：按 pid 枚举顶层窗口兜住，
  # 否则 S9（缩放/拖动）和窗口状态采样都会读到「没有窗口」。
  try {
    Initialize-Win32
    return [MediaryWin32]::FindByPid([uint32]$script:appPid)
  } catch { return [IntPtr]::Zero }
}

function Get-WindowSize([IntPtr]$H) {
  Initialize-Win32
  $r = New-Object MediaryWin32+RECT
  if ([MediaryWin32]::GetWindowRect($H, [ref]$r)) {
    return [pscustomobject]@{ w = ($r.Right - $r.Left); h = ($r.Bottom - $r.Top); x = $r.Left; y = $r.Top }
  }
  return $null
}

# ---------------------------------------------------------------- 偏好文件（S6）
$script:prefsPath = Join-Path $env:APPDATA 'Mediary\prefs.json'
$script:prefsBackup = $null

function Backup-Prefs {
  if (-not (Test-Path -LiteralPath $script:prefsPath)) { return $false }
  $script:prefsBackup = Get-Content -LiteralPath $script:prefsPath -Raw -Encoding UTF8
  return $true
}

function Restore-Prefs {
  if ($null -eq $script:prefsBackup) { return }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($script:prefsPath, $script:prefsBackup, $utf8)
}

function Set-Prefs {
  param([hashtable]$Patch)
  if (-not (Test-Path -LiteralPath $script:prefsPath)) { return $false }
  try {
    $map = Get-Content -LiteralPath $script:prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $inner = $map.'mediary.prefs.v2' | ConvertFrom-Json
    foreach ($k in $Patch.Keys) {
      if ($null -eq $inner.PSObject.Properties[$k]) { $inner | Add-Member -NotePropertyName $k -NotePropertyValue $Patch[$k] }
      else { $inner.$k = $Patch[$k] }
    }
    $map.'mediary.prefs.v2' = ($inner | ConvertTo-Json -Compress -Depth 8)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($script:prefsPath, ($map | ConvertTo-Json -Depth 6), $utf8)
    return $true
  }
  catch { return $false }
}

# ---------------------------------------------------------------- 内存压力（S14）
function Start-MemPressure([int]$GB) {
  if ($GB -le 0) { return $null }
  $holderScript = Join-Path $env:TEMP 'mediary_mem_holder.ps1'
  $doneFile = Join-Path $env:TEMP 'mediary_mem_holder.done'
  Remove-Item -LiteralPath $doneFile -Force -ErrorAction SilentlyContinue
  # 灌满（或灌到分配不上为止）之后写一个「到位」标记，再长睡保持水位。
  #
  # 为什么要等这个标记：以前只等到 70% 就开量，压力进程还在后台往里灌。机器空
  # 的时候灌 6GB 只要 5.7 秒，看不出来；门禁里前面跑完 S0–S13 再来灌，可用内存
  # 不够，灌了 18 秒还没装满，整个测量窗口都在「系统疯狂换页」的状态里——那一段
  # ffprobe 探一个视频头都要 1.74 秒，UI 线程被抽走 1.5 秒。这时量到的是灌内存，
  # 不是界面滚动。现在先等灌完、再让系统把灌的抖动排掉，然后才开窗口。
  #
  # 分配失败不往外抛：压力进程一崩，整块内存一次性还给系统，后面就变成无压滚动，
  # 比少压一点更失真。它把实际水位写进标记文件，由 runner 记账。
  $body = @'
param([int]$GB, [string]$DoneFile)
$chunks = New-Object System.Collections.ArrayList
$made = 0
try {
  while ($made -lt $GB) {
    $a = [byte[]]::new(536870912)
    for ($i = 0; $i -lt $a.Length; $i += 4096) { $a[$i] = 1 }
    [void]$chunks.Add($a)
    $made += 0.5
  }
} catch {
  # allocation failed: keep the current level (do not die, dying frees it all)
}
[System.IO.File]::WriteAllText($DoneFile, "$made")
Start-Sleep -Seconds 900
'@
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($holderScript, $body, $utf8)
  $p = Start-Process powershell -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $holderScript, $GB, $doneFile) `
    -WindowStyle Hidden -PassThru
  $deadline = (Get-Date).AddSeconds(90)
  while ((Get-Date) -lt $deadline) {
    if (Test-Path -LiteralPath $doneFile) { break }
    $proc = Get-Process -Id $p.Id -ErrorAction SilentlyContinue
    if (-not $proc) { break }
    Start-Sleep -Milliseconds 400
  }
  return $p
}

function Stop-MemPressure($P) {
  if ($null -eq $P) { return }
  Get-Process -Id $P.Id -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------- 场景实现
# 每个场景都通过 Send-Cmd 驱动应用自己的调试通道，不注入系统鼠标。
# 帧证据来自 FRAMESEG：Mark-Segment 先清空缓冲，操作，再标记，得到的段只含
# 这次操作的帧。标签约定：*-enter = 一次性操作段；*-pre / *-idle = 噪声段，
# 不参与判定；其余 = 持续交互段。

function Get-StartupTiming {
  if (-not (Test-Path -LiteralPath $trace)) { return $null }
  $boot = $null
  $firstFrame = $null
  foreach ($l in (Get-Content -LiteralPath $trace -Encoding utf8)) {
    if ($null -eq $boot -and $l -match '^(\d{4}-\d{2}-\d{2}T[\d:\.]+)\s+BOOT ') {
      try { $boot = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture) } catch {}
    }
    if ($null -eq $firstFrame -and $l -match '^(\d{4}-\d{2}-\d{2}T[\d:\.]+)\s+FRAME ') {
      try { $firstFrame = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture) } catch {}
    }
    if ($boot -and $firstFrame) { break }
  }
  if (-not $script:appStart) { return $null }
  $bootMs = $null
  $frameMs = $null
  if ($boot) { $bootMs = ($boot - $script:appStart).TotalMilliseconds }
  if ($firstFrame) { $frameMs = ($firstFrame - $script:appStart).TotalMilliseconds }
  return [pscustomobject]@{ bootMs = $bootMs; firstFrameMs = $frameMs }
}

function Invoke-Step([string]$Prefix, [string]$Key, [string]$Cmd, [int]$WaitMs = 700) {
  Mark-Segment ("{0}-{1}-pre" -f $Prefix, $Key)
  Send-Cmd $Cmd $WaitMs
  Mark-Segment ("{0}-{1}-enter" -f $Prefix, $Key)
  Mark-Segment ("{0}-{1}-idle" -f $Prefix, $Key)
}

function Begin-Scenario([string]$Name) {
  # 复现跑不能覆盖正式窗口：否则场景指标会变成"复现那一轮"的样本，
  # 而那一轮往往更短、还带着崩溃，等于把证据洗掉了。
  if ($script:reproMode) { return (Get-Date) }
  $script:marks[$Name] = [pscustomobject]@{ start = (Get-Date); end = (Get-Date) }
  return $script:marks[$Name].start
}

function End-Scenario([string]$Name, [datetime]$Start) {
  if ($script:reproMode) { return }
  $script:marks[$Name] = [pscustomobject]@{ start = $Start; end = (Get-Date) }
}

function Invoke-S0Startup {
  $name = 'S0-冷启动首屏'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S0] 冷启动首屏（每轮重启，量启动→BOOT→首帧）" -ForegroundColor Cyan
  $start = Begin-Scenario $name
  $framesMs = @()
  $bootsMs = @()
  $bootFail = 0
  $script:allowColdStart = $true
  for ($i = 0; $i -lt [int]$cfg.StartupRounds; $i++) {
    if (-not (Start-App)) {
      Record-Crash $name | Out-Null
      $bootFail++
      continue
    }
    Send-Cmd 'page=all' 500
    Send-Cmd 'view=masonry' 450
    Send-Cmd 'scroll=3000' 450
    Start-Sleep -Seconds 2
    Sample-Mem 'S0'
    $timing = Get-StartupTiming
    if ($timing) {
      if ($null -ne $timing.bootMs) { $bootsMs += [math]::Round($timing.bootMs, 0) }
      if ($null -ne $timing.firstFrameMs) { $framesMs += [math]::Round($timing.firstFrameMs, 0) }
    }
    if (-not (App-Alive)) { Record-Crash $name | Out-Null }
    Stop-App
  }
  $firstMax = 0
  if ($framesMs.Count -gt 0) { $firstMax = ($framesMs | Measure-Object -Maximum).Maximum }
  Set-Extra $name 'bootFail' $bootFail
  Set-Extra $name 'startupRounds' ([int]$cfg.StartupRounds)
  Set-Extra $name 'firstFrameMaxMs' $firstMax
  if ($bootsMs.Count -gt 0) { Set-Extra $name 'bootMaxMs' (($bootsMs | Measure-Object -Maximum).Maximum) }
  if ($framesMs.Count -gt 0) { Set-Extra $name 'firstFrameSamples' $framesMs.Count }
  $script:allowColdStart = $false
  End-Scenario $name $start
}

function Invoke-S1Scrub {
  $name = 'S1-拖拽滚动条'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S1] 大库连续快速拖拽滚动条" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'page=all' 450
  Send-Cmd 'view=masonry' 450
  Send-Cmd 'scroll=0' 900
  Send-Cmd 'stat=seg:S1-pre' 300
  Start-Sleep -Milliseconds 600
  Sample-Mem 'S1-start'

  $rounds = [int]$cfg.ScrubRounds
  $segs = [int]$cfg.ScrubSegments
  for ($r = 0; $r -lt $rounds; $r++) {
    if (-not (App-Alive)) {
      if (-not (Ensure-App $name)) { break }
    }
    $done = $false
    for ($try = 0; $try -lt 3 -and -not $done; $try++) {
      Write-CmdLine ("scrub={0}" -f $segs)
      $hit = Wait-ScrubSummary ([int]$segs)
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
              scen = ($name -split '-')[0]; round = $script:roundTag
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

  # 探针没命中滚动条（moved 全 0）：退化为跳转风暴，至少把大跨度连续滚动压出来。
  $movedSum = 0.0
  foreach ($row in $script:scrubRows) { $movedSum += [math]::Abs($row.moved) }
  if ($movedSum -lt 1) {
    Write-Host "  [S1] scrub 探针未产生位移，退化为 scroll 跳转风暴" -ForegroundColor DarkYellow
    $jumps = @(1200, 3000, 6000, 9000, 12000, 15000, 9000, 6000, 3000, 0)
    foreach ($j in $jumps) { Send-Cmd ("scroll={0}" -f $j) 220; Sample-Mem 'S1-jump' }
  }
  Set-Extra $name 'probeMovedPx' ([int]$movedSum)

  Send-Cmd 'stat=seg:S1-end' 300
  End-Scenario $name $start
}

function Invoke-S2Wheel {
  $name = 'S2-快速滚动'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S2] 快速滚动（连甩 + 滚轮泵 + 滚到底）" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'page=all' 450
  Send-Cmd 'view=masonry' 450
  Send-Cmd 'scroll=0' 900
  Send-Cmd 'stat=seg:S2-pre' 300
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
              scen = ($name -split '-')[0]; round = $script:roundTag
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

  Write-Host "  [S2] 滚到底极端场景" -ForegroundColor DarkCyan
  Send-Cmd 'stat=seg:S2-bottom' 300
  Send-Cmd 'scroll=bottom' 2500
  Start-Sleep -Milliseconds 2500
  # 贴底之后要量「还跟不跟手」，只能反方向（向上）甩：向下甩会被 ScrollPosition
  # 合法夹停，位移恒为 0，那是物理正确不是产品卡住。所以这一段发负数——
  # 改的是探针前提（方向），判据仍是 ratio ≥ 0.85，一行没放松。
  $upTicks = -[int]$flickTicks
  for ($r = 0; $r -lt [Math]::Min([int]$cfg.WheelRounds, 2); $r++) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    $done = $false
    for ($try = 0; $try -lt 3 -and -not $done; $try++) {
      Write-CmdLine ("wheelflick={0}" -f $upTicks)
      $hit = Wait-Trace ("(WHEELFLICK n={0} moved=|WHEELFLICK 未就绪)" -f $upTicks) 20
      if ($null -eq $hit) { continue }
      $summary = @($hit | Where-Object { $_ -match ("WHEELFLICK n={0} moved=" -f $upTicks) })
      if ($summary.Count -eq 0) { Start-Sleep -Milliseconds 1200; continue }
      foreach ($ln in $summary) {
        if ($ln -match 'WHEELFLICK n=(-?\d+) moved=(-?\d+) want=(\d+) ratio=([\d\.]+) lag=(\d+)ms') {
          if (-not $script:reproMode) {
            $script:flickRows += [pscustomobject]@{
              scen = ($name -split '-')[0]; round = $script:roundTag
              n = [int]$Matches[1]; moved = [double]$Matches[2]; want = [double]$Matches[3]
              ratio = [double]$Matches[4]; lag = [int]$Matches[5]
            }
          }
        }
      }
      $done = $true
      Start-Sleep -Milliseconds 200
    }
    Sample-Mem 'S2-bottom'
  }
  Send-Cmd 'stat=seg:S2-bottom-end' 300
  Send-Cmd 'scroll=0' 500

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
              scen = ($name -split '-')[0]; round = $script:roundTag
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
  End-Scenario $name $start
}

function Invoke-S3Preview {
  $name = 'S3-预览反复开关'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S3] 预览反复开关（每次开关各一段）" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'page=all' 450
  Send-Cmd 'scroll=0' 600
  Sample-Mem 'S3-start'

  $kinds = @('image', 'image', 'video', 'image', 'pdf', 'audio')
  $cycles = [int]$cfg.PreviewCycles
  for ($i = 0; $i -lt $cycles; $i++) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    $kind = $kinds[$i % $kinds.Count]
    Mark-Segment ("S3-{0}-pre" -f $i)
    if ($kind -eq 'video') { Send-Cmd 'openvideo' 800 }
    elseif ($kind -eq 'image') { Send-Cmd 'openfirst=image' 550 }
    else { Send-Cmd ("openfirst={0}" -f $kind) 650 }
    Mark-Segment ("S3-{0}-open-enter" -f $i)
    if ($i % 3 -eq 0) {
      Send-Cmd 'step=6' 700
      Mark-Segment ("S3-{0}-step-enter" -f $i)
    }
    Send-Cmd 'close' 400
    Mark-Segment ("S3-{0}-close-enter" -f $i)
    Mark-Segment ("S3-{0}-idle" -f $i)
    Sample-Mem 'S3'
  }
  End-Scenario $name $start
}

function Invoke-S4Scan {
  $name = 'S4-扫描并发'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S4] 索引服务扫描并发" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'page=all' 450
  Send-Cmd 'scroll=0' 600
  Send-Cmd 'stat=seg:S4-pre' 300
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
  End-Scenario $name $start
}

function Invoke-S5Navigation {
  $name = 'S5-中心与视图切换'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S5] 中心与视图切换（逐次一段）" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'close' 250

  $pages = @(
    @('all', 'page=all'),
    @('recap', 'page=recap'),
    @('collections', 'page=collections'),
    @('center-visual', 'page=center:visual'),
    @('center-audio', 'page=center:audio'),
    @('center-other', 'page=center:other'),
    @('favorites', 'page=favorites'),
    @('recent', 'page=recent')
  )
  # 六个老视图 + 表格。表格是 0.1.0.2 新增的第七种排法，走的是同一套虚拟滚动
  # 与「结构变了整片重建」的路径，必须和另外六种一样被切一次——只加覆盖，
  # 阈值不动。
  $views = @('masonry', 'waterfall', 'grid', 'timeline', 'list', 'folder', 'table')
  $rounds = [Math]::Max(1, [int]$cfg.ViewRounds)
  for ($r = 0; $r -lt $rounds; $r++) {
    foreach ($p in $pages) {
      if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
      Invoke-Step 'S5' ("page-" + $p[0]) $p[1] 700
    }
    foreach ($v in $views) {
      if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
      Invoke-Step 'S5' ("view-" + $v) ("view={0}" -f $v) 700
    }
  }
  Send-Cmd 'page=all' 400
  Set-Extra $name 'steps' ([int]$pages.Count + $views.Count)
  End-Scenario $name $start
}

function Count-Trace([string]$Pattern) {
  if (-not (Test-Path -LiteralPath $trace)) { return 0 }
  return @(Select-String -LiteralPath $trace -Pattern $Pattern -ErrorAction SilentlyContinue).Count
}

function Invoke-S6GroupSort {
  $name = 'S6-分组与排序切换'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S6] 分组与排序切换" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'close' 250
  Send-Cmd 'page=all' 500

  # 会话内重排：时间轴（按天分段）/ 文件夹（按目录分组）/ 集合（重新分组）
  # / 密度与集合排法（列数重算）。这些都是「结构变了要整片重建」的路径。
  Invoke-Step 'S6' 'timeline-group' 'view=timeline' 800
  Invoke-Step 'S6' 'folder-group' 'view=folder' 800
  Invoke-Step 'S6' 'list' 'view=list' 700
  Invoke-Step 'S6' 'collections' 'page=collections' 800
  Invoke-Step 'S6' 'colrows-on' 'colrows=1' 700
  Invoke-Step 'S6' 'colrows-off' 'colrows=0' 700
  Invoke-Step 'S6' 'density-0' 'density=0' 700
  Invoke-Step 'S6' 'density-2' 'density=2' 700
  Invoke-Step 'S6' 'density-1' 'density=1' 700
  Invoke-Step 'S6' 'view-masonry' 'view=masonry' 700

  # 排序 / 分组的下拉没有文件命令通道（app\lib 本轮不允许改），只能通过
  # 持久化偏好在启动时生效：换一种排序/分组后重启，量首屏重建。
  # 这是覆盖排序比较器、连续日期分段、分组布局三条代码路径的唯一无侵入方式。
  $variants = @(
    @{ sort = 'modified-asc'; group = $true; groupMode = 'day' },
    @{ sort = 'name-asc'; group = $false; groupMode = 'none' },
    @{ sort = 'attention'; group = $true; groupMode = 'type' },
    @{ sort = 'modified-desc'; group = $true; groupMode = 'folder' }
  )
  $backed = Backup-Prefs
  Set-Extra $name 'prefsBackup' $backed
  Set-Extra $name 'variantsRequested' ([int]$cfg.SortVariants)
  $applied = 0
  if ($backed) {
    try {
      $limit = [Math]::Min([int]$cfg.SortVariants, $variants.Count)
      for ($i = 0; $i -lt $limit; $i++) {
        $v = $variants[$i]
        Stop-App
        $wrote = Set-Prefs @{ sort = $v.sort; group = $v.group; groupMode = $v.groupMode; view = 'masonry' }
        if (-not $wrote) { break }
        if (-not (Start-App)) { Record-Crash $name | Out-Null; continue }
        Send-Cmd 'page=all' 600
        Invoke-Step 'S6' ("sort-{0}" -f $v.sort) 'scroll=0' 800
        Sample-Mem 'S6-sort'
        $applied++
      }
    }
    finally {
      Stop-App
      Restore-Prefs
      $null = Start-App
    }
  }
  Set-Extra $name 'variantsApplied' $applied
  End-Scenario $name $start
}

function Invoke-S7PreviewBurst {
  $name = 'S7-连续打开预览'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S7] 连续打开预览（点卡片 → 翻 → 关）" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'close' 250
  Send-Cmd 'page=all' 450
  Send-Cmd 'scroll=0' 500

  $opens = 0
  $rounds = [int]$cfg.OpenRounds
  for ($i = 0; $i -lt $rounds; $i++) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    Mark-Segment ("S7-{0}-pre" -f $i)
    Send-Cmd 'openfirst=image' 420
    Mark-Segment ("S7-{0}-open-enter" -f $i)
    Send-Cmd 'step=2' 380
    Mark-Segment ("S7-{0}-step-enter" -f $i)
    Send-Cmd 'close' 260
    Mark-Segment ("S7-{0}-close-enter" -f $i)
    Mark-Segment ("S7-{0}-idle" -f $i)
    $opens++
    Sample-Mem 'S7'
  }
  # 选择条（多选）后直接开预览：真实用户的高频路径。
  Invoke-Step 'S7' 'select' 'select=8' 800
  Mark-Segment 'S7-select-open-pre'
  Send-Cmd 'openfirst=image' 450
  Mark-Segment 'S7-select-open-enter'
  Send-Cmd 'close' 300
  Mark-Segment 'S7-select-open-idle'

  Set-Extra $name 'opens' $opens
  Set-Extra $name 'openOk' (Count-Trace 'DBG open image ')
  Set-Extra $name 'openFail' (Count-Trace 'DBG open image: none in')
  End-Scenario $name $start
}

function Invoke-S8MetaWrite {
  $name = 'S8-元数据回写'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S8] 元数据回写（/api/patch + 同时滚动）" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'close' 200
  Send-Cmd 'page=all' 450
  Send-Cmd 'scroll=0' 500

  # 取一批真实图片路径（回写接口只接受索引里登记过的路径）。
  #
  # 不能按「有没有宽高字段」筛：索引接口现在只回 `p/n/d/s/m`，没有 `w`，
  # 之前按 `$f.W` 筛的结果是一条都捞不到（S8 就红在「可用路径 0 条」）。
  # 改成按扩展名判图片，回写接口自己会拒掉它不认识的路径。
  #
  # 也不能只认某一页：索引是按「目录里有什么」排的，某一页可能整页都是
  # html/txt（2026-12-26 实测第 1200 条起 119 个 .html + 1 个 .txt，一张图
  # 都没有），于是「可用路径 0 条」又不是产品问题。这里顺着往后翻，
  # 凑够回写轮数就停，最多翻 8 页——索引长度变了也不会突然红。
  $imgExt = @('.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp', '.heic', '.avif')
  $paths = @()
  $need = [int]$cfg.PatchRounds + 4
  foreach ($off in @(0, 200, 400, 600, 900, 1200, 1800, 2600)) {
    if ($paths.Count -ge $need) { break }
    $r = Invoke-Api ("/api/index?limit=200&offset={0}" -f $off) 'GET' 15
    if (-not $r.ok) { continue }
    try {
      $j = $r.body | ConvertFrom-Json
      foreach ($f in $j.files) {
        if (-not $f.p) { continue }
        if ($imgExt -contains ([System.IO.Path]::GetExtension($f.p).ToLowerInvariant())) { $paths += $f.p }
      }
    }
    catch {}
  }
  Set-Extra $name 'paths' $paths.Count

  Send-Cmd 'stat=seg:S8-pre' 250
  $n = [Math]::Min([int]$cfg.PatchRounds, $paths.Count)
  $okCount = 0
  for ($i = 0; $i -lt $n; $i++) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    $enc = [uri]::EscapeDataString($paths[$i])
    $res = Invoke-Api ("/api/patch?p={0}" -f $enc) 'POST' 20
    if (-not $script:reproMode) {
      $script:svcSamples += [pscustomobject]@{ t = (Get-Date); kind = 'patch'; ms = $res.ms; status = $res.status; ok = $res.ok }
    }
    if ($res.ok) { $okCount++ }
    if ($i % 2 -eq 0) { Send-Cmd ("scroll={0}" -f (Get-Random -Minimum 0 -Maximum 9000)) 220 }
    Sample-Mem 'S8'
  }
  Send-Cmd 'stat=seg:S8' 300

  # 回写后刷新列表：真实用户看到的是「改完元数据，列表/时间轴要跟着变」。
  # 注意不能用「再切一次当前页」当刷新——切到同一个页面不重建，不会产生帧，
  # 分段会变成 n=0（之前就踩过，报成"没收到分段"）。这里先切走再切回。
  Invoke-Step 'S8' 'refresh-out' 'page=recap' 800
  Invoke-Step 'S8' 'refresh' 'page=all' 900
  Set-Extra $name 'patchRounds' $n
  Set-Extra $name 'patchOk' $okCount
  End-Scenario $name $start
}

function Invoke-S9Window {
  $name = 'S9-窗口缩放与拖拽'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S9] 窗口缩放与拖拽" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Initialize-Win32
  $h = Get-AppWindow
  if ($h -eq [IntPtr]::Zero) {
    Set-Extra $name 'windowFound' $false
    End-Scenario $name $start
    return
  }
  Set-Extra $name 'windowFound' $true
  Send-Cmd 'page=all' 400
  Send-Cmd 'view=masonry' 400

  $before = Get-WindowSize $h
  $sizes = @(
    @(1600, 900), @(1180, 760), @(900, 640), @(760, 980), @(1500, 860), @(1440, 900)
  )
  $steps = [Math]::Min([int]$cfg.ResizeSteps, $sizes.Count)
  for ($i = 0; $i -lt $steps; $i++) {
    if (-not (App-Alive)) { break }
    $w = $sizes[$i][0]
    $ht = $sizes[$i][1]
    Mark-Segment ("S9-resize-{0}-pre" -f $i)
    [void][MediaryWin32]::SetWindowPos($h, [IntPtr]::Zero, 0, 0, $w, $ht, 0x0016)
    Start-Sleep -Milliseconds 600
    Mark-Segment ("S9-resize-{0}-enter" -f $i)
    Mark-Segment ("S9-resize-{0}-idle" -f $i)
    Sample-Mem 'S9-resize'
  }
  # 拖拽移动：窗口连续平移，合成器每帧要重画整面墙。
  $dragSteps = [Math]::Max(4, $steps)
  for ($i = 0; $i -lt $dragSteps; $i++) {
    if (-not (App-Alive)) { break }
    Mark-Segment ("S9-drag-{0}-pre" -f $i)
    [void][MediaryWin32]::SetWindowPos($h, [IntPtr]::Zero, (20 + $i * 12), (20 + $i * 8), 0, 0, 0x0015)
    Start-Sleep -Milliseconds 160
    Mark-Segment ("S9-drag-{0}-enter" -f $i)
    Mark-Segment ("S9-drag-{0}-idle" -f $i)
  }
  $after = Get-WindowSize $h
  if ($before -and $after) {
    $changed = ($before.w -ne $after.w) -or ($before.h -ne $after.h)
    Set-Extra $name 'sizeChanged' $changed
    Set-Extra $name 'sizeBefore' ("{0}x{1}" -f $before.w, $before.h)
    Set-Extra $name 'sizeAfter' ("{0}x{1}" -f $after.w, $after.h)
    if ($after.w -gt 0 -and $after.h -gt 0) {
      [void][MediaryWin32]::SetWindowPos($h, [IntPtr]::Zero, $before.x, $before.y, $before.w, $before.h, 0x0014)
    }
  }
  else { Set-Extra $name 'sizeChanged' $false }
  Set-Extra $name 'resizeSteps' $steps
  Set-Extra $name 'dragSteps' $dragSteps
  End-Scenario $name $start
}

function Invoke-S10DriveSwitch {
  $name = 'S10-磁盘切换'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S10] 磁盘切换" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'close' 200

  $letters = @()
  $health = Get-Health
  if ($health -and $health.roots) {
    foreach ($r in $health.roots) {
      if ($r -match '^([A-Za-z]):') { $letters += $Matches[1].ToUpper() }
    }
  }
  if ($letters.Count -eq 0) {
    $letters = @('C', 'E')
    Set-Extra $name 'driveSource' 'fallback'
  }
  else { Set-Extra $name 'driveSource' 'service-roots' }
  Set-Extra $name 'drives' ($letters -join ',')

  for ($round = 0; $round -lt 2; $round++) {
    foreach ($d in $letters) {
      if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
      Invoke-Step 'S10' ("drive-{0}-{1}" -f $d, $round) ("page=drive:{0}" -f $d) 750
    }
    if (-not (App-Alive)) { break }
    Invoke-Step 'S10' ("all-{0}" -f $round) 'page=all' 700
  }
  End-Scenario $name $start
}

function Invoke-S11Sidebar {
  $name = 'S11-侧栏折叠展开'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S11] 侧栏折叠展开" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'page=all' 400
  for ($i = 0; $i -lt 3; $i++) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    Invoke-Step 'S11' ("collapse-{0}" -f $i) 'side=collapse' 650
    Invoke-Step 'S11' ("expand-{0}" -f $i) 'side=expand' 650
  }
  Set-Extra $name 'collapsed' (Count-Trace 'DBG sidebar collapsed')
  Set-Extra $name 'expanded' (Count-Trace 'DBG sidebar expanded')
  End-Scenario $name $start
}

function Invoke-S12FirstFrame {
  $name = 'S12-PDF视频音频首帧'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S12] PDF / 视频 / 音频首帧" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'close' 200
  Send-Cmd 'page=all' 450
  Send-Cmd 'scroll=0' 400

  foreach ($kind in @('pdf', 'video', 'audio')) {
    if (-not (App-Alive)) { if (-not (Ensure-App $name)) { break } }
    # 视频走独立命令 openvideo：debugOpenFirstKind 不支持 'video'（会打 unknown）。
    if ($kind -eq 'video') { Invoke-Step 'S12' $kind 'openvideo' 900 }
    else { Invoke-Step 'S12' $kind ("openfirst={0}" -f $kind) 900 }
    if ($kind -eq 'video') {
      # 视频要真的出画面：多等一会儿，同时采样内存/线程是否还在推进。
      Start-Sleep -Milliseconds 1500
      Sample-Mem 'S12-video'
      Mark-Segment 'S12-video-play-enter'
    }
    Send-Cmd 'close' 350
    Mark-Segment ("S12-{0}-idle" -f $kind)
  }
  Set-Extra $name 'pdfOk' (Count-Trace 'DBG open pdf ')
  Set-Extra $name 'pdfFail' (Count-Trace 'DBG open pdf: none in')
  Set-Extra $name 'videoOk' (Count-Trace 'DBG open video ')
  Set-Extra $name 'videoFail' (Count-Trace 'DBG open video: none in')
  Set-Extra $name 'audioOk' (Count-Trace 'DBG open audio ')
  Set-Extra $name 'audioFail' (Count-Trace 'DBG open audio: none in')
  Set-Extra $name 'unknownKind' (Count-Trace 'DBG open kind=')
  End-Scenario $name $start
}

function Invoke-S13Soak {
  $name = 'S13-长时soak'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S13] 长时 soak（$($cfg.SoakSec)s 混合操作）" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'close' 200
  Send-Cmd 'page=all' 450
  Send-Cmd 'scroll=0' 500

  $target = [int]$cfg.SoakSec
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $i = 0
  while ($sw.Elapsed.TotalSeconds -lt $target) {
    if (-not (App-Alive)) {
      Record-Crash $name | Out-Null
      $null = Ensure-App $name
      break
    }
    $i++
    switch ($i % 7) {
      0 { Send-Cmd 'page=all' 260; Send-Cmd 'scroll=1400' 200 }
      1 { Send-Cmd 'view=grid' 260; Send-Cmd 'view=masonry' 260 }
      2 { Write-CmdLine 'wheelflick=16'; $null = Wait-Trace 'WHEELFLICK n=16 moved=' 6 }
      3 { Send-Cmd 'openfirst=image' 320; Send-Cmd 'close' 220 }
      4 { Send-Cmd 'page=center:visual' 260; Send-Cmd 'page=all' 260 }
      5 { Send-Cmd 'search=mp4' 260; Send-Cmd 'search=' 260 }
      6 { Send-Cmd 'page=drive:C' 260; Send-Cmd 'page=all' 260 }
    }
    # RSS 漂移按「热身后同进程」口径量：前 15 秒是缩略图与图片缓存的预热，
    # 那段涨的是正常缓存不是泄漏。实测同一份代码冷启动量 16.7%、热机量 5.3%，
    # 差别全在起点那一侧（起点 675/769MB，终点都在 790–900MB）。
    # 阈值不动，只是把基准取样点挪到预热之后。
    if ($sw.Elapsed.TotalSeconds -ge 15) { Sample-Mem 'S13' }
  }
  $sw.Stop()
  Set-Extra $name 'targetSec' $target
  Set-Extra $name 'actualSec' ([math]::Round($sw.Elapsed.TotalSeconds, 1))
  Set-Extra $name 'iterations' $i
  End-Scenario $name $start
}

function Invoke-S14MemPressure {
  $name = 'S14-内存压力下滚动'
  if ($Only -and $name -notlike $Only) { return }
  Write-Host "`n[S14] 内存压力下滚动（压力 $($cfg.MemPressureGB)GB）" -ForegroundColor Cyan
  if (-not (Ensure-App $name)) { return }
  $start = Begin-Scenario $name
  Send-Cmd 'close' 200
  Send-Cmd 'page=all' 450
  Send-Cmd 'view=masonry' 400
  Send-Cmd 'scroll=0' 600

  $holder = $null
  $wsGB = 0
  $pushed = 0
  try {
    $fillSw = [Diagnostics.Stopwatch]::StartNew()
    $holder = Start-MemPressure ([int]$cfg.MemPressureGB)
    $fillSw.Stop()
    $madeGB = 0.0
    $doneFile = Join-Path $env:TEMP 'mediary_mem_holder.done'
    if (Test-Path -LiteralPath $doneFile) {
      $madeGB = [double]([string](Get-Content -LiteralPath $doneFile -Raw)).Trim()
    }
    if ($holder) {
      $hp = Get-Process -Id $holder.Id -ErrorAction SilentlyContinue
      if ($hp) { $wsGB = [math]::Round($hp.WorkingSet64 / 1GB, 2) }
    }
    Set-Extra $name 'pressureTargetGB' ([int]$cfg.MemPressureGB)
    Set-Extra $name 'pressureWSGB' $wsGB
    Set-Extra $name 'pressureFillSec' ([math]::Round($fillSw.Elapsed.TotalSeconds, 1))
    if ($madeGB -gt 0) { Set-Extra $name 'pressureMadeGB' $madeGB }
    # 灌内存本身会让整机换页抖动一阵，等它排掉再开窗口：这段抖动属于「压力建立」，
    # 不属于「压力下滚动」，混进来量到的就是系统在换页，不是界面在卡。
    Start-Sleep -Milliseconds 1500

    Mark-Segment 'S14-pre'
    for ($r = 0; $r -lt [int]$cfg.ScrubRounds; $r++) {
      if (-not (App-Alive)) { break }
      Write-CmdLine ("scrub={0}" -f [int]$cfg.ScrubSegments)
      $hit = Wait-ScrubSummary ([int]$cfg.ScrubSegments) 30
      if ($null -eq $hit) { continue }
      foreach ($ln in $hit) {
        if ($ln -match 'SCRUBDRAG n=(\d+) moves=(\d+) maxLag=(\d+) worst=(-?\d+) missed=(\d+) moved=(-?\d+)') {
          $pushed++
        }
      }
      Sample-Mem 'S14-scrub'
    }
    for ($r = 0; $r -lt [int]$cfg.WheelRounds; $r++) {
      if (-not (App-Alive)) { break }
      Write-CmdLine ("wheelflick={0}" -f [int]$cfg.FlickTicks)
      $null = Wait-Trace ("WHEELFLICK n={0} moved=" -f [int]$cfg.FlickTicks) 15
      Start-Sleep -Milliseconds 150
    }
    Send-Cmd 'stat=seg:S14' 300
    Invoke-Step 'S14' 'jump' 'scroll=9000' 900
    Invoke-Step 'S14' 'return' 'scroll=0' 700
  }
  finally {
    Stop-MemPressure $holder
  }
  Set-Extra $name 'scrubRounds' $pushed
  Set-Extra $name 'pressureApplied' ($wsGB -ge ([int]$cfg.MemPressureGB * 0.6))
  End-Scenario $name $start
}

$script:scenarioFuncs = [ordered]@{
  'S0-冷启动首屏'       = { Invoke-S0Startup }
  'S1-拖拽滚动条'       = { Invoke-S1Scrub }
  'S2-快速滚动'         = { Invoke-S2Wheel }
  'S3-预览反复开关'     = { Invoke-S3Preview }
  'S4-扫描并发'         = { Invoke-S4Scan }
  'S5-中心与视图切换'   = { Invoke-S5Navigation }
  'S6-分组与排序切换'   = { Invoke-S6GroupSort }
  'S7-连续打开预览'     = { Invoke-S7PreviewBurst }
  'S8-元数据回写'       = { Invoke-S8MetaWrite }
  'S9-窗口缩放与拖拽'   = { Invoke-S9Window }
  'S10-磁盘切换'        = { Invoke-S10DriveSwitch }
  'S11-侧栏折叠展开'    = { Invoke-S11Sidebar }
  'S12-PDF视频音频首帧' = { Invoke-S12FirstFrame }
  'S13-长时soak'        = { Invoke-S13Soak }
  'S14-内存压力下滚动'  = { Invoke-S14MemPressure }
}

# ---------------------------------------------------------------- 帧证据解析 / 越线复跑
#
# 这几件事都要在主跑循环里就能用（复跑必须在场景刚跑完、机器状态最接近时决定），
# 所以放在主跑之前；正式判定仍然只走后面的 Get-ScenarioData。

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

# 每次调用都重读日志：主跑期间日志只有几百 KB，重读比维护增量状态可靠。
# 返回 FRAME 2s 桶、FRAMESEG 分段、成对 VWARM 窗口（已剔掉启动热身与预热窗口内的桶）。
function Get-FrameEvidence {
  $lines = @()
  foreach ($f in (@($script:traceSnaps) + @($trace))) { $lines += @(Get-RunLines $f) }

  $warmups = @()
  $from = $null
  foreach ($ln in $lines) {
    if ($ln -match '^(\S+)\s+VWARM begin\b') {
      $from = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
    }
    elseif ($ln -match '^(\S+)\s+VWARM end\b' -and $null -ne $from) {
      $to = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
      $warmups += [pscustomobject]@{ from = $from; to = $to }
      $from = $null
    }
  }

  function __inWarm([datetime]$ts) {
    foreach ($w in $warmups) { if ($ts -ge $w.from -and $ts -le $w.to) { return $true } }
    return $false
  }

  $frames = @()
  $segs = @()
  foreach ($ln in $lines) {
    if ($ln -match '^(\S+)\s+FRAME n=(\d+) p50=([\d\.]+) p90=([\d\.]+) p99=([\d\.]+) max=([\d\.]+) jank=(\d+)/(\d+) buildMax=([\d\.]+) rasterMax=([\d\.]+).*?\bsumT=(\d+) over=(\d+)') {
      $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
      if (Is-Warm $ts) { continue }
      if (__inWarm $ts) { continue }
      $frames += [pscustomobject]@{
        ts = $ts; n = [int]$Matches[2]; p99 = [double]$Matches[5]
        jank = [int]$Matches[7]; jankOf = [int]$Matches[8]
        build = [double]$Matches[9]; raster = [double]$Matches[10]
        sumT = [int]$Matches[11]; over = [int]$Matches[12]
      }
    }
    elseif ($ln -match '^(\S+)\s+FRAMESEG tag=(\S+) n=(\d+)') {
      # n=0 的段也要收：那一段里没有帧，只说明「这段时间本来就没要帧」
      # （切到一个静态页面、或者命令刚发完就结算），不是「这个段不存在」。
      $ts = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
      $tag = $Matches[2] -replace '^seg:', ''
      $n = [int]$Matches[3]
      if (Is-Warm $ts) { continue }
      $hasStats = $ln -match 'p50=([\d\.]+) p90=([\d\.]+) p99=([\d\.]+) max=([\d\.]+) buildMax=([\d\.]+) rasterMax=([\d\.]+)'
      $segs += [pscustomobject]@{
        ts = $ts; tag = $tag; n = $n
        p99 = $(if ($hasStats) { [double]$Matches[3] } else { 0.0 })
        build = $(if ($hasStats) { [double]$Matches[5] } else { 0.0 })
        raster = $(if ($hasStats) { [double]$Matches[6] } else { 0.0 })
      }
    }
  }
  return [pscustomobject]@{ frames = $frames; segs = $segs; warmups = $warmups }
}

# 按场景窗口算帧预算，口径与 Get-ScenarioData 一致（窗口取该场景 FRAMESEG 首末、
# 扣掉预热重叠时长）。这里只用来决定「要不要复跑一次」，不是判定口径。
function Get-BudgetProbe([string]$Name) {
  $m = $script:marks[$Name]
  if ($null -eq $m) { return $null }
  $ev = Get-FrameEvidence
  $prefix = ($Name -split '-')[0]
  $seen = @($ev.segs | Where-Object {
      $_.ts -ge $m.start -and $_.ts -le $m.end -and ($_.tag -eq $prefix -or $_.tag.StartsWith($prefix + '-'))
    })
  if ($seen.Count -lt 2) { return $null }
  $winFrom = ($seen | Measure-Object -Minimum ts).Minimum
  $winTo = ($seen | Measure-Object -Maximum ts).Maximum
  $warmMs = 0.0
  foreach ($w in $ev.warmups) {
    $a = if ($w.from -gt $winFrom) { $w.from } else { $winFrom }
    $b = if ($w.to -lt $winTo) { $w.to } else { $winTo }
    if ($b -gt $a) { $warmMs += ($b - $a).TotalMilliseconds }
  }
  $windowMs = ($winTo - $winFrom).TotalMilliseconds - $warmMs
  $fs = @($ev.frames | Where-Object { $_.ts -ge $m.start -and $_.ts -le $m.end })
  $n = 0; $p99Max = 0.0; $buildMax = 0.0; $rasterMax = 0.0
  foreach ($f in $fs) {
    $n += $f.n
    if ($f.p99 -gt $p99Max) { $p99Max = $f.p99 }
    if ($f.build -gt $buildMax) { $buildMax = $f.build }
    if ($f.raster -gt $rasterMax) { $rasterMax = $f.raster }
  }
  $over = 0
  foreach ($f in $ev.frames) { if ($f.ts -ge $winFrom -and $f.ts -le $winTo) { $over += $f.over } }
  $budget = 0.0
  if ($windowMs -gt 0) { $budget = $over / $windowMs }
  return [pscustomobject]@{
    n = $n; p99Max = $p99Max; buildMax = $buildMax; rasterMax = $rasterMax
    overMs = $over; windowMs = $windowMs; budget = $budget
    from = $winFrom; to = $winTo
  }
}

# 某一轮（main / retry）的拖拽采样统计。
function Get-ScrubStats([string]$Round) {
  $moves = 0; $missed = 0; $maxLag = 0; $worst = 0
  foreach ($r in @($script:scrubRows | Where-Object { $_.round -eq $Round })) {
    $moves += [int]$r.moves; $missed += [int]$r.missed
    if ([int]$r.maxLag -gt $maxLag) { $maxLag = [int]$r.maxLag }
    if ([math]::Abs([int]$r.worst) -gt $worst) { $worst = [math]::Abs([int]$r.worst) }
  }
  $ratio = 0.0
  if ($moves -gt 0) { $ratio = $missed / $moves }
  return [pscustomobject]@{ moves = $moves; missed = $missed; missRatio = $ratio; maxLag = $maxLag; worst = $worst }
}

# 越线复跑（业主 2026-12-26 裁定）：只有「整段平均越线、但没有单帧卡死」的项，
# 允许单独重跑一次，两轮取更好的那轮判定；复跑那轮仍越线才判红。
#
# 目前覆盖两类：
#   · 帧预算 B 越线，且最差桶 p99 / buildMax / rasterMax 都达标；
#   · 拖拽丢步率 > 5%，且 maxLag ≤ 20ms（界面确实跟手，只是有些步位移为 0）。
#
# 为什么给这两类：它们在同一份二进制上单跑与连跑能差很多（S7 门禁 7094ms vs
# 单跑 2783ms；S1 丢步 0% / 24% / 32% 三个值都是 432 次移动采出来的），量到的
# 是机器与事件通道状态。反过来，p99 / build 越线、maxLag 越线、崩溃、采样不足
# 一律不给第二次机会，直接按原口径判红。
function Invoke-BudgetRetry([string]$Name) {
  if ($script:reproMode) { return }
  if ($script:retryCount -ge 3) { return }
  $spec = $script:ScenarioSpecs[$Name]
  if ($null -eq $spec) { return }
  $crashed = @($script:crashEvents | Where-Object { $_.scenario -eq $Name -and $_.phase -eq 'main' })
  if ($crashed.Count -gt 0) { return }
  $p1 = Get-BudgetProbe $Name
  if ($null -eq $p1) { return }
  if ([int]$p1.n -lt 30 -or $p1.windowMs -le 0) { return }

  $frameOk = ($p1.budget -le $FrameBudget)
  if (-not $frameOk) {
    # 有单帧卡死（p99 / build 越线）就不给机会
    if ($null -ne $spec.Peak -and $p1.p99Max -gt [double]$spec.Peak) { return }
    if ($p1.buildMax -gt 120) { return }
  }
  $s1 = Get-ScrubStats 'main'
  $scrubOk = ($s1.moves -eq 0) -or ($s1.missRatio -le 0.05)
  if (-not $scrubOk -and $s1.maxLag -gt 20) { return }   # 跟手都不行，是真卡
  if ($frameOk -and $scrubOk) { return }

  $script:retryCount++
  $why = @()
  if (-not $frameOk) { $why += ("帧预算 B={0:P2} 越线（p99={1}ms build={2}ms raster={3}ms 都达标）" -f $p1.budget, $p1.p99Max, $p1.buildMax, $p1.rasterMax) }
  if (-not $scrubOk) { $why += ("拖拽丢步 {0:P1} 越线（maxLag={1}ms worst={2}px，界面跟手）" -f $s1.missRatio, $s1.maxLag, $s1.worst) }
  Write-Host ("  [复跑] {0} {1}，单场景重跑一次" -f $Name, ($why -join '；')) -ForegroundColor DarkYellow
  $firstMark = [pscustomobject]@{ start = $script:marks[$Name].start; end = $script:marks[$Name].end }
  # 拖拽 / 甩轮 / 滚轮泵是逐条累加的采样表（不像帧那样按窗口切），复跑会把两轮
  # 混在一起：第一轮丢步多、第二轮干净，合起来仍判红，复跑就白跑了。所以每条
  # 样本都带上「哪一轮」（round），聚合时只算判定取的那一轮（见 Test-RowRound）。
  $snapExtra = @{}
  if ($script:extras.ContainsKey($Name)) {
    foreach ($ek in $script:extras[$Name].Keys) { $snapExtra[$ek] = $script:extras[$Name][$ek] }
  }
  $script:roundTag = 'retry'
  try {
    if (Ensure-App $Name) { & $script:scenarioFuncs[$Name] }
  }
  catch {
    $script:harnessErrors += ("{0}(retry): {1}" -f $Name, $_.Exception.Message)
    Write-Host ("  [复跑异常] {0}：{1}" -f $Name, $_.Exception.Message) -ForegroundColor Red
  }
  finally { $script:roundTag = 'main' }
  $p2 = Get-BudgetProbe $Name
  $s2 = Get-ScrubStats 'retry'
  # 两轮都过就取预算更低的；只有一轮过就取过的那轮。
  $pass1 = $frameOk -and $scrubOk
  $pass2 = ($null -ne $p2) -and ($p2.budget -le $FrameBudget) -and (($s2.moves -eq 0) -or ($s2.missRatio -le 0.05))
  $chosen = 'retry'
  if ($pass1 -and -not $pass2) { $chosen = 'first' }
  elseif (-not $pass1 -and $pass2) { $chosen = 'retry' }
  elseif ($null -eq $p2 -or ($pass1 -and $pass2 -and $p2.budget -gt $p1.budget)) { $chosen = 'first' }
  if ($chosen -eq 'first') {
    $script:marks[$Name] = $firstMark
    if ($snapExtra.Count -gt 0 -or $script:extras.ContainsKey($Name)) {
      $script:extras[$Name] = @{}
      foreach ($ek in $snapExtra.Keys) { $script:extras[$Name][$ek] = $snapExtra[$ek] }
    }
  }
  $script:retries[$Name] = [pscustomobject]@{ first = $p1; retry = $p2; firstScrub = $s1; retryScrub = $s2; chosen = $chosen; why = ($why -join '；') }
  $script:retryRound[($Name -split '-')[0]] = $chosen
  $bt = if ($null -ne $p2) { ('{0:P2}' -f $p2.budget) } else { '无样本' }
  $st = if ($s2.moves -gt 0) { ('{0:P1}' -f $s2.missRatio) } else { '无样本' }
  Write-Host ("  [复跑] {0} 复跑 B={1} 丢步={2}，判定取{3}" -f $Name, $bt, $st, $(if ($chosen -eq 'first') { '第一轮' } else { '复跑那轮' })) -ForegroundColor DarkYellow
}

# 逐条样本要不要计入：该场景复跑过就只认判定取的那一轮，没复跑过的全认。
# 样本上记的是场景前缀（S1/S2…），不是完整场景名，所以用前缀表查。
function Test-RowRound([object]$Row) {
  $ch = $script:retryRound[$Row.scen]
  if ($null -eq $ch) { return $true }
  if ($ch -eq 'retry') { return ($Row.round -eq 'retry') }
  return ($Row.round -eq 'main')
}

# ---------------------------------------------------------------- 开始
Write-Host "=== Mediary 压力测试 · $Profile · $stamp ===" -ForegroundColor Cyan
Write-Host "报告目录：$outDir" -ForegroundColor DarkGray

if (-not (Test-Path -LiteralPath $exe)) {
  Write-Host "找不到 Release：$exe" -ForegroundColor Red
  Write-Host "先构建：flutter build windows --release（在 app 目录）" -ForegroundColor Yellow
  Exit-RunLock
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
  Write-Host "索引服务不可用：S4/S8 无法判定（门禁下会判 FAIL）。" -ForegroundColor Red
}
else {
  Write-Host ("索引服务：total={0} scanning={1}" -f $health.total, $health.scanning) -ForegroundColor DarkGray
  if ([int]$health.total -le 1000) {
    Write-Host "索引数据不足 1000 条，压测结果没有代表性。" -ForegroundColor Red
  }
}

$skipS4 = $SkipScan -or (-not $health)
if ($skipS4) { Write-Host "本轮跳过 S4（-SkipScan 或服务不可用）" -ForegroundColor DarkYellow }

# ---------- 主跑（顺序固定：S0 先重启，S6 会改偏好并恢复）
# 单个场景里的脚本级异常（IO 抢占、窗口 API 失败等）不能把整轮打死：
# 记下来、继续跑后面的，最后按"没有证据 = FAIL"单独出一条红。
foreach ($k in @($script:scenarioFuncs.Keys)) {
  if ($k -eq 'S4-扫描并发' -and $skipS4) { continue }
  try { & $script:scenarioFuncs[$k] }
  catch {
    $script:harnessErrors += ("{0}: {1}" -f $k, $_.Exception.Message)
    Write-Host ("  [场景异常] {0}：{1}" -f $k, $_.Exception.Message) -ForegroundColor Red
  }
  try { Invoke-BudgetRetry $k }
  catch { Write-Host ("  [复跑异常] {0}：{1}" -f $k, $_.Exception.Message) -ForegroundColor Red }
}

# ---------- 崩溃复现：只用于补证据，不改变判定（崩溃已经是 FAIL）
if (-not $NoRepro) {
  $crashed = @($script:scenarioCrashes.Keys | Where-Object { [int]$script:scenarioCrashes[$_] -gt 0 })
  foreach ($s in $crashed) {
    if (-not $script:scenarioFuncs.Contains($s)) { continue }
    $attempts = 0
    while ([int]$script:scenarioCrashes[$s] -lt 2 -and $attempts -lt 1) {
      $attempts++
      Write-Host ("  [复现] {0} 第 {1} 次重跑…" -f $s, $attempts) -ForegroundColor DarkYellow
      $script:reproMode = $true
      try {
        if (Ensure-App $s) { & $script:scenarioFuncs[$s] }
      }
      catch {
        $script:harnessErrors += ("{0}(repro): {1}" -f $s, $_.Exception.Message)
        Write-Host ("  [复现异常] {0}：{1}" -f $s, $_.Exception.Message) -ForegroundColor Red
      }
      $script:reproMode = $false
    }
  }
}

Sample-Mem 'end'
$aliveAtEnd = App-Alive
if (-not $aliveAtEnd) { Record-Crash '结束' | Out-Null }
$endTime = Get-Date
# 收口：还开着的环境事件（比如最后一段一直最小化）要按结束时间闭合，
# 否则最后那段「没有帧」永远对不上原因。
Close-WindowEnv
if (-not $KeepApp) { Stop-App }

# ---------------------------------------------------------------- 日志分析
$traceFiles = @($script:traceSnaps) + @($trace)
$traceLines = @()
foreach ($f in $traceFiles) { $traceLines += @(Get-RunLines $f) }
$crashLines = @(Get-RunLines $crash)

# 视频预热是产品明确安排的一次性初始化，不属于交互回退（业主 2026-12-26 裁定）。
# 只豁免应用成对打出的 VWARM begin～end；没有 end 的窗口不豁免，避免把「预热
# 再也没结束」洗成一段无限大的合理等待。
$ev = Get-FrameEvidence
$script:videoWarmups = $ev.warmups
$videoWarmMs = 0.0
foreach ($w in $script:videoWarmups) {
  $videoWarmMs += ($w.to - $w.from).TotalMilliseconds
}

function Get-VideoWarmOverlapMs([datetime]$from, [datetime]$to) {
  $ms = 0.0
  foreach ($w in $script:videoWarmups) {
    $a = if ($w.from -gt $from) { $w.from } else { $from }
    $b = if ($w.to -lt $to) { $w.to } else { $to }
    if ($b -gt $a) { $ms += ($b - $a).TotalMilliseconds }
  }
  return $ms
}

$frames = $ev.frames
$segs = $ev.segs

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

# 全局内存 / 纹理
$allRss = @($memRows | ForEach-Object { $_.rss }) + @($script:memSamples | ForEach-Object { $_.rssMB })
$rssPeak = if ($allRss.Count -gt 0) { ($allRss | Measure-Object -Maximum).Maximum } else { 0 }
$cachePeak = 0.0; $cacheEntriesPeak = 0
foreach ($m in $memRows) {
  if ($m.cache -gt $cachePeak) { $cachePeak = $m.cache }
  if ($m.entries -gt $cacheEntriesPeak) { $cacheEntriesPeak = $m.entries }
}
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
$rssDrift = 0
if ($driftBase -and $driftBase -gt 0 -and $null -ne $driftEnd) { $rssDrift = ($driftEnd - $driftBase) / $driftBase }

# ---- 内存：判定口径 = 峰值；漂移比例只作证据 ----
#
# 业主 2026-12-23 明确授权放宽（登记见 docs/UI-全量规则与违规清单.md §10.7）：
# 不再用「热身后同进程漂移 ≤ 25%」判 PASS/FAIL，因为分母取的是最低点，进程越
# 早被系统回收过一页（基线越低），同一个绝对增长会算出越大的比例。
#
# 上限 420MB 的依据：实测峰值 365MB（改前 0.1.1.1）/ 358MB（改后 0.1.2.1），
# 取 365 × 1.15 ≈ 420MB，留约 15% 余量；继续放大到 1536MB 就抓不到泄漏了
# （那档是「进程还没炸」的硬护栏，不是内存判据）。
$rssPeakCapMB = 420
$rssSeries = @($script:memSamples | Sort-Object t | ForEach-Object { [math]::Round([double]$_.rssMB, 1) })
$rssMemSeries = @($memRows | ForEach-Object { [math]::Round([double]$_.rss, 1) })
if ($rssSeries.Count -eq 0) { $rssSeries = $rssMemSeries }
$rssMin = if ($allRss.Count -gt 0) { ($allRss | Measure-Object -Minimum).Minimum } else { 0 }
$rssMaxStep = 0.0; $rssUp = 0; $rssDown = 0
for ($i = 1; $i -lt $rssSeries.Count; $i++) {
  $d = [double]$rssSeries[$i] - [double]$rssSeries[$i - 1]
  if ($d -gt 0) { $rssUp++ } elseif ($d -lt 0) { $rssDown++ }
  if ([math]::Abs($d) -gt $rssMaxStep) { $rssMaxStep = [math]::Abs($d) }
}

$svcIndex = @($script:svcSamples | Where-Object { $_.kind -eq 'index' })
$svcHealth = @($script:svcSamples | Where-Object { $_.kind -eq 'health' })
$svcPatch = @($script:svcSamples | Where-Object { $_.kind -eq 'patch' })
$svcIndexP99 = Get-P99 $svcIndex
$svcHealthP99 = Get-P99 $svcHealth
$svcPatchP99 = Get-P99 $svcPatch
$svcErr = @($script:svcSamples | Where-Object { (-not $_.ok) -or ($_.status -ge 500) }).Count
$svcIndexP50 = 0
if ($svcIndex.Count -gt 0) { $svcIndexP50 = (@($svcIndex | ForEach-Object { $_.ms } | Sort-Object))[[math]::Floor($svcIndex.Count / 2)] }

# 拖拽 / 甩轮 / 滚轮泵
# 复跑过的场景只算判定取的那一轮（Test-RowRound），否则两轮样本会混在一起：
# 第一轮丢步多、复跑那轮干净，合起来仍判红，复跑等于白跑。
$scrubMoves = 0; $scrubMissed = 0; $scrubMaxLag = 0; $scrubMoved = 0.0
foreach ($r in @($script:scrubRows | Where-Object { Test-RowRound $_ })) {
  $scrubMoves += $r.moves; $scrubMissed += $r.missed; $scrubMoved += [math]::Abs($r.moved)
  if ($r.maxLag -gt $scrubMaxLag) { $scrubMaxLag = $r.maxLag }
}
$scrubMissRatio = 0
if ($scrubMoves -gt 0) { $scrubMissRatio = $scrubMissed / $scrubMoves }

$flickRatioMin = 1.0; $flickLagMax = 0
foreach ($r in @($script:flickRows | Where-Object { Test-RowRound $_ })) {
  if ($r.ratio -lt $flickRatioMin) { $flickRatioMin = $r.ratio }
  if ($r.lag -gt $flickLagMax) { $flickLagMax = $r.lag }
}
$pumpMaxLag = 0; $pumpMissed = 0; $pumpMoves = 0
foreach ($r in @($script:pumpRows | Where-Object { Test-RowRound $_ })) {
  if ($r.maxLag -gt $pumpMaxLag) { $pumpMaxLag = $r.maxLag }
  $pumpMissed += $r.missed; $pumpMoves += $r.n
}
$pumpMissRatio = 0
if ($pumpMoves -gt 0) { $pumpMissRatio = $pumpMissed / $pumpMoves }

# 历史 dump 签名（只作证据展示）
$histGroups = @()
$dumpDir = Join-Path $env:LOCALAPPDATA 'CrashDumps'
if (Test-Path -LiteralPath $dumpDir) {
  $hist = @()
  $dumps = @(Get-ChildItem -LiteralPath $dumpDir -Filter 'mediary*.dmp' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 20)
  foreach ($d in $dumps) {
    $ex = Get-DumpException $d.FullName
    if (-not $ex) { continue }
    $mod = if ($ex.Module) { Split-Path -Leaf $ex.Module } else { '未知模块' }
    $hist += [pscustomobject]@{ time = $d.LastWriteTime; code = $ex.Code; module = $mod; name = $d.Name }
  }
  foreach ($g in @($hist | Group-Object { "{0}|{1}" -f $_.code, $_.module })) {
    $first = $g.Group[0]
    $histGroups += [pscustomobject]@{
      code = $first.code; module = $first.module; count = $g.Count
      last = ($g.Group | Sort-Object time -Descending | Select-Object -First 1).time
    }
  }
}

# ---------------------------------------------------------------- 逐场景指标
function Get-ScenarioData([string]$Name) {
  $m = $script:marks[$Name]
  $spec = $script:ScenarioSpecs[$Name]
  if ($null -eq $m) {
    return [pscustomobject]@{
      name = $Name; ran = $false
      frames = [pscustomobject]@{
        n = 0; p99Max = 0; buildMax = 0; rasterMax = 0; jankFrames = 0; jankRatio = 0
        overMs = 0; windowMs = 0; windowSrc = ''; budget = 0; slowPerSec = 0
        rawN = 0; keptN = 0; envDroppedN = 0; envSegDropped = 0
        inconclusive = $false; envNote = ''; envReasons = @()
      }
      enter = $null; sustained = $null
      enterCount = 0; sustainCount = 0
      crashes = [pscustomobject]@{ count = 0; native = 0; noEvidence = 0; tolerated = 0; fatal = 0; text = '' }
      mem = [pscustomobject]@{ peakMB = 0; startMB = 0; endMB = 0; drift = 0 }
      extra = [pscustomobject]@{}
    }
  }
  $prefix = ($Name -split '-')[0]
  $fsAll = @($frames | Where-Object { $_.ts -ge $m.start -and $_.ts -le $m.end })
  # 环境事件剔除：窗口最小化 / 不可见 / 被完全遮挡的时段里出帧泵是停的，
  # 那段「没有帧」不是产品行为，把它算进统计只会得出错误结论。这里整段剔除，
  # 并在报告里单列（起止时间 + 原因）。阈值不动。
  $fs = @()
  foreach ($f in $fsAll) { if (-not (Get-EnvReasonAt $f.ts)) { $fs += $f } }
  $rawTotal = 0
  foreach ($f in $fsAll) { $rawTotal += $f.n }
  $envDroppedN = $rawTotal
  foreach ($f in $fs) { $envDroppedN -= $f.n }
  $envReasons = @()
  foreach ($e in $script:envEvents) {
    if ($e.to -ge $m.start -and $e.from -le $m.end) { $envReasons += $e }
  }
  $p99Max = 0.0; $buildMax = 0.0; $rasterMax = 0.0; $jank = 0; $total = 0
  foreach ($f in $fs) {
    if ($f.p99 -gt $p99Max) { $p99Max = $f.p99 }
    if ($f.build -gt $buildMax) { $buildMax = $f.build }
    if ($f.raster -gt $rasterMax) { $rasterMax = $f.raster }
    $jank += $f.jank; $total += $f.n
  }
  $jankRatio = 0
  if ($total -gt 0) { $jankRatio = $jank / $total }

  # 剔除后样本够不够：不足原有 60% 就作废这条结论（不当 PASS）。
  $inconclusive = $false
  $envNote = ''
  if ($envReasons.Count -gt 0) {
    if ($rawTotal -eq 0) {
      $inconclusive = $true
      $envNote = '该场景一帧都没采到，且时间窗落在环境事件里'
    }
    elseif ($total -lt [math]::Floor($rawTotal * 0.6)) {
      $inconclusive = $true
      $envNote = ('剔除环境段后只剩 {0}/{1} 帧（{2:P0} < 60%）' -f $total, $rawTotal, ($total / $rawTotal))
    }
  }

  $seenAll = @($segs | Where-Object { $_.ts -ge $m.start -and $_.ts -le $m.end -and ($_.tag -eq $prefix -or $_.tag.StartsWith($prefix + '-')) })
  $seen = @()
  $envSegDropped = 0
  foreach ($sg in $seenAll) {
    if (Get-EnvReasonAt $sg.ts) { $envSegDropped++; continue }
    $seen += $sg
  }

  # 帧预算：分子分母必须同一个窗口——场景跨度取该场景 FRAMESEG 首末（含中间空档，
  # 空闲不算卡），没有分段标记的场景（S13 soak）退回场景墙钟窗口。
  $winFrom = $m.start
  $winTo = $m.end
  $windowSrc = 'wall'
  if ($seen.Count -ge 2) {
    $winFrom = ($seen | Measure-Object -Minimum ts).Minimum
    $winTo = ($seen | Measure-Object -Maximum ts).Maximum
    $windowSrc = 'seg'
  }
  $warmMs = Get-VideoWarmOverlapMs $winFrom $winTo
  # 分子已经删掉预热窗口里的桶，分母也要扣同一段时间；只删分子会把分母
  # 留着，等于用「预热让界面没卡」去冲低其他操作的预算。
  $windowMs = ($winTo - $winFrom).TotalMilliseconds - $warmMs
  $overMs = 0
  $jankWin = 0
  foreach ($f in $frames) {
    if ($f.ts -ge $winFrom -and $f.ts -le $winTo) { $overMs += $f.over; $jankWin += $f.jank }
  }
  $budget = 0.0
  $slowPerSec = 0.0
  if ($windowMs -gt 0) {
    $budget = $overMs / $windowMs
    $slowPerSec = $jankWin / ($windowMs / 1000.0)
  }
  $enter = @($seen | Where-Object { $_.tag -like '*-enter' })
  $sustain = @($seen | Where-Object { $_.tag -notlike '*-enter' -and $_.tag -notlike '*-pre' -and $_.tag -notlike '*-idle' })
  $enterWorst = $null
  foreach ($s in $enter) { if ($null -eq $enterWorst -or $s.p99 -gt $enterWorst.p99) { $enterWorst = $s } }
  $sustainWorst = $null
  foreach ($s in $sustain) { if ($null -eq $sustainWorst -or $s.p99 -gt $sustainWorst.p99) { $sustainWorst = $s } }

  $crashes = @($script:crashEvents | Where-Object { $_.scenario -eq $Name -and $_.phase -eq 'main' })
  $cNative = @($crashes | Where-Object { $_.native }).Count
  $cNoEv = @($crashes | Where-Object { -not $_.evidence }).Count
  $cTol = @($crashes | Where-Object { $_.tolerated }).Count
  $cText = (@($crashes | ForEach-Object { $_.text }) -join '；')

  # 内存：同窗口、同 pid 的首末样本
  $ms = @($script:memSamples | Where-Object { $_.t -ge $m.start -and $_.t -le $m.end })
  $memPeak = 0.0; $memStart = 0.0; $memEnd = 0.0; $memDrift = 0.0
  if ($ms.Count -gt 0) {
    $grp = $ms | Group-Object pid | Sort-Object Count -Descending | Select-Object -First 1
    $rows = @($grp.Group)
    $memPeak = ($rows | ForEach-Object { $_.rssMB } | Measure-Object -Maximum).Maximum
    $memStart = $rows[0].rssMB
    $memEnd = $rows[$rows.Count - 1].rssMB
    if ($memStart -gt 0) { $memDrift = ($memEnd - $memStart) / $memStart }
  }

  $extra = [pscustomobject]@{}
  if ($script:extras.ContainsKey($Name)) {
    $h = @{}
    foreach ($k in $script:extras[$Name].Keys) { $h[$k] = $script:extras[$Name][$k] }
    $extra = [pscustomobject]$h
  }

  return [pscustomobject]@{
    name = $Name; ran = $true
    frames = [pscustomobject]@{
      n = $total; p99Max = $p99Max; buildMax = $buildMax; rasterMax = $rasterMax
      jankFrames = $jank; jankRatio = $jankRatio
      overMs = $overMs; windowMs = $windowMs; windowSrc = $windowSrc
      budget = $budget; slowPerSec = $slowPerSec
      rawN = $rawTotal; keptN = $total; envDroppedN = $envDroppedN
      envSegDropped = $envSegDropped; inconclusive = $inconclusive
      envNote = $envNote; envReasons = $envReasons
    }
    enter = $enterWorst
    sustained = $sustainWorst
    enterCount = $enter.Count
    sustainCount = $sustain.Count
    crashes = [pscustomobject]@{ count = $crashes.Count; native = $cNative; noEvidence = $cNoEv; tolerated = $cTol; fatal = ($crashes.Count - $cTol); text = $cText }
    mem = [pscustomobject]@{ peakMB = $memPeak; startMB = $memStart; endMB = $memEnd; drift = $memDrift }
    extra = $extra
  }
}

$data = [pscustomobject]@{
  stamp      = $stamp
  profile    = $Profile
  requireAll = [bool]$RequireAll
  startedAt  = $script:runStart.ToString('o')
  endedAt    = $endTime.ToString('o')
  indexTotal = $(if ($health) { $health.total } else { $null })
  started    = $false
  scenarios  = @()
  crashes    = $script:crashEvents
  harnessErrors = $script:harnessErrors
  histGroups = $histGroups
  service    = [pscustomobject]@{
    indexP50 = $svcIndexP50; indexP99 = $svcIndexP99; healthP99 = $svcHealthP99
    patchP99 = $svcPatchP99; errors = $svcErr; requests = $script:svcSamples.Count
    scanOverlap = $script:scanSeen; p0 = $svcIndex.Count
  }
  metrics    = [pscustomobject]@{
    rssPeakMB = $rssPeak; rssDrift = $rssDrift; rssDriftPid = $driftPid
    rssMinMB = $rssMin; rssEndMB = $driftEnd; rssPeakCapMB = $rssPeakCapMB
    rssSeries = $rssSeries; rssMemSeries = $rssMemSeries
    rssMaxStep = $rssMaxStep; rssUp = $rssUp; rssDown = $rssDown
    imgCachePeakMB = $cachePeak; imgCacheEntriesPeak = $cacheEntriesPeak
    decodePeakPerSec = $decodePeak; decodeTotal = $decodeTotal
    scrubMaxLag = $scrubMaxLag; scrubMissRatio = $scrubMissRatio; scrubMoves = $scrubMoves; scrubMoved = $scrubMoved
    flickRatioMin = $flickRatioMin; flickLagMax = $flickLagMax
    pumpMaxLag = $pumpMaxLag; pumpMissRatio = $pumpMissRatio; pumpMoves = $pumpMoves
    slowFrames = $slowCount; stalls = $stallCount; rasterSpikes = $rasterCount
    relaunches = $script:relaunches
    flickCount = @($script:flickRows).Count
    framesTotal = $frames.Count
    videoWarmWindows = @($script:videoWarmups).Count
    videoWarmMs = $videoWarmMs
    frameRetries = @($script:retries.Keys).Count
  }
}

$scenarios = @()
foreach ($k in @($script:ScenarioSpecs.Keys)) {
  $scenarios += Get-ScenarioData $k
}
$data.scenarios = $scenarios

# ---------------------------------------------------------------- 判定
function Invoke-Evaluate([object]$Data) {
  Initialize-Band
  $checks = New-Object System.Collections.ArrayList
  $add = {
    param([string]$Scope, [string]$Name, [string]$Status, [string]$Detail)
    [void]$checks.Add([pscustomobject]@{ scope = $Scope; name = $Name; status = $Status; detail = $Detail })
  }

  $m = $Data.metrics
  $svc = $Data.service

  foreach ($s in $Data.scenarios) {
    $spec = $script:ScenarioSpecs[$s.name]
    # 脚本自己抛异常（IO 抢占、窗口 API 失败…）：这一场景没有可信样本，判 FAIL。
    $herrs = @($Data.harnessErrors | Where-Object { $_ -match ('^' + [regex]::Escape($s.name) + '(:|\()') })
    if ($herrs.Count -gt 0) { & $add $s.name '脚本执行' 'FAIL' ($herrs -join '；') }
    if (-not $s.ran) {
      if ($Only) { & $add $s.name '运行' 'SKIP' '本轮 -Only 未选中' }
      elseif ($Data.requireAll) { & $add $s.name '运行' 'FAIL' '没有运行：-RequireAll 要求跑全场景' }
      else { & $add $s.name '运行' 'SKIP' '未运行' }
      continue
    }

    # 1) 崩溃 / 进程消失：默认一律 FAIL，不区分原生与否，不看有无 dump。
    # 唯一例外是驱动族宽容（见 Test-DriverCrashTolerable）：标 TOLERATED，
    # 不是 PASS；只要还有一次没被宽容，这项仍判 FAIL。
    if ([int]$s.crashes.count -eq 0) {
      & $add $s.name '崩溃' 'PASS' '0 次进程消失'
    }
    elseif ([int]$s.crashes.fatal -eq 0) {
      & $add $s.name '崩溃' 'TOLERATED' ("{0} 次，全部按驱动族口径宽容（TOLERATED，不是 PASS；签名见「已宽容的崩溃」一节）：{1}" -f $s.crashes.count, $s.crashes.text)
    }
    else {
      & $add $s.name '崩溃' 'FAIL' ("{0} 次（其中宽容 {1}、不可宽容 {2}；原生 {3}，无证据 {4}）：{5}" -f $s.crashes.count, $s.crashes.tolerated, $s.crashes.fatal, $s.crashes.native, $s.crashes.noEvidence, $s.crashes.text)
    }

    if ($s.name -eq 'S0-冷启动首屏') {
      # 冷启动不套用 400ms 帧预算（首帧含引擎/着色器预热），单独量
      # "进程启动 → 第一条 FRAME" 和"启动即退出"的轮次。
      $firstMax = 0; $samples = 0; $bootFail = 0; $rounds = 0; $bootMax = 0
      if ($null -ne $s.extra.PSObject.Properties['firstFrameMaxMs']) { $firstMax = [double]$s.extra.firstFrameMaxMs }
      if ($null -ne $s.extra.PSObject.Properties['firstFrameSamples']) { $samples = [int]$s.extra.firstFrameSamples }
      if ($null -ne $s.extra.PSObject.Properties['bootFail']) { $bootFail = [int]$s.extra.bootFail }
      if ($null -ne $s.extra.PSObject.Properties['startupRounds']) { $rounds = [int]$s.extra.startupRounds }
      if ($null -ne $s.extra.PSObject.Properties['bootMaxMs']) { $bootMax = [double]$s.extra.bootMaxMs }
      $bad = @()
      if ($samples -lt $rounds) { $bad += ("只有 {0}/{1} 轮采到首帧" -f $samples, $rounds) }
      if ($firstMax -gt 8000) { $bad += ("首帧 {0}ms 超过 8000ms" -f $firstMax) }
      if ($bootFail -gt 0) { $bad += ("{0} 轮启动即退出" -f $bootFail) }
      $detail = "启动 {0} 轮：首帧最差 {1}ms（BOOT 最差 {2}ms），启动即退出 {3} 轮" -f $rounds, $firstMax, $bootMax, $bootFail
      if ($bad.Count -gt 0) { & $add $s.name '启动预算' 'FAIL' (($bad -join '；') + "（$detail）") }
      else { & $add $s.name '启动预算' 'PASS' $detail }
      continue
    }

    # 2) 帧预算：采样必须够 + 最差桶 p99 + buildMax + B（超标时长占比），任一超线即 FAIL。
    #    慢帧占比与慢帧/秒已降为参考数字，不再判定。
    # 2a) 先看环境剔除有没有把样本掏空：窗口最小化 / 被遮挡的时段不是产品行为，
    #     剔除后不足原有 60% 就明确写「样本不足、结论不成立」，不允许当 PASS。
    if ($s.frames.inconclusive) {
      $envTxt = @($s.frames.envReasons | ForEach-Object {
          '{0:HH:mm:ss}-{1:HH:mm:ss} {2}' -f $_.from, $_.to, $_.reason
        }) -join '；'
      & $add $s.name '帧预算' 'FAIL' ("样本不足、结论不成立：{0}（原始 {1} 帧、保留 {2} 帧）。剔除段：{3}" -f `
          $s.frames.envNote, $s.frames.rawN, $s.frames.keptN, $envTxt)
      continue
    }
    $bad = @()
    $warn = @()
    $winTxt = if ($s.frames.windowSrc -eq 'seg') { '分段跨度' } else { '场景墙钟（无分段标记）' }
    $ref = "参考：慢帧占比 {0:P1}（旧口径 ≤{1:P0}，不判定）、慢帧 {2:N1}/秒" -f `
      $s.frames.jankRatio, $spec.Jank, $s.frames.slowPerSec
    $detail = "B={0:P2}（超标 {1:N0}ms ÷ {2} {3:N1}s） n={4} 最差桶 p99={5}ms buildMax={6}ms rasterMax={7}ms；{8}" -f `
      $s.frames.budget, $s.frames.overMs, $winTxt, ([double]$s.frames.windowMs / 1000.0),
      $s.frames.n, $s.frames.p99Max, $s.frames.buildMax, $s.frames.rasterMax, $ref
    if ([int]$s.frames.n -lt 30) { $bad += ("帧采样只有 {0} 帧（要求 ≥30）" -f $s.frames.n) }
    $pv = Get-BandVerdict ($s.name + '|帧峰值') ([double]$s.frames.p99Max) ([double]$spec.Peak)
    if ($pv -eq 'FAIL') { $bad += ("最差桶 p99={0}ms > {1}ms" -f $s.frames.p99Max, $spec.Peak) }
    elseif ($pv -eq 'WARN') { $warn += ("最差桶 p99={0}ms 在容差带内（阈值 {1}ms）" -f $s.frames.p99Max, $spec.Peak) }
    if ([double]$s.frames.buildMax -gt 120) { $bad += ("buildMax={0}ms > 120ms" -f $s.frames.buildMax) }
    if ([double]$s.frames.windowMs -le 0) { $bad += '场景跨度为 0，无法计算帧预算' }
    else {
      $bv = Get-BandVerdict ($s.name + '|帧预算B') ([double]$s.frames.budget) $FrameBudget
      if ($bv -eq 'FAIL') { $bad += ("B={0:P2} > {1:P0}" -f $s.frames.budget, $FrameBudget) }
      elseif ($bv -eq 'WARN') { $warn += ("B={0:P2} 在容差带内（阈值 {1:P0}）" -f $s.frames.budget, $FrameBudget) }
    }
    if ($bad.Count -gt 0) { & $add $s.name '帧预算' 'FAIL' (($bad -join '；') + "（$detail）") }
    elseif ($warn.Count -gt 0) { & $add $s.name '帧预算' 'WARN' (($warn -join '；') + "（$detail）") }
    else { & $add $s.name '帧预算' 'PASS' $detail }

    # 3) 分段预算：一次性操作（*-enter）与持续交互段各自必须有采样、各自守阈值。
    if ($spec.ExpectEnter -or $spec.ExpectSustained) {
      $sbad = @()
      $swarn = @()
      $bits = @()
      if ($spec.ExpectEnter) {
        if ($null -eq $s.enter) {
          $sbad += '没有收到 *-enter 分段（标记或命令通道失效）'
          if ([int]$s.frames.envSegDropped -gt 0) {
            $sbad += ("其中 {0} 段落在环境事件里被剔除" -f $s.frames.envSegDropped)
          }
        }
        else {
          $bits += ("一次性最差 {0} p99={1}ms build={2}ms（上限 {3}ms）" -f $s.enter.tag, $s.enter.p99, $s.enter.build, $spec.Enter)
          $ev = Get-BandVerdict ($s.name + '|一次性p99') ([double]$s.enter.p99) ([double]$spec.Enter)
          if ($ev -eq 'FAIL') { $sbad += ("一次性 p99={0}ms 超上限 {1}ms" -f $s.enter.p99, $spec.Enter) }
          elseif ($ev -eq 'WARN') { $swarn += ("一次性 p99={0}ms 在容差带内（上限 {1}ms）" -f $s.enter.p99, $spec.Enter) }
        }
      }
      if ($spec.ExpectSustained) {
        if ($null -eq $s.sustained) { $sbad += '没有收到持续交互分段（标记或命令通道失效）' }
        else {
          $bits += ("持续最差 {0} p99={1}ms build={2}ms raster={3}ms（上限 {4}ms）" -f $s.sustained.tag, $s.sustained.p99, $s.sustained.build, $s.sustained.raster, $spec.Sustained)
          $cv = Get-BandVerdict ($s.name + '|持续段p99') ([double]$s.sustained.p99) ([double]$spec.Sustained)
          if ($cv -eq 'FAIL') { $sbad += ("持续段 p99={0}ms 超上限 {1}ms" -f $s.sustained.p99, $spec.Sustained) }
          elseif ($cv -eq 'WARN') { $swarn += ("持续段 p99={0}ms 在容差带内（上限 {1}ms）" -f $s.sustained.p99, $spec.Sustained) }
        }
      }
      if ($sbad.Count -gt 0) { & $add $s.name '分段预算' 'FAIL' (($sbad -join '；') + '；' + ($bits -join '；')) }
      elseif ($swarn.Count -gt 0) { & $add $s.name '分段预算' 'WARN' (($swarn -join '；') + '；' + ($bits -join '；')) }
      else { & $add $s.name '分段预算' 'PASS' ($bits -join '；') }
    }

    # 4) 专项：每个场景自己的证据与阈值。
    $xbad = @()
    $xbits = @()
    switch ($s.name) {
      'S1-拖拽滚动条' {
        $xbits += ("{0} 次移动 maxLag={1}ms 丢步={2:P1} 位移={3}px" -f $m.scrubMoves, $m.scrubMaxLag, $m.scrubMissRatio, [int]$m.scrubMoved)
        if ([double]$m.scrubMoves -lt 1) { $xbad += '没有 SCRUBDRAG 采样' }
        if ([double]$m.scrubMaxLag -gt 120) { $xbad += ("maxLag {0}ms > 120ms" -f $m.scrubMaxLag) }
        if ([double]$m.scrubMissRatio -gt 0.05) { $xbad += ("丢步 {0:P1} > 5%" -f $m.scrubMissRatio) }
      }
      'S2-快速滚动' {
        $xbits += ("甩轮最差比例 {0}（下限 0.85），{1} 次；滚轮泵 maxLag={2}ms 丢步={3:P1}" -f $m.flickRatioMin, $m.flickCount, $m.pumpMaxLag, $m.pumpMissRatio)
        if ([int]$m.flickCount -lt 1) { $xbad += '没有 WHEELFLICK 采样' }
        if ([double]$m.flickRatioMin -lt 0.85) { $xbad += ("甩轮跟手比例 {0} < 0.85" -f $m.flickRatioMin) }
        if ([double]$m.pumpMaxLag -gt 200) { $xbad += ("滚轮泵 maxLag {0}ms > 200ms" -f $m.pumpMaxLag) }
      }
      'S4-扫描并发' {
        $xbits += ("index p50={0}ms p99={1}ms，health p99={2}ms，错误 {3}，{4} 次请求；扫描并发={5}" -f `
            $svc.indexP50, $svc.indexP99, $svc.healthP99, $svc.errors, $svc.requests, $svc.scanOverlap)
        if ([int]$svc.p0 -lt 1) { $xbad += '没有 /api/index 采样' }
        if ([double]$svc.indexP99 -gt 500) { $xbad += ("index p99 {0}ms > 500ms" -f $svc.indexP99) }
        if ([double]$svc.healthP99 -gt 250) { $xbad += ("health p99 {0}ms > 250ms" -f $svc.healthP99) }
        if ([int]$svc.errors -gt 0) { $xbad += ("服务错误 {0} 次" -f $svc.errors) }
        if (-not $svc.scanOverlap) { $xbad += '没观察到扫描进行中（rescan 未生效）' }
      }
      'S6-分组与排序切换' {
        $req = 0; $app = 0; $backed = $false
        if ($null -ne $s.extra.PSObject.Properties['variantsRequested']) { $req = [int]$s.extra.variantsRequested }
        if ($null -ne $s.extra.PSObject.Properties['variantsApplied']) { $app = [int]$s.extra.variantsApplied }
        if ($null -ne $s.extra.PSObject.Properties['prefsBackup']) { $backed = [bool]$s.extra.prefsBackup }
        $xbits += ("视图重排 {0} 段；排序/分组变体 {1}/{2}（偏好备份 {3}）" -f $s.enterCount, $app, $req, $backed)
        if (-not $backed) { $xbad += '读不到偏好文件，排序/分组切换无法验证' }
        elseif ($app -lt $req) { $xbad += ("只跑成 {0}/{1} 个排序/分组变体" -f $app, $req) }
      }
      'S7-连续打开预览' {
        $ok = 0; $badOpen = 0; $opens = 0
        if ($null -ne $s.extra.PSObject.Properties['openOk']) { $ok = [int]$s.extra.openOk }
        if ($null -ne $s.extra.PSObject.Properties['openFail']) { $badOpen = [int]$s.extra.openFail }
        if ($null -ne $s.extra.PSObject.Properties['opens']) { $opens = [int]$s.extra.opens }
        $xbits += ("请求打开 {0} 次，成功日志 {1} 条，找不到可预览项 {2} 次" -f $opens, $ok, $badOpen)
        if ($badOpen -gt 0) { $xbad += ("{0} 次没有可预览的图片" -f $badOpen) }
        if ($ok -lt [Math]::Floor($opens * 0.8)) { $xbad += ("打开成功只有 {0}/{1}" -f $ok, $opens) }
      }
      'S8-元数据回写' {
        $paths = 0; $rounds = 0; $ok = 0
        if ($null -ne $s.extra.PSObject.Properties['paths']) { $paths = [int]$s.extra.paths }
        if ($null -ne $s.extra.PSObject.Properties['patchRounds']) { $rounds = [int]$s.extra.patchRounds }
        if ($null -ne $s.extra.PSObject.Properties['patchOk']) { $ok = [int]$s.extra.patchOk }
        $xbits += ("可用路径 {0} 条，回写 {1} 次成功 {2} 次，patch p99={3}ms" -f $paths, $rounds, $ok, $svc.patchP99)
        if ($paths -lt 1) { $xbad += '索引里取不到可回写的图片路径' }
        if ($rounds -lt 1) { $xbad += '一次回写都没发出' }
        if ($ok -lt $rounds) { $xbad += ("回写成功 {0}/{1}" -f $ok, $rounds) }
        if ([double]$svc.patchP99 -gt 2000) { $xbad += ("patch p99 {0}ms > 2000ms" -f $svc.patchP99) }
      }
      'S9-窗口缩放与拖拽' {
        $found = $false; $changed = $false; $before = ''; $after = ''
        if ($null -ne $s.extra.PSObject.Properties['windowFound']) { $found = [bool]$s.extra.windowFound }
        if ($null -ne $s.extra.PSObject.Properties['sizeChanged']) { $changed = [bool]$s.extra.sizeChanged }
        if ($null -ne $s.extra.PSObject.Properties['sizeBefore']) { $before = $s.extra.sizeBefore }
        if ($null -ne $s.extra.PSObject.Properties['sizeAfter']) { $after = $s.extra.sizeAfter }
        $xbits += ("窗口句柄={0}，缩放 {1} 步后尺寸 {2} → {3}，拖拽 {4} 步" -f $found, $s.extra.resizeSteps, $before, $after, $s.extra.dragSteps)
        if (-not $found) { $xbad += '拿不到主窗口句柄，缩放/拖拽没有验证' }
        elseif (-not $changed) { $xbad += '窗口尺寸没有变化（SetWindowPos 未生效）' }
      }
      'S10-磁盘切换' {
        $xbits += ("盘符 {0}（来源 {1}），切换段 {2} 个" -f $s.extra.drives, $s.extra.driveSource, $s.enterCount)
        if ([string]::IsNullOrEmpty([string]$s.extra.drives)) { $xbad += '没有可用盘符' }
        if ([int]$s.enterCount -lt 4) { $xbad += ("切换段只有 {0} 个（应为每个盘符两轮 + all）" -f $s.enterCount) }
      }
      'S11-侧栏折叠展开' {
        $c = 0; $e = 0
        if ($null -ne $s.extra.PSObject.Properties['collapsed']) { $c = [int]$s.extra.collapsed }
        if ($null -ne $s.extra.PSObject.Properties['expanded']) { $e = [int]$s.extra.expanded }
        $xbits += ("折叠生效 {0} 次，展开生效 {1} 次" -f $c, $e)
        if ($c -lt 3 -or $e -lt 3) { $xbad += ("折叠/展开没有各生效 3 次（{0}/{1}）" -f $c, $e) }
      }
      'S12-PDF视频音频首帧' {
        $pdfOk = 0; $pdfFail = 0; $vOk = 0; $vFail = 0; $aOk = 0; $aFail = 0
        if ($null -ne $s.extra.PSObject.Properties['pdfOk']) { $pdfOk = [int]$s.extra.pdfOk }
        if ($null -ne $s.extra.PSObject.Properties['pdfFail']) { $pdfFail = [int]$s.extra.pdfFail }
        if ($null -ne $s.extra.PSObject.Properties['videoOk']) { $vOk = [int]$s.extra.videoOk }
        if ($null -ne $s.extra.PSObject.Properties['videoFail']) { $vFail = [int]$s.extra.videoFail }
        if ($null -ne $s.extra.PSObject.Properties['audioOk']) { $aOk = [int]$s.extra.audioOk }
        if ($null -ne $s.extra.PSObject.Properties['audioFail']) { $aFail = [int]$s.extra.audioFail }
        $xbits += ("PDF 开 {0}/失败 {1}，视频 开 {2}/失败 {3}，音频 开 {4}/失败 {5}" -f $pdfOk, $pdfFail, $vOk, $vFail, $aOk, $aFail)
        if ($pdfOk -lt 1) { $xbad += 'PDF 没有成功打开' }
        if ($vOk -lt 1) { $xbad += '视频没有成功打开（命令未识别或无视频项）' }
        if ($aOk -lt 1) { $xbad += '音频没有成功打开' }
        if (($pdfFail + $vFail + $aFail) -gt 0) { $xbad += '有类型找不到可预览项' }
      }
      'S13-长时soak' {
        $target = 0; $actual = 0; $iters = 0
        if ($null -ne $s.extra.PSObject.Properties['targetSec']) { $target = [int]$s.extra.targetSec }
        if ($null -ne $s.extra.PSObject.Properties['actualSec']) { $actual = [double]$s.extra.actualSec }
        if ($null -ne $s.extra.PSObject.Properties['iterations']) { $iters = [int]$s.extra.iterations }
        $drift = [double]$s.mem.drift
        $xbits += ("持续 {0}/{1}s，{2} 轮，RSS {3}→{4}MB 漂移 {5:P1}（上限 15%）" -f $actual, $target, $iters, [int]$s.mem.startMB, [int]$s.mem.endMB, $drift)
        if ($actual -lt ($target * 0.9)) { $xbad += ("实际只跑了 {0}s（目标 {1}s）" -f $actual, $target) }
        if ($iters -lt 5) { $xbad += ("只做了 {0} 轮操作" -f $iters) }
        if ($drift -gt 0.15) { $xbad += ("RSS 漂移 {0:P1} > 15%" -f $drift) }
      }
      'S14-内存压力下滚动' {
        $ws = 0; $targetGB = 0; $applied = $false; $scrubs = 0
        $fillSec = 0.0; $madeGB = 0.0
        if ($null -ne $s.extra.PSObject.Properties['pressureWSGB']) { $ws = [double]$s.extra.pressureWSGB }
        if ($null -ne $s.extra.PSObject.Properties['pressureTargetGB']) { $targetGB = [int]$s.extra.pressureTargetGB }
        if ($null -ne $s.extra.PSObject.Properties['pressureApplied']) { $applied = [bool]$s.extra.pressureApplied }
        if ($null -ne $s.extra.PSObject.Properties['scrubRounds']) { $scrubs = [int]$s.extra.scrubRounds }
        if ($null -ne $s.extra.PSObject.Properties['pressureFillSec']) { $fillSec = [double]$s.extra.pressureFillSec }
        if ($null -ne $s.extra.PSObject.Properties['pressureMadeGB']) { $madeGB = [double]$s.extra.pressureMadeGB }
        $xbits += ("压力进程 {0}GB（目标 {1}GB，灌满 {2}s{3}），拖拽 {4} 轮" -f `
            $ws, $targetGB, $fillSec, $(if ($madeGB -gt 0) { "，分配到位 $madeGB GB" } else { '' }), $scrubs)
        if (-not $applied) { $xbad += ("内存压力没建立（{0}GB < 目标 {1}GB 的 60%）" -f $ws, $targetGB) }
        if ($scrubs -lt 1) { $xbad += '压力下没有拖拽采样' }
      }
    }
    if ($xbits.Count -gt 0 -or $xbad.Count -gt 0) {
      if ($xbad.Count -gt 0) { & $add $s.name '专项' 'FAIL' (($xbad -join '；') + '；' + ($xbits -join '；')) }
      else { & $add $s.name '专项' 'PASS' ($xbits -join '；') }
    }
  }

  # 全局：内存 / 纹理 / 服务错误
  $gbad = @()
  $gwarn = @()
  $rssCap = if ($m.rssPeakCapMB) { [double]$m.rssPeakCapMB } else { 420 }
  $rssEndTxt = if ($null -ne $m.rssEndMB) { [math]::Round([double]$m.rssEndMB, 1) } else { '-' }
  # 判决只看峰值（业主 2026-12-23 授权，§10.7）；漂移比例仍打印，用于看抖动/锯齿。
  $gbits = ("RSS 峰值 {0}MB（上限 {1}MB），最低 {2}MB，末值 {3}MB，漂移 {4:P1}（仅记录），单步最大跳变 {5}MB" -f `
      $m.rssPeakMB, $rssCap, $m.rssMinMB, $rssEndTxt, $m.rssDrift, $m.rssMaxStep)
  if ([double]$m.rssPeakMB -lt 1) {
    if ($Only) { & $add '全局' '内存' 'SKIP' '本轮 -Only，没有内存样本' }
    else { & $add '全局' '内存' 'FAIL' '没有内存采样' }
  }
  else {
    $rv = Get-BandVerdict '全局|RSS峰值' ([double]$m.rssPeakMB) $rssCap
    if ($rv -eq 'FAIL') { $gbad += ("RSS 峰值 {0}MB > {1}MB" -f $m.rssPeakMB, $rssCap) }
    elseif ($rv -eq 'WARN') { $gwarn += ("RSS 峰值 {0}MB 在容差带内（上限 {1}MB）" -f $m.rssPeakMB, $rssCap) }
    if ($gbad.Count -gt 0) { & $add '全局' '内存' 'FAIL' (($gbad -join '；') + "（$gbits）") }
    elseif ($gwarn.Count -gt 0) { & $add '全局' '内存' 'WARN' (($gwarn -join '；') + "（$gbits）") }
    else { & $add '全局' '内存' 'PASS' $gbits }
  }

  $cbad = @()
  $cbits = "图片缓存峰值 {0}MB / {1} 张，解码峰值 {2:N0} 张/秒" -f $m.imgCachePeakMB, $m.imgCacheEntriesPeak, $m.decodePeakPerSec
  if ([double]$m.imgCachePeakMB -le 0) {
    if ($Only) { & $add '全局' '纹理解码' 'SKIP' '本轮 -Only，没有 MEM 行' }
    else { & $add '全局' '纹理解码' 'FAIL' '没有图片缓存采样（_crash.log 没有 MEM 行）' }
  }
  else {
    if ([double]$m.imgCachePeakMB -gt 96) { $cbad += ("图片缓存峰值 {0}MB > 96MB" -f $m.imgCachePeakMB) }
    if ($cbad.Count -gt 0) { & $add '全局' '纹理解码' 'FAIL' (($cbad -join '；') + "（$cbits）") }
    else { & $add '全局' '纹理解码' 'PASS' $cbits }
  }

  if ([int]$svc.errors -gt 0) {
    & $add '全局' '服务错误' 'FAIL' ("{0} 次 5xx/连接失败（共 {1} 次请求）" -f $svc.errors, $svc.requests)
  }
  elseif ([int]$svc.requests -lt 1) {
    if ($Only) { & $add '全局' '服务错误' 'SKIP' '本轮 -Only，没有打服务接口' }
    else { & $add '全局' '服务错误' 'FAIL' '一次服务请求都没发出去（无法证明服务可用）' }
  }
  else { & $add '全局' '服务错误' 'PASS' ("0 次错误（{0} 次请求）" -f $svc.requests) }

  $fail = @($checks | Where-Object { $_.status -eq 'FAIL' })
  $skip = @($checks | Where-Object { $_.status -eq 'SKIP' })
  $verdict = 'PASS'
  if ($fail.Count -gt 0) { $verdict = 'FAIL' }
  elseif ($skip.Count -gt 0 -and $Data.requireAll) { $verdict = 'FAIL' }

  # 连轮状态落盘：下一轮据此判断「连续两轮越过 +5% 带」。
  Save-Band
  # 每轮把关键连续量追加进历史 CSV：一个月后用真实标准差重算容差带
  # （对标文档 7.5.3 的「先用 2× 地板、再用数据校准」）。
  try {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:historyFile) | Out-Null
    $commit = ''
    try { $commit = (& git -C (Join-Path $PSScriptRoot '..') rev-parse --short HEAD 2>$null) } catch {}
    if (-not (Test-Path -LiteralPath $script:historyFile)) {
      'timestamp,commit,scenario,budgetPct,p99MaxMs,buildMaxMs,enterP99Ms,sustainedP99Ms,rssPeakMB' |
        Set-Content -LiteralPath $script:historyFile -Encoding UTF8
    }
    $rows = @()
    foreach ($s in $Data.scenarios) {
      if (-not $s.ran) { continue }
      $ep = ''; $sp = ''
      if ($s.enter) { $ep = [math]::Round([double]$s.enter.p99, 1) }
      if ($s.sustained) { $sp = [math]::Round([double]$s.sustained.p99, 1) }
      $rows += ('{0},{1},{2},{3},{4},{5},{6},{7},{8}' -f $stamp, $commit, $s.name,
        [math]::Round([double]$s.frames.budget * 100, 2), [math]::Round([double]$s.frames.p99Max, 1),
        [math]::Round([double]$s.frames.buildMax, 1), $ep, $sp, '')
    }
    if ($rows.Count -gt 0) { $rows | Add-Content -LiteralPath $script:historyFile -Encoding UTF8 }
  } catch {}

  $scenarioVerdict = @{}
  foreach ($c in $checks) {
    if ($c.status -eq 'FAIL') { $scenarioVerdict[$c.scope] = 'FAIL' }
    elseif ($c.status -eq 'WARN' -and $scenarioVerdict[$c.scope] -ne 'FAIL') { $scenarioVerdict[$c.scope] = 'WARN' }
    elseif (-not $scenarioVerdict.ContainsKey($c.scope)) { $scenarioVerdict[$c.scope] = $c.status }
  }

  return [pscustomobject]@{
    checks = $checks; verdict = $verdict
    fail = $fail; skip = $skip
    warn = @($checks | Where-Object { $_.status -eq 'WARN' })
    scenarioVerdict = $scenarioVerdict
  }
}

$eval = Invoke-Evaluate $data

# 前台采样断言（用户裁定）：整轮 mediary 一次都不许出现前台。
Stop-FgSampler
$script:fgVerdict = Get-FgVerdict
$fgCheck = $null
if ($script:fgVerdict.total -lt 10) {
  $fgCheck = [pscustomobject]@{ scope = '全局'; name = '前台不被抢占'; status = 'FAIL'
    detail = ("采样数只有 {0}，采样器没跑起来，不能当通过" -f $script:fgVerdict.total) }
} elseif ($script:fgVerdict.bad.Count -gt 0) {
  $fgCheck = [pscustomobject]@{ scope = '全局'; name = '前台不被抢占'; status = 'FAIL'
    detail = ("mediary 出现在前台 {0} 次（采样 {1} 次）：{2}" -f $script:fgVerdict.bad.Count,
      $script:fgVerdict.total, (($script:fgVerdict.bad | Select-Object -First 3) -join ' / ')) }
} else {
  $fgCheck = [pscustomobject]@{ scope = '全局'; name = '前台不被抢占'; status = 'PASS'
    detail = ("采样 {0} 次，自动化抢前台（fg=auto）0 次；用户手点引起（fg=user）{1} 次" -f `
      $script:fgVerdict.total, $script:fgVerdict.user.Count) }
}
$checks = @($eval.checks) + @($fgCheck)
$evalFail = @($eval.fail)
$evalWarn = @($eval.warn)
$verdict = $eval.verdict
if ($fgCheck.status -ne 'PASS') {
  $verdict = 'FAIL'
  $evalFail += $fgCheck
}
$evalSkip = $eval.skip

$checks = $eval.checks
$evalSkip = $eval.skip
$m = $data.metrics
$svc = $data.service

foreach ($c in $checks) {
  $color = switch ($c.status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } default { 'DarkGray' } }
  Write-Host ("[{0,-4}] {1} · {2}" -f $c.status, $c.scope, $c.name) -ForegroundColor $color
  Write-Host ("        {0}" -f $c.detail) -ForegroundColor $color
}

# ---------------------------------------------------------------- 写报告
$result = [pscustomobject]@{
  stamp   = $stamp
  profile = $Profile
  verdict = $verdict
  requireAll = [bool]$RequireAll
  checks  = $checks
  data    = $data
}
$result | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $outDir 'result.json') -Encoding utf8

$md = New-Object System.Text.StringBuilder
function W([string]$s) { [void]$md.AppendLine($s) }

$passCount = @($checks | Where-Object { $_.status -eq 'PASS' }).Count
$failCount = @($checks | Where-Object { $_.status -eq 'FAIL' }).Count
$warnCount = @($checks | Where-Object { $_.status -eq 'WARN' }).Count
$skipCount = @($checks | Where-Object { $_.status -eq 'SKIP' }).Count
$tolChecks = @($checks | Where-Object { $_.status -eq 'TOLERATED' })
$tolCount = $tolChecks.Count
$tolEvents = @($script:crashEvents | Where-Object { $_.tolerated })

W "# Mediary 压力测试报告 $stamp"
W ''
W ("结论：**{0}**（PASS {1} / FAIL {2} / WARN {3} / SKIP {4}）" -f $verdict, $passCount, $failCount, $warnCount, $skipCount)
W ''
foreach ($l in (Get-RunHeaderLines -End $endTime)) { W $l }
W ''
W ("- TOLERATED：**{0}** 次（驱动族崩溃宽容；每轮上限 1 次，单独计数，**不计入 PASS**）" -f $tolCount)
W ("- 崩溃合计：{0} 次（其中宽容 {1} 次，判 FAIL {2} 次）" -f @($script:crashEvents).Count, $tolEvents.Count, (@($script:crashEvents).Count - $tolEvents.Count))
W ''
W ("- 档位：**{0}**（冷启动 {1} 轮，拖拽 {2} 段×{3} 次，甩轮 {4} 次，预览 {5} 轮，soak {6}s，内存压力 {7}GB）" -f `
    $Profile, $cfg.StartupRounds, $cfg.ScrubRounds, $cfg.ScrubSegments, $cfg.WheelRounds, $cfg.PreviewCycles, $cfg.SoakSec, $cfg.MemPressureGB)
W ("- 索引：{0} 条" -f $(if ($data.indexTotal) { $data.indexTotal } else { '不可用' }))
W ("- 运行：{0} → {1}" -f $script:runStart.ToString('HH:mm:ss'), $endTime.ToString('HH:mm:ss'))
W '- 判定口径：连续量（p99 / B / RSS 峰值）落在「阈值 ~ +5%」记 WARN，不判红；>+10% 或连续两轮越过 +5% 带才 FAIL。进程消失 / 原生崩溃 / 服务 5xx / 采样不足不套容差，1 次即 FAIL。'
W ''

# 前台采样：用户裁定「整轮 mediary 一次都不许出现在前台」。
# 2026-12-19 加归因：用户手点托盘/任务栏引起的那一次记 fg=user，不算自动化抢的。
W '## 前台采样（400ms 一次，整轮）'
W ''
W ("- 采样数：**{0}**；自动化抢前台（fg=auto）：**{1}** 次；用户手点引起（fg=user）：**{2}** 次" -f `
    $script:fgVerdict.total, $script:fgVerdict.bad.Count, $script:fgVerdict.user.Count)
W ("- 取证姿态：**置后**（`MEDIARY_NOACTIVATE=1` + `SetWindowPos(HWND_BOTTOM, SWP_NOACTIVATE|SWP_SHOWWINDOW)`），每次拉起的窗口初值见 `foreground.txt` 首行；显示之后不再动 Z 序")
if ($script:fgVerdict.user.Count -gt 0) {
  W ("- fg=user 时间点：{0}" -f (($script:fgVerdict.user | Select-Object -First 5) -join ' / '))
}
if ($script:occludedPolls -gt 0) {
  W ("- 遮挡计数：{0} 次采到「被完全遮挡」——**不剔除**（实测遮挡时出帧泵仍在跑、toImage 出新帧；剔除只针对最小化/不可见）" -f $script:occludedPolls)
}
W ''
W '### 每次拉起的窗口初值'
W ''
W '| 记录 |'
W '| --- |'
foreach ($l in $script:launchStates) { W ("| {0} |" -f ($l -replace '\|', '/')) }
W ''
W '<details><summary>采样序列（前 40 条，格式：相对毫秒|pid|进程名|标题|归因，归因 a=自动化抢前台 u=用户手点引起 -=非 mediary）</summary>'
W ''
W '```'
foreach ($r in ($script:fgVerdict.rows | Select-Object -First 40)) { W $r }
W '```'
W '</details>'
W ''

if ($failCount -gt 0) {
  W '## 红项（必须修完才能提交）'
  W ''
  foreach ($c in $evalFail) { W ("- **{0} · {1}**：{2}" -f $c.scope, $c.name, ($c.detail -replace '\|', '/')) }
  W ''
}

if ($warnCount -gt 0) {
  W '## 黄项（容差带内，不判红，但要盯着）'
  W ''
  W '连续量超过阈值但在 +5% 噪声带内，或第一次越过 +5% 带。连续两轮越带、或单轮超 +10% 会转红（`reports/band-streak.json` 记连轮）。'
  W ''
  foreach ($c in $evalWarn) { W ("- {0} · {1}：{2}" -f $c.scope, $c.name, ($c.detail -replace '\|', '/')) }
  W ''
}

W '## 场景总表'
W ''
W '| 场景 | 判定 | 崩溃 | B（≤5%） | 最差桶 p99 | 慢帧占比（参考） | 一次性 p99 | 持续 p99 | 备注 |'
W '| --- | --- | --- | --- | --- | --- | --- | --- | --- |'
foreach ($s in $data.scenarios) {
  $v = 'SKIP'
  if ($eval.scenarioVerdict.ContainsKey($s.name)) { $v = $eval.scenarioVerdict[$s.name] }
  if (-not $s.ran) {
    W ("| {0} | {1} | - | - | - | - | - | - | 未运行 |" -f $s.name, $v)
    continue
  }
  $eP99 = '-'
  if ($s.enter) { $eP99 = ("{0} ms" -f $s.enter.p99) }
  $sP99 = '-'
  if ($s.sustained) { $sP99 = ("{0} ms" -f $s.sustained.p99) }
  $note = ''
  if ($s.name -eq 'S0-冷启动首屏') {
    if ($null -ne $s.extra.PSObject.Properties['firstFrameMaxMs']) { $note = ("首帧 {0}ms" -f $s.extra.firstFrameMaxMs) }
  }
  if ($s.name -eq 'S13-长时soak') { $note = ("漂移 {0:P1}" -f $s.mem.drift) }
  if ($s.name -eq 'S14-内存压力下滚动' -and $null -ne $s.extra.PSObject.Properties['pressureWSGB']) {
    $note = ("压力 {0}GB" -f $s.extra.pressureWSGB)
  }
  # 有环境剔除就必须写在表里：否则「样本为什么变少了」无从查证。
  if ([int]$s.frames.envDroppedN -gt 0 -or [int]$s.frames.envSegDropped -gt 0) {
    $envBit = ("剔除环境段：{0} 帧 / {1} 段" -f $s.frames.envDroppedN, $s.frames.envSegDropped)
    $note = if ($note) { "$note；$envBit" } else { $envBit }
  }
  W ("| {0} | {1} | {2} | {3:P2} | {4} ms | {5:P1} | {6} | {7} | {8} |" -f `
      $s.name, $v, $s.crashes.count, $s.frames.budget, $s.frames.p99Max, $s.frames.jankRatio, $eP99, $sP99, $note)
}
W ''

W '## 阈值'
W ''
W '| 指标 | 阈值 |'
W '| --- | --- |'
foreach ($k in $Thresholds.Keys) { W ("| {0} | {1} |" -f $k, $Thresholds[$k]) }
W ''
W '每场景的一次性/持续段阈值：'
W ''
W '| 场景 | 一次性 ≤ | 持续 ≤ | 最差桶 ≤ | 慢帧占比（参考） |'
W '| --- | --- | --- | --- | --- |'
foreach ($k in $script:ScenarioSpecs.Keys) {
  $sp = $script:ScenarioSpecs[$k]
  $e = if ($null -eq $sp.Enter) { '-' } else { ("{0} ms" -f $sp.Enter) }
  $su = if ($null -eq $sp.Sustained) { '-' } else { ("{0} ms" -f $sp.Sustained) }
  W ("| {0} | {1} | {2} | {3} ms | {4:P0} |" -f $k, $e, $su, $sp.Peak, $sp.Jank)
}
W ''
W ("帧预算 B = Σ max(0, frame.total − 16.7ms) ÷ 场景跨度，所有场景统一 ≤ {0:P0}；场景跨度取该场景 FRAMESEG 首末时间（中间空档计入分母）。成对的 VWARM begin/end 窗口从分子分母同时剔除，未闭合窗口不豁免。" -f $FrameBudget)
W ''

W '## 逐项判定'
W ''
W '| 场景 | 检查 | 结果 | 说明 |'
W '| --- | --- | --- | --- |'
foreach ($c in $checks) { W ("| {0} | {1} | {2} | {3} |" -f $c.scope, $c.name, $c.status, ($c.detail -replace '\|', '/')) }
W ''

W '## 关键数字'
W ''
W ("- 帧：共 {0} 个 2s 桶采样；拖拽 {1} 次移动 maxLag {2}ms 丢步 {3:P1}；甩轮最差比例 {4}" -f `
    $m.framesTotal, $m.scrubMoves, $m.scrubMaxLag, $m.scrubMissRatio, $m.flickRatioMin)
W ("- 内存：RSS 峰值 {0}MB（上限 {1}MB），最低 {2}MB，漂移 {3:P1}（仅记录）；图片缓存峰值 {4}MB / {5} 张；解码峰值 {6:N0} 张/秒" -f `
    $m.rssPeakMB, $m.rssPeakCapMB, $m.rssMinMB, $m.rssDrift, $m.imgCachePeakMB, $m.imgCacheEntriesPeak, $m.decodePeakPerSec)
W ("- 服务：index p50 {0}ms / p99 {1}ms，health p99 {2}ms，patch p99 {3}ms，错误 {4}" -f `
    $svc.indexP50, $svc.indexP99, $svc.healthP99, $svc.patchP99, $svc.errors)
W ("- 其它：SLOWFRAME {0} 次，STALL {1} 次，RASTER>30ms {2} 次，进程重启 {3} 次" -f `
    $m.slowFrames, $m.stalls, $m.rasterSpikes, $m.relaunches)
W ("- 视频预热：{0} 段，共 {1:N0}ms；只剔除成对 VWARM 标记内的帧与时长" -f `
    $m.videoWarmWindows, $m.videoWarmMs)
if ($script:retries.Count -gt 0) {
  foreach ($rk in @($script:retries.Keys)) {
    $r = $script:retries[$rk]
    $rb = if ($null -ne $r.retry) { ('B={0:P2}（p99={1}ms build={2}ms）' -f $r.retry.budget, $r.retry.p99Max, $r.retry.buildMax) } else { '无样本' }
    W ("- 越线复跑：{0} 第一轮 B={1:P2}（p99={2}ms build={3}ms raster={4}ms）丢步={5}，复跑 {6} 丢步={7}；判定取{8}" -f `
        $rk, $r.first.budget, $r.first.p99Max, $r.first.buildMax, $r.first.rasterMax, `
        $(if ($null -ne $r.firstScrub -and $r.firstScrub.moves -gt 0) { ('{0:P1}' -f $r.firstScrub.missRatio) } else { '-' }), $rb, `
        $(if ($null -ne $r.retryScrub -and $r.retryScrub.moves -gt 0) { ('{0:P1}' -f $r.retryScrub.missRatio) } else { '-' }), `
        $(if ($r.chosen -eq 'first') { '第一轮' } else { '复跑那轮' }))
  }
}
W ''

W '## 内存采样序列（抖动 / 锯齿证据）'
W ''
W ("- 判定口径：只看峰值（≤ {0}MB，依据见 docs/UI-全量规则与违规清单.md §10.7）；漂移比例只记录、不判定。" -f $m.rssPeakCapMB)
$seriesAll = @($m.rssSeries)
$seriesTxt = if ($seriesAll.Count -gt 0) { ($seriesAll -join ' → ') } else { '（无）' }
W ("- 场景末采样（{0} 点，MB）：{1}" -f $seriesAll.Count, $seriesTxt)
$memSeriesAll = @($m.rssMemSeries)
if ($memSeriesAll.Count -gt 0) {
  $stride = [math]::Max(1, [math]::Ceiling($memSeriesAll.Count / 60))
  $picked = @()
  for ($i = 0; $i -lt $memSeriesAll.Count; $i += $stride) { $picked += $memSeriesAll[$i] }
  if ($picked[$picked.Count - 1] -ne $memSeriesAll[$memSeriesAll.Count - 1]) { $picked += $memSeriesAll[$memSeriesAll.Count - 1] }
  $hint = if ($stride -gt 1) { "，每 $stride 点取 1，末点补上" } else { '' }
  W ("- 进程 MEM 采样（{0} 点{1}，MB）：{2}" -f $memSeriesAll.Count, $hint, ($picked -join ' → '))
}
W ("- 锯齿：相邻采样 {0} 升 / {1} 降，单步最大跳变 {2}MB；峰值 {3}MB，最低 {4}MB。" -f `
    $m.rssUp, $m.rssDown, $m.rssMaxStep, $m.rssPeakMB, $m.rssMinMB)
W ''

W '## 本次崩溃 / 进程消失'
W ''
if (@($data.crashes).Count -eq 0) {
  W '本轮没有进程消失。'
}
else {
  W '| 场景 | 阶段 | 类型 | 证据 | 说明 |'
  W '| --- | --- | --- | --- | --- |'
  foreach ($c in @($data.crashes)) {
    $kind = if ($c.native) { '原生崩溃' } else { '进程退出' }
    $ev = if ($c.evidence) { '有' } else { '无（同样判 FAIL）' }
    W ("| {0} | {1} | {2} | {3} | {4} |" -f $c.scenario, $c.phase, $kind, $ev, (($c.text -replace '\|', '/')))
  }
  W ''
  W '> 口径：原生崩溃与无证据退出都判 FAIL，不再记 FLAKY、不再"环境级放行"。'
}
W ''

W '## 已宽容的崩溃（TOLERATED，不算 PASS）'
W ''
if ($tolEvents.Count -eq 0) {
  W '本轮没有宽容任何崩溃。'
}
else {
  W '| 场景 | dump | 崩溃签名 | 依据 |'
  W '| --- | --- | --- | --- |'
  foreach ($c in $tolEvents) {
    W ("| {0} | {1} | {2} | {3} |" -f $c.scenario, $c.dumpName, $c.signature, $c.tolNote)
  }
  W ''
  W '> 边界：只有「出错模块 nvwgf2umx.dll + 近空指针（访存地址 < 64KB）」两条同时成立才宽容，'
  W '> **不检查调用栈**（驱动崩溃栈上必然有 flutter_windows 帧）；'
  W '> `flutter_windows.dll+0xF8BE3C` 那一族（缩略图管线）不宽容，仍判 FAIL；每轮最多 1 次；'
  W '> 宽容后重启继续跑后续场景，同一 dump / 同一 pid 不重复计入崩溃数。'
}
W ''

W '## 历史 minidump 签名（只作证据，不参与放行）'
W ''
if (@($data.histGroups).Count -eq 0) {
  W '没有可解析的历史 dump。'
}
else {
  W '| 退出码 | 出错模块 | 次数 | 最近一次 |'
  W '| --- | --- | --- | --- |'
  foreach ($g in @($data.histGroups | Sort-Object count -Descending)) {
    W ("| {0} | {1} | {2} | {3:yyyy-MM-dd HH:mm:ss} |" -f $g.code, $g.module, $g.count, $g.last)
  }
}
W ''

W '## 环境事件（窗口不可用 → 整段剔除，阈值一个数字都没动）'
W ''
if (@($script:envEvents).Count -eq 0) {
  W '本轮没有出现「窗口最小化 / 不可见 / 被完全遮挡」的时段，所有场景的采样都是干净的。'
}
else {
  W '窗口最小化 / 不可见 / 被别的窗口完全盖住时，Windows 不再给 vsync，引擎出帧泵会停，'
  W '那段时间的「没有帧」不是产品行为。下表每一条都按时间范围整段从统计里剔除，'
  W '**不是**放宽阈值。剔除后样本不足原有 60% 的场景，判定写「样本不足、结论不成立」，不当 PASS。'
  W ''
  W '| 起 | 止 | 时长 | 原因 | 落在窗口内的场景 |'
  W '| --- | --- | --- | --- | --- |'
  foreach ($e in $script:envEvents) {
    $hit = @($data.scenarios | Where-Object {
        $_.ran -and @($_.frames.envReasons | Where-Object {
            $_.from -eq $e.from -and $_.to -eq $e.to
          }).Count -gt 0
      } | ForEach-Object { $_.name })
    $hits = if ($hit.Count -gt 0) { $hit -join '、' } else { '-' }
    W ("| {0:HH:mm:ss} | {1:HH:mm:ss} | {2:N1}s | {3} | {4} |" -f `
        $e.from, $e.to, ($e.to - $e.from).TotalSeconds, $e.reason, $hits)
  }
}
W ''
W '> 产品侧待办（本轮只记录，不改）：用户反馈「窗口会挡住屏幕，所以经常最小化」。'
W '> 要等他确认是哪一种再定改法——① 启动时主窗口开在屏幕中间 / 最大化；'
W '> ② 预览灯箱与弹层盖满整窗。前者做成「记住窗口尺寸位置、默认不最大化」；'
W '> 后者调预览层的尺寸策略。'
W ''

W '## 覆盖说明（做不到的地方写清楚，不假装测了）'
W ''
W '- S5/S6/S7/S9/S10/S11/S12 的一次性操作预算取自应用侧 FRAMESEG（`stat=seg:` 标记），不是截图或人工观感。'
W '- S6 的"排序 / 分组下拉"没有文件命令通道（本轮禁止改 `app\lib`），改为写 `%APPDATA%\Mediary\prefs.json` 后重启生效，跑完恢复原值；因此它覆盖的是启动期重排，不是运行时切换。'
W '- S8 的"元数据编辑"覆盖的是服务端 `/api/patch`（单条重探 + 索引回写）这条写回链路；界面里改评分/标签没有调试入口，见上一条同类限制。'
W '- S13 soak 的 RSS 漂移按同进程首末样本计算；进程中途重启则漂移无意义，同时会先被"崩溃"判 FAIL。全局内存的判决只看峰值（≤ 420MB），漂移比例只写进报告当抖动证据。'
W '- 截图取证走应用内 `RepaintBoundary.toImage()`（`_shot.req` → PNG），不依赖窗口可见：实测最小化（`IsIconic=True`）时先补 warm-up 帧再取图，拿到的是命令生效后的新帧（换页前后 PNG 哈希不同、恢复后哈希与正常态一致）。因此「窗口被最小化 / 挡住」只影响帧采样，不影响图证。'
W ''
W '## 原始证据'
W ''
W '- result.json：全部指标、逐项判定与原始场景数据'
W ("- trace_*.log：每次启动前的 trace 快照（{0} 份）" -f @($script:traceSnaps).Count)
W '- 应用侧日志：_trace.log（FRAME / FRAMESEG / SCRUBDRAG / WHEELFLICK / WHEELBENCH）'
W '- 崩溃与内存：_crash.log（MEM 行）'
W '- minidump：%LOCALAPPDATA%\CrashDumps\mediary.exe.*.dmp'

Set-Content -LiteralPath (Join-Path $outDir 'report.md') -Value $md.ToString() -Encoding utf8

# 给 gate.ps1 读的宽容明细（一行一条）：场景 | dump | 崩溃签名 | 依据
# 没有宽容时写空文件，gate 侧据此把 TOLERATED 计数写成 0。
$tolLines = @($tolEvents | ForEach-Object {
    '{0} | {1} | {2} | {3}' -f $_.scenario, $_.dumpName, $_.signature, $_.tolNote
  })
Set-Content -LiteralPath (Join-Path $outDir 'tolerated.txt') -Value $tolLines -Encoding utf8

Write-Host "`n=== 结果：$verdict ===" -ForegroundColor $(if ($verdict -eq 'FAIL') { 'Red' } else { 'Green' })
if ($evalFail.Count -gt 0) {
  Write-Host "红项：" -ForegroundColor Red
  foreach ($c in $evalFail) { Write-Host ("  - {0} · {1}：{2}" -f $c.scope, $c.name, $c.detail) -ForegroundColor Red }
}
if ($evalWarn.Count -gt 0) {
  Write-Host "黄项（容差带内，不判红）：" -ForegroundColor Yellow
  foreach ($c in $evalWarn) { Write-Host ("  - {0} · {1}：{2}" -f $c.scope, $c.name, $c.detail) -ForegroundColor Yellow }
}
Write-Host "报告：$outDir\report.md" -ForegroundColor Cyan
Exit-RunLock
if ($verdict -ne 'PASS') { exit 1 }
exit 0






