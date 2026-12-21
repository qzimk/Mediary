# Mediary 提交 / 推送门禁（硬关卡）
#
#   用法（PowerShell 5.1 或 pwsh 均可）：
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1 -Fast   # 提交门禁
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1 -Push   # 推送门禁
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1         # 全量（等于 -Push 的回归部分）
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1 -ClearBypass
#         ^ 上一次提交绕过了门禁：先补一次全量验证，通过才清除 .gate-bypass
#
# 退出码：0 = 允许提交/推送；1 = 门禁未通过；3 = 存在未销账的绕过记录。
#
# 判定口径（2026-12 收紧）：
#   · 回归（run_all.ps1 -RequireAll）：FAIL 或该跑的检查被跳过，都拦。
#   · 压测（stress.ps1 -RequireAll）：每个场景的超阈值、崩溃、无采样，都拦。
#   · 没有 PASS-WITH-FLAKY：FLAKY 状态已从两个 runner 里删除；原生崩溃、
#     "读不到退出码"的进程消失，一律 FAIL。
#   · 提交门禁（-Fast）也要跑压测 gate 档，只是轮次少；推送门禁（-Push）跑
#     全量回归 + 压测 full 档。
#   · 唯一例外（用户裁定的窄边界）：**驱动族崩溃**——出错模块是 nvwgf2umx.dll
#     且故障指令访存地址 < 64KB（近空指针）——每轮最多宽容 1 次。不看调用栈：
#     驱动崩溃栈上必然有 flutter_windows 帧，拿"栈上干净"当条件等于废掉这条。
#     宽容在压测报告与 `_gate_audit.log` 里记为 TOLERATED（附 dump 文件名与
#     签名），**不是 PASS**；gate 报告顶部单独列 TOLERATED 计数。
#     `flutter_windows.dll+0xF8BE3C` 那一族（缩略图管线）不宽容，仍判 FAIL；
#     签名读不到一律判 FAIL（写「签名不可读」）。
#
# 不需要 `git commit --no-verify`。真要绕，客户端拦不住，但：
#   · post-commit 写 _gate_audit.log 的 NO-GATE 行，并落 .gate-bypass；
#   · 下一次提交会被本脚本以退出码 3 直接拒绝，直到补跑全量门禁通过。

param(
  [switch]$Fast,
  [switch]$Push,
  [switch]$ClearBypass,
  [string]$Note = ''
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$runner = Join-Path $PSScriptRoot 'run_all.ps1'
$stress = Join-Path $PSScriptRoot 'stress.ps1'
$bypass = Join-Path $project '.gate-bypass'

foreach ($f in @($runner, $stress)) {
  if (-not (Test-Path -LiteralPath $f)) {
    Write-Host "找不到 $f" -ForegroundColor Red
    exit 2
  }
}

# 上一次提交绕过门禁留下的债：不补验证，后续提交一律拒绝。
if ((Test-Path -LiteralPath $bypass) -and -not $ClearBypass) {
  Write-Host "=== 门禁拒绝：检测到未销账的绕过记录 ===" -ForegroundColor Red
  Write-Host "上一次提交没有经过门禁（--no-verify），记录在 .gate-bypass。" -ForegroundColor Yellow
  Write-Host "补验证（全量，不能用快档销账）：" -ForegroundColor Yellow
  Write-Host "  powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1 -ClearBypass" -ForegroundColor White
  exit 3
}

# 单飞锁：同一时刻只允许一个 gate / stress / run_all 在跑（见 test\runlock.ps1）。
# gate 握着锁，子进程 run_all / stress 通过 MEDIARY_RUN_LOCK_INHERIT 继承，
# 不会因为「子进程再抢一次」被自己的父进程拒绝。
. (Join-Path $PSScriptRoot 'runlock.ps1')
Enter-RunLock -Script 'gate'
Write-RunHeaderConsole

$psExe = 'powershell.exe'
if (Get-Command pwsh -ErrorAction SilentlyContinue) { $psExe = 'pwsh' }
$psArgs = @('-NoProfile')
if ($psExe -eq 'powershell.exe') { $psArgs += @('-ExecutionPolicy', 'Bypass') }

# ---------------------------------------------------------------- 前台采样
#
# 用户裁定（2026-12-19）：整轮门禁期间 mediary **一次都不许**出现在前台。
# 这里的做法有两半：
#   ① 自动化姿态：置 MEDIARY_NOACTIVATE=1，runner 用 SW_SHOWNOACTIVATE 显示
#      窗口（可见、但不动前台）。子进程继承环境变量，run_all / stress 里所有
#      Start-Process 自动带上，不需要每个脚本各写一遍。
#   ② 采样断言：独立进程每 400ms 采一次 GetForegroundWindow，任何一次命中
#      mediary 就 FAIL，采样序列写进报告。
$env:MEDIARY_NOACTIVATE = '1'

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
  # 归因：a=自动化抢前台（最近 800ms 无输入）=FAIL；u=用户手点引起，不判红。
  $hits = @($rows | Where-Object { $_ -match '\|[^|]*\|mediary\|' })
  $bad = @($hits | Where-Object { $_ -match '\|a$' })
  $user = @($hits | Where-Object { $_ -match '\|u$' })
  return [pscustomobject]@{ total = $rows.Count; bad = $bad; user = $user; hits = $hits; rows = $rows }
}

