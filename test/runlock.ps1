# Mediary test runner single-flight lock (gate / stress / run_all).
#
# 用法：在被保护的脚本里 dot-source，然后立刻抢锁：
#
#   . (Join-Path $PSScriptRoot 'runlock.ps1')
#   Enter-RunLock -Script 'stress'      # 抢不到就打印对方信息并 exit 2
#   Write-RunHeaderConsole
#   ...
#   Exit-RunLock                        # 每个出口都要调（含 exit 前）
#
# 为什么要有它：2026-12-19 gate / stress / run_all 三个入口被同时拉起来
# （12:18:42 的 stress 与 12:22:22 的 gate 叠在一起），两个 runner 各自
# 拉 mediary.exe，单实例锁让后起的那个秒退，S13 读出「90s 内没有 COUNTS
# done」，结论全是错的。锁的语义是**先到先占、后到退出**，不允许并发。
#
# 实现：`.run.lock` 用 FileShare.None 独占打开，句柄一直握着直到 Exit-RunLock。
# 独占期间任何进程都读不到这个文件的内容，所以「谁持有」另写一份
# `.run.lock.info`（普通文本，可读）。锁文件本身也写同样的四个字段。
#
# 锁内容 / info 行格式：`pid | startedAt | owner | runId`
#   owner  = 环境变量 MEDIARY_RUN_OWNER（我们派工统一传「主控」，没有则 unknown）
#   runId  = 脚本名 + 启动时间戳
#
# 心跳/重试循环（例如「崩了就再跑一轮」的看门狗）必须用 -Heartbeat 抢锁：
# 拿不到只写一行 `HB WAIT busy pid=…` 并 exit 0（本轮跳过），不许起第二轮。

$script:RunLockProject = Split-Path -Parent $PSScriptRoot
$script:RunLockFile = Join-Path $script:RunLockProject '.run.lock'
$script:RunLockInfo = Join-Path $script:RunLockProject '.run.lock.info'
$script:RunLockStream = $null
$script:RunLockOwner = 'unknown'
$script:RunLockRunId = ''
$script:RunLockScript = ''
$script:RunLockStartedAt = $null
$script:RunLockInherited = $false

function Get-RunOwner {
  if ($env:MEDIARY_RUN_OWNER -and $env:MEDIARY_RUN_OWNER.Trim().Length -gt 0) {
    return $env:MEDIARY_RUN_OWNER.Trim()
  }
  return 'unknown'
}

# 读 `.run.lock.info`。读不到 / 格式不对返回 $null。
function Read-RunLockInfo {
  if (-not (Test-Path -LiteralPath $script:RunLockInfo)) { return $null }
  try {
    $raw = [System.IO.File]::ReadAllText($script:RunLockInfo)
    $parts = $raw.Trim() -split '\|'
    if ($parts.Count -lt 4) { return $null }
    $holderPid = 0
    if (-not [int]::TryParse($parts[0].Trim(), [ref]$holderPid)) { return $null }
    if ($holderPid -le 0) { return $null }
    return @{
      pid       = $holderPid
      startedAt = $parts[1].Trim()
      owner     = $parts[2].Trim()
      runId     = $parts[3].Trim()
    }
  }
  catch { return $null }
}

