# 提交后审计：这条提交到底有没有过门禁
#
#   .githooks/post-commit 会调它。post-commit 是 `--no-verify` 唯一跳不过的钩子——
#   pre-commit 能绕，提交这个动作一旦发生，这条审计就一定写下来。
#
#   目的：`--no-verify` 在客户端技术上拦不住（钩子根本不运行）。所以这里做两件事：
#     1. 留痕：写 `_gate_audit.log`（项目根，追加）
#          GATED   <hash>  <时间>  门禁报告 <报告目录>（通过）
#          NO-GATE <hash>  <时间>  没有对应的通过报告（提交时跳过了门禁）
#     2. 禁止继续：NO-GATE 时落 `.gate-bypass` 标记。下一次 `git commit` 的
#        pre-commit 会被 gate.ps1 以退出码 3 拒绝，直到 `gate.ps1 -ClearBypass`
#        补跑通过。GATED 时清除标记。
#
#   有 FAIL 的报告不算通过——那是「跳过了一次该被拦的提交」。现在只有
#   `结论：**PASS**` 才算通过；PASS-WITH-FLAKY 这个状态已经从 runner 里删除。

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$log = Join-Path $root '_gate_audit.log'
$bypass = Join-Path $root '.gate-bypass'

function Invoke-Git([string[]]$a) { & git -C $root @a 2>$null }

$hash = (Invoke-Git @('rev-parse', '--short', 'HEAD')) | Select-Object -First 1
if (-not $hash) { exit 0 }
$subject = (Invoke-Git @('log', '-1', '--pretty=%s')) | Select-Object -First 1
$committedAt = (Invoke-Git @('log', '-1', '--pretty=%ct')) | Select-Object -First 1
if (-not $committedAt) { exit 0 }
$commit = [DateTimeOffset]::FromUnixTimeSeconds([int64]$committedAt).LocalDateTime

# 最近的一份门禁报告：优先 `gate-<yyyyMMdd-HHmmss>\report.md`（gate.ps1 写的，
# 结论 = 回归 ∧ 压测）。没有 gate-* 时才回退到 run_all 自己的报告目录。
$reports = Join-Path $PSScriptRoot 'reports'
$latest = $null
if (Test-Path -LiteralPath $reports) {
  $dirs = @(Get-ChildItem -LiteralPath $reports -Directory -ErrorAction SilentlyContinue |
    Where-Object { (Test-Path -LiteralPath (Join-Path $_.FullName 'report.md')) })
  $latest = @($dirs | Where-Object { $_.Name -match '^gate-\d{8}-\d{6}$' } | Sort-Object Name -Descending) | Select-Object -First 1
  if (-not $latest) {
    $latest = @($dirs | Where-Object { $_.Name -match '^\d{8}-\d{6}$' } | Sort-Object Name -Descending) | Select-Object -First 1
  }
}

$old = [datetime]::MinValue
try {
  $oldTxt = Invoke-Git @('log', '-1', '--pretty=%ct', 'HEAD~1')
  if ($oldTxt) { $old = [DateTimeOffset]::FromUnixTimeSeconds([int64]($oldTxt | Select-Object -First 1)).LocalDateTime }
} catch { $old = [datetime]::MinValue }

$verdict = ''
$fresh = $false
if ($latest) {
  $md = Get-Content -LiteralPath (Join-Path $latest.FullName 'report.md') -TotalCount 4 -ErrorAction SilentlyContinue
  $line = @($md | Where-Object { $_ -match '结论：' }) | Select-Object -First 1
  if ($line -match '结论：\*\*(.+?)\*\*') { $verdict = $Matches[1] }
  # 「这一次提交之前跑出来的」才算数：报告目录时间要落在上一个提交之后。
  $stampDir = $latest.Name
  $reportTime = [datetime]::MinValue
  if ($stampDir -match '^(?:gate-)?(\d{8})-(\d{6})$') {
    $reportTime = [datetime]::ParseExact(($Matches[1] + $Matches[2]), 'yyyyMMddHHmmss', $null)
  }
  $fresh = ($reportTime -ne [datetime]::MinValue) -and ($reportTime -ge $old.AddSeconds(-1))
}

$ok = $fresh -and ($verdict -eq 'PASS')
$tag = if ($ok) { 'GATED  ' } else { 'NO-GATE' }
$detail = if ($latest) { "$($latest.Name)（$(if ($verdict) { $verdict } else { '无结论' })）" } else { '没有报告' }
$row = '{0} {1}  {2:yyyy-MM-dd HH:mm:ss}  {3}  {4}' -f $tag, $hash, $commit, $detail, $subject
Add-Content -LiteralPath $log -Value $row -Encoding utf8

if ($ok) {
  if (Test-Path -LiteralPath $bypass) {
    Remove-Item -LiteralPath $bypass -Force -ErrorAction SilentlyContinue
    Write-Host ("[Mediary] 审计：{0} 已过门禁，清除 .gate-bypass" -f $hash) -ForegroundColor Green
  }
  exit 0
}

$stamp = [pscustomobject]@{
  hash      = $hash
  committed = $commit.ToString('o')
  detail    = $detail
  subject   = $subject
  detected  = (Get-Date).ToString('o')
}
$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($bypass, ($stamp | ConvertTo-Json -Depth 4), $utf8)

Write-Host ("[Mediary] 审计：本次提交 {0} 没有对应的通过门禁（{1}）。" -f $hash, $detail) -ForegroundColor Yellow
Write-Host ("[Mediary] 已记入 _gate_audit.log，并落 .gate-bypass；下一次提交会被拒绝。" -f $row) -ForegroundColor Yellow
Write-Host ("[Mediary] 补验证：powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1 -ClearBypass（全量，不能用快档销账）") -ForegroundColor Yellow
exit 0