function Write-FgReport {
  $v = Get-FgVerdict
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine('## 前台采样（整轮，400ms 一次）')
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine(("- 采样数：**{0}**" -f $v.total))
  if ($v.total -lt 10) {
    [void]$sb.AppendLine('- 结论：**FAIL**（采样数不足 10，采样器没跑起来，不能当通过）')
  } elseif ($v.bad.Count -eq 0) {
    [void]$sb.AppendLine(("- 自动化抢前台（fg=auto）：**{0}**；用户手点引起（fg=user）：**{1}**" -f $v.bad.Count, $v.user.Count))
    [void]$sb.AppendLine('- 结论：**PASS**（自动化路径从未把前台抢走；用户手点托盘引起的不计红）')
  } else {
    [void]$sb.AppendLine(("- 自动化抢前台（fg=auto）：**{0}**；用户手点引起（fg=user）：**{1}**" -f $v.bad.Count, $v.user.Count))
    [void]$sb.AppendLine('- 结论：**FAIL**（自动化路径抢了前台）')
    foreach ($b in ($v.bad | Select-Object -First 8)) { [void]$sb.AppendLine("  - ``$b``") }
  }
  if ($v.user.Count -gt 0) {
    [void]$sb.AppendLine('- fg=user 时间点：')
    foreach ($b in ($v.user | Select-Object -First 5)) { [void]$sb.AppendLine("  - ``$b``") }
  }
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine('- 取证姿态：**置后**（`MEDIARY_NOACTIVATE=1` + `SetWindowPos(HWND_BOTTOM, SWP_NOACTIVATE|SWP_SHOWWINDOW)`），显示后不再动 Z 序')
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine('<details><summary>采样序列（前 40 条，格式：相对毫秒|pid|进程名|标题|归因，归因 a=自动化抢前台 u=用户手点引起 -=非 mediary）</summary>')
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine('```')
  foreach ($r in ($v.rows | Select-Object -First 40)) { [void]$sb.AppendLine($r) }
  [void]$sb.AppendLine('```')
  [void]$sb.AppendLine('</details>')
  return $sb.ToString()
}

function Exit-Gate([int]$Code, [string]$Verdict, [string]$Msg2) {
  Stop-FgSampler
  Exit-RunLock
  $fgText = Write-FgReport
  $fgBad = (Get-FgVerdict).bad.Count
  $fgTotal = (Get-FgVerdict).total
  $verdict2 = $Verdict
  if ($Code -eq 0 -and ($fgBad -gt 0 -or $fgTotal -lt 10)) { $verdict2 = 'FAIL'; $Code = 1 }
  Write-GateReport $verdict2 ($Msg2 + $fgText)
  if ($Code -ne 0) {
    Write-Host "`n=== 门禁未通过：$(if ($fgBad -gt 0) { "自动化抢了前台 $fgBad 次" } else { $Verdict }) ===" -ForegroundColor Red
  }
  exit $Code
}

# 门禁自己的报告：run_all / stress 各自出报告，但"这一次提交到底过没过"要以
# 两者的合取为准。commit_audit.ps1 读的就是这份 gate-<stamp>\report.md。
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$gateDir = Join-Path $PSScriptRoot "reports\gate-$stamp"
New-Item -ItemType Directory -Force -Path $gateDir | Out-Null
$gateLog = New-Object System.Collections.ArrayList

# 采样器现在开，一直采到 Exit-Gate：中间 run_all / stress 拉起的每一次实例
# 都在这段时间里，抢没抢前台由序列说话。
$fgOut = Join-Path $gateDir 'foreground.txt'
$fgStop = Join-Path $gateDir 'foreground.stop'
Remove-Item -LiteralPath $fgStop -Force -ErrorAction SilentlyContinue
$script:fgProc = Start-Process -FilePath $psExe -PassThru -WindowStyle Hidden -ArgumentList (@($psArgs) + @(
  '-File', (Join-Path $PSScriptRoot 'foreground_sampler.ps1'),
  '-Out', $fgOut, '-StopFile', $fgStop, '-IntervalMs', '400'))