# 抢锁。拿不到直接 exit（2 = 有别人在跑；-Heartbeat 时 exit 0 = 本轮跳过）。
function Enter-RunLock {
  param(
    [Parameter(Mandatory = $true)][string]$Script,
    [switch]$Heartbeat
  )
  $script:RunLockScript = $Script
  $owner = Get-RunOwner
  $runId = '{0}-{1}' -f $Script, (Get-Date -Format 'yyyyMMdd-HHmmss')
  $nowText = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
  $utf8 = New-Object System.Text.UTF8Encoding($false)

  # 父进程（gate）已经握着锁，子进程（run_all / stress）继承，不再抢第二个。
  if ($env:MEDIARY_RUN_LOCK_INHERIT -and $env:MEDIARY_RUN_LOCK_INHERIT.Trim().Length -gt 0) {
    $parent = Read-RunLockInfo
    if ($parent -and $parent.runId -eq $env:MEDIARY_RUN_LOCK_INHERIT.Trim()) {
      $script:RunLockInherited = $true
      $script:RunLockOwner = $parent.owner
      $script:RunLockRunId = $parent.runId
      $script:RunLockStartedAt = $parent.startedAt
      Write-Host ("锁=继承父进程 owner={0} pid={1} runId={2}" -f $parent.owner, $parent.pid, $parent.runId) -ForegroundColor DarkGray
      return
    }
  }

  for ($attempt = 1; $attempt -le 3; $attempt++) {
    $holder = Read-RunLockInfo
    try {
      $fs = [System.IO.File]::Open($script:RunLockFile, 'OpenOrCreate', 'ReadWrite', 'None')
    }
    catch {
      # 打不开 = 有人握着句柄。持有者是否还活着由 info 里的 pid 判断。
      $alive = $false
      if ($holder) { $alive = [bool](Get-Process -Id $holder.pid -ErrorAction SilentlyContinue) }
      if (-not $alive -and $attempt -lt 3) {
        # 句柄还没释放（进程刚死）或者 info 没写全：等一拍再试，能拿到就接管。
        Start-Sleep -Milliseconds 400
        continue
      }
      if ($holder) {
        Write-Host ("已有运行中 owner={0} pid={1} 起于 {2} script={3}" -f `
            $holder.owner, $holder.pid, $holder.startedAt, $holder.runId) -ForegroundColor Red
        if ($holder.owner -ne '主控') {
          Write-Host ("FOREIGN-RUN owner={0} pid={1} runId={2}（对方不是我们派工的入口）" -f `
              $holder.owner, $holder.pid, $holder.runId) -ForegroundColor Yellow
        }
        if ($Heartbeat) {
          Write-Host ("HB WAIT busy pid={0}" -f $holder.pid) -ForegroundColor Yellow
          exit 0
        }
      }
      else {
        Write-Host '已有运行中（锁被占用，但读不到持有者信息）' -ForegroundColor Red
        if ($Heartbeat) {
          Write-Host 'HB WAIT busy pid=unknown'
          exit 0
        }
      }
      Write-Host '同时只允许一个 gate / stress / run_all 在跑；等它结束再起。' -ForegroundColor Yellow
      exit 2
    }

    # 拿到了：上一个持有者的信息可能还留着（进程已退出但 info 没清），记一行接管。
    if ($holder -and $holder.pid -ne $PID) {
      $still = [bool](Get-Process -Id $holder.pid -ErrorAction SilentlyContinue)
      if (-not $still) {
        Write-Host ("接管过期锁 pid={0} owner={1} runId={2}（进程已不存在）" -f `
            $holder.pid, $holder.owner, $holder.runId) -ForegroundColor DarkYellow
      }
    }

    $script:RunLockStream = $fs
    $script:RunLockOwner = $owner
    $script:RunLockRunId = $runId
    $script:RunLockStartedAt = $nowText
    $line = '{0} | {1} | {2} | {3}' -f $PID, $nowText, $owner, $runId
    try {
      $bytes = $utf8.GetBytes($line + "`r`n")
      $fs.SetLength(0)
      $fs.Write($bytes, 0, $bytes.Length)
      $fs.Flush()
      [System.IO.File]::WriteAllText($script:RunLockInfo, $line + "`r`n", $utf8)
    }
    catch {
      Write-Host ("写锁信息失败：{0}" -f $_.Exception.Message) -ForegroundColor Red
    }
    Write-Host ("锁=已持有 owner={0} pid={1} runId={2}" -f $owner, $PID, $runId) -ForegroundColor DarkGray
    return
  }

  Write-Host '抢锁失败（重试 3 次）' -ForegroundColor Red
  exit 2
}

# 放开锁。每个出口都要调：正常结束、判 FAIL 的 exit、异常退出前。
function Exit-RunLock {
  if ($script:RunLockInherited) { return }
  if ($null -eq $script:RunLockStream) { return }
  try { $script:RunLockStream.Dispose() } catch {}
  $script:RunLockStream = $null
  try { Remove-Item -LiteralPath $script:RunLockInfo -Force -ErrorAction SilentlyContinue } catch {}
}

# 报告头固定四行（owner / runId / 起止时间 / 版本+commit）。
# 第四行是给「同一份报告隔天回看」用的：没有它分不清那次读数是哪个快照打出来的。
# 版本按四段记法输出（docs/VERSIONING.md）：pubspec 只能写 `0.1.0+1`，
# 这里把 `+build` 拼成第四段 → `0.1.0.1`；没有 +build 时第四段记 0。
# commit 取 git 短哈希；读不到一律写 unknown，不许留空。
function Get-RunVersionLine {
  $ver = 'unknown'
  $hash = 'unknown'
  try {
    $pubspec = Join-Path $script:RunLockProject 'app\pubspec.yaml'
    if (Test-Path -LiteralPath $pubspec) {
      $hit = Select-String -LiteralPath $pubspec -Pattern '^version:\s*(\S+)' -ErrorAction Stop | Select-Object -First 1
      if ($hit) {
        $raw = $hit.Matches[0].Groups[1].Value.Trim()
        $three = $raw
        $build = '0'
        $plus = $raw.IndexOf('+')
        if ($plus -ge 0) {
          $three = $raw.Substring(0, $plus)
          $build = $raw.Substring($plus + 1).Trim()
          if ($build.Length -eq 0) { $build = '0' }
        }
        $ver = '{0}.{1}' -f $three, $build
      }
    }
  }
  catch {}
  try {
    $h = & git -C $script:RunLockProject rev-parse --short HEAD 2>$null
    if ($LASTEXITCODE -eq 0 -and $h) { $hash = ($h | Out-String).Trim() }
  }
  catch {}
  return ('- 本轮 版本={0} commit={1}' -f $ver, $hash)
}

# 报告头固定四行。$End 传 $null 表示「进行中」。
function Get-RunHeaderLines {
  param([object]$End = $null)
  $startText = if ($script:RunLockStartedAt) { $script:RunLockStartedAt } else { '(未知)' }
  $endText = if ($End) { ([datetime]$End).ToString('yyyy-MM-dd HH:mm:ss') } else { '进行中' }
  return @(
    ('- 本轮 owner={0}' -f $script:RunLockOwner),
    ('- 本轮 runId={0}' -f $script:RunLockRunId),
    ('- 本轮 起止时间 {0} → {1}' -f $startText, $endText),
    (Get-RunVersionLine)
  )
}

function Write-RunHeaderConsole {
  foreach ($l in (Get-RunHeaderLines)) { Write-Host $l -ForegroundColor DarkGray }
}

# 启动前清残留：GUI 实例留着会占单实例锁，新实例秒退，压测就变成「库没装好」。
# mediary_service 是共享索引后端（启动器 / serve.ps1 起的），不参与单例冲突，
# 这里只统计不断言、绝不杀——杀掉它等于让所有场景都读不到索引。
function Stop-StrayApp {
  $killed = New-Object System.Collections.Generic.List[string]
  foreach ($p in @(Get-Process mediary -ErrorAction SilentlyContinue)) {
    $started = ''
    try { $started = $p.StartTime.ToString('HH:mm:ss') } catch {}
    $killed.Add(('pid={0} 起于 {1}' -f $p.Id, $started))
    try { $p.Kill(); $null = $p.WaitForExit(5000) } catch {}
  }
  Start-Sleep -Milliseconds 800
  $left = @(Get-Process mediary -ErrorAction SilentlyContinue).Count
  $svc = @(Get-Process mediary_service -ErrorAction SilentlyContinue).Count
  if ($killed.Count -gt 0) {
    Write-Host ("preflight：清掉残留 mediary 实例 {0} 个 → {1}" -f $killed.Count, ($killed -join ' / ')) -ForegroundColor DarkYellow
  }
  Write-Host ("preflight：instances={0} service={1}" -f $left, $svc) -ForegroundColor DarkGray
  return [pscustomobject]@{ Killed = $killed; Instances = $left; Service = $svc }
}