# 压测侧的「驱动族崩溃宽容」明细（stress.ps1 写在 tolerated.txt 里）。
# 宽容只记 TOLERATED，绝不写成 PASS。
$tolRows = @()
function Import-Tolerated {
  $reportsRoot = Join-Path $PSScriptRoot 'reports'
  if (-not (Test-Path -LiteralPath $reportsRoot)) { return }
  $dir = @(Get-ChildItem -LiteralPath $reportsRoot -Directory -Filter 'stress-*' -ErrorAction SilentlyContinue |
    Sort-Object Name -Descending) | Select-Object -First 1
  if (-not $dir) { return }
  $f = Join-Path $dir.FullName 'tolerated.txt'
  if (-not (Test-Path -LiteralPath $f)) { return }
  $rows = @(Get-Content -LiteralPath $f -ErrorAction SilentlyContinue | Where-Object { $_.Trim().Length -gt 0 })
  if ($rows.Count -eq 0) { return }
  $script:tolRows = $rows
  # 留痕：_gate_audit.log 只追加，不改任何已有的 GATED / NO-GATE 行。
  $log = Join-Path $project '_gate_audit.log'
  foreach ($r in $rows) {
    $add = 'TOLERATED  {0}  {1}  （门禁 {2}；压测报告 {3}）' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $r, $stamp, $dir.Name
    Add-Content -LiteralPath $log -Value $add -Encoding utf8
  }
  Write-Host ("[TOLERATED] {0} 次驱动族崩溃被宽容（不是 PASS），已记入 _gate_audit.log：" -f $rows.Count) -ForegroundColor Yellow
  foreach ($r in $rows) { Write-Host ("  - {0}" -f $r) -ForegroundColor Yellow }
}

# 回归侧的「偶发」明细（run_all.ps1 写在 flaky.json 里）。
#
# 用户裁定（2026-12-21）：单测与回归断言首次失败后立即重试，最多 3 次；任一次
# 通过就记「偶发」，必须在报告顶部单独成段，不许混在绿项里。性能预算（F3/F3b/
# F4/F6、RSS 与漂移）与压测场景**不套**这一档——它们红了就是红。
# 这里只认归档目录名是时间戳（run_all 的写法）的那份，stress-* 一律不读。
$script:flakyRows = @()
function Import-Flaky {
  $reportsRoot = Join-Path $PSScriptRoot 'reports'
  if (-not (Test-Path -LiteralPath $reportsRoot)) { return }
  $dir = @(Get-ChildItem -LiteralPath $reportsRoot -Directory -Filter '2*' -ErrorAction SilentlyContinue |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'result.json') } |
    Sort-Object Name -Descending) | Select-Object -First 1
  if (-not $dir) { return }
  $f = Join-Path $dir.FullName 'flaky.json'
  if (-not (Test-Path -LiteralPath $f)) { return }
  $o = $null
  try { $o = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return }
  $rows = @($o.rows | Where-Object { $_ })
  if ($rows.Count -eq 0) { return }
  $script:flakyRows = $rows
  Write-Host ("[偶发] {0} 项（首次失败、重试后通过；单列，不是 PASS）：" -f $rows.Count) -ForegroundColor Yellow
  foreach ($r in $rows) {
    Write-Host ("  - {0}（重试 {1} 次，连续 {2} 轮）：首次 {3}" -f $r.name, $r.retries, $r.streak, $r.first) -ForegroundColor Yellow
  }
}
function Add-GateStep([string]$Name, [int]$Code) {
  [void]$gateLog.Add([pscustomobject]@{ name = $Name; code = $Code })
}
function Write-GateReport([string]$Verdict, [string]$Note2) {
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine("# Mediary 门禁报告 $stamp")
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine("结论：**$Verdict**")
  [void]$sb.AppendLine('')
  foreach ($l in (Get-RunHeaderLines -End (Get-Date))) { [void]$sb.AppendLine($l) }
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine(("- TOLERATED：**{0}** 次（驱动族崩溃宽容，单独计数，**不是 PASS**）" -f $script:tolRows.Count))
  foreach ($r in $script:tolRows) { [void]$sb.AppendLine(("  - {0}" -f $r)) }
  [void]$sb.AppendLine(("- 档位：{0}" -f $(if ($full) { '全量（重建 + 全部回归 + 压测 full）' } else { '提交档（回归 C8* + 压测 gate）' })))
  foreach ($s in $gateLog) {
    [void]$sb.AppendLine(("- {0}：exit {1}" -f $s.name, $s.code))
  }
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine('## 偶发（单列，不是 PASS，也不是 FAIL）')
  [void]$sb.AppendLine('')
  if ($script:flakyRows.Count -eq 0) {
    [void]$sb.AppendLine('- 本轮没有偶发项。')
  }
  else {
    [void]$sb.AppendLine(("- 共 **{0}** 项：单测或回归断言首次失败、重试后通过（最多 3 次）。性能预算与压测场景不套这一档。" -f $script:flakyRows.Count))
    foreach ($r in $script:flakyRows) {
      [void]$sb.AppendLine(("  - `{0}`：重试 **{1}** 次后通过；连续 **{2}** 轮命中；首次失败原因：{3}" -f $r.name, $r.retries, $r.streak, $r.first))
    }
    $repeat = @($script:flakyRows | Where-Object { $_.streak -ge 2 })
    if ($repeat.Count -gt 0) {
      [void]$sb.AppendLine('')
      [void]$sb.AppendLine(("- **连续多轮命中**：{0}。同一个用例连着几轮都在抖，别再当噪声看。" -f `
          (($repeat | ForEach-Object { "{0}（连续 {1} 轮）" -f $_.name, $_.streak }) -join '；')))
    }
  }
  if ($Note) {
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## 本轮背景（跑之前登记的已知改动）')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine($Note)
  }
  if ($Note2) { [void]$sb.AppendLine(''); [void]$sb.AppendLine($Note2) }
  Set-Content -LiteralPath (Join-Path $gateDir 'report.md') -Value $sb.ToString() -Encoding utf8
}

$full = $Push -or $ClearBypass -or (-not $Fast)
if ($ClearBypass -and $Fast -and -not $Push) {
  Write-Host "补验证必须跑全量：忽略 -Fast，按全量执行。" -ForegroundColor Yellow
  $full = $true
}
if ($Push -and $Fast) {
  Write-Host "-Push 与 -Fast 同时给出：按推送口径（全量）执行。" -ForegroundColor Yellow
  $full = $true
}

Write-Host "=== 门禁开始（$(if ($full) { '全量' } else { '提交档' })）===" -ForegroundColor Cyan

# 子 runner 继承门禁这把锁（同一轮里本来就不该有第二个 runner 抢）。
$env:MEDIARY_RUN_LOCK_INHERIT = $script:RunLockRunId

# ---------------------------------------------------------------- 1. 行为回归
$regArgs = @('-File', $runner, '-RequireAll')
if (-not $full) {
  # 提交档挑「每次提交都可能碰坏的地方」：进程能不能活、滚轮/触底加载。
  $regArgs += @('-SkipBuild')
  $regArgs += @('-Only', 'C8*')
}

Write-Host "`n--- 回归：run_all.ps1 $($regArgs -join ' ') ---" -ForegroundColor DarkCyan
& $psExe @psArgs @regArgs
$regCode = $LASTEXITCODE
Add-GateStep '行为回归' $regCode
# 不管回归红绿，都先把「偶发」搬进来：红的时候也要能看见"红的是哪条、有没有偶发项"。
Import-Flaky
if ($regCode -ne 0) {
  Write-Host "看最新报告：$PSScriptRoot\reports\ 里时间最新的那份 report.md" -ForegroundColor Yellow
  Exit-Gate 1 'FAIL' "行为回归 FAIL（exit $regCode）。看 test\reports\ 下时间最新的 report.md。"
}

# ---------------------------------------------------------------- 2. 压测
$stressArgs = @('-File', $stress, '-RequireAll')
if ($full) { $stressArgs += @('-Profile', 'full') }
else { $stressArgs += @('-Profile', 'gate') }

Write-Host "`n--- 压测：stress.ps1 $($stressArgs -join ' ') ---" -ForegroundColor DarkCyan
& $psExe @psArgs @stressArgs
$stressCode = $LASTEXITCODE
Add-GateStep '压力测试' $stressCode
Import-Tolerated
if ($stressCode -ne 0) {
  Write-Host "看最新报告：$PSScriptRoot\reports\stress-* 里时间最新的 report.md" -ForegroundColor Yellow
  Exit-Gate 1 'FAIL' "压力测试 FAIL（exit $stressCode）。看 test\reports\stress-* 下时间最新的 report.md，红项在「红项」一节。"
}

if ($ClearBypass -or (Test-Path -LiteralPath $bypass)) {
  if (Test-Path -LiteralPath $bypass) {
    Remove-Item -LiteralPath $bypass -Force -ErrorAction SilentlyContinue
    Write-Host "=== 补验证通过，已清除 .gate-bypass（这次绕过仍留在 _gate_audit.log 里）===" -ForegroundColor Green
  }
}

Write-Host "`n=== 门禁通过，可以$(if ($Push) { '推送' } else { '提交' }) ===" -ForegroundColor Green
Exit-Gate 0 'PASS' ''
