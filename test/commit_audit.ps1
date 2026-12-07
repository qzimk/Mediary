# 提交后审计：这条提交到底有没有过门禁
#
#   .githooks/post-commit 会调它。post-commit 是 `--no-verify` 唯一跳不过的钩子——
#   pre-commit 能绕，提交这个动作一旦发生，这条审计就一定写下来。
#
#   目的不是拦人：`--no-verify` 在客户端技术上拦不住（钩子根本不运行）。目的是让
#   「跳过门禁」变成留痕事件，而不是无声的默认操作。
#
#   写 `_gate_audit.log`（项目根，追加）：
#     GATED   <hash>  <时间>  门禁报告 <报告目录>（通过）
#     NO-GATE <hash>  <时间>  没有对应的通过报告（提交时跳过了门禁）
#   有 FAIL 的报告也不算通过——那是「跳过了一次该被拦的提交」。

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$log = Join-Path $root '_gate_audit.log'

function Invoke-Git([string[]]$a) { & git -C $root @a 2>$null }

$hash = (Invoke-Git @('rev-parse', '--short', 'HEAD')) | Select-Object -First 1
if (-not $hash) { exit 0 }
$subject = (Invoke-Git @('log', '-1', '--pretty=%s')) | Select-Object -First 1
$committedAt = (Invoke-Git @('log', '-1', '--pretty=%ct')) | Select-Object -First 1
if (-not $committedAt) { exit 0 }
$commit = [DateTimeOffset]::FromUnixTimeSeconds([int64]$committedAt).LocalDateTime

# 最近的一份报告：报告目录名是 yyyyMMdd-HHmmss，排序即时间序。
$reports = Join-Path $PSScriptRoot 'reports'
$latest = $null
if (Test-Path -LiteralPath $reports) {
  $latest = Get-ChildItem -LiteralPath $reports -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'report.md') } |
    Sort-Object Name -Descending | Select-Object -First 1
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
  if ($stampDir -match '^(\d{8})-(\d{6})$') {
    $reportTime = [datetime]::ParseExact(($stampDir -replace '-', ''), 'yyyyMMddHHmmss', $null)
  }
  $fresh = ($reportTime -ne [datetime]::MinValue) -and ($reportTime -ge $old.AddSeconds(-1))
}

$ok = $fresh -and ($verdict -ne 'FAIL' -and $verdict -ne '')
$tag = if ($ok) { 'GATED  ' } else { 'NO-GATE' }
$detail = if ($latest) { "$($latest.Name)（$(if ($verdict) { $verdict } else { '无结论' })）" } else { '没有报告' }
$row = '{0} {1}  {2:yyyy-MM-dd HH:mm:ss}  {3}  {4}' -f $tag, $hash, $commit, $detail, $subject
Add-Content -LiteralPath $log -Value $row -Encoding utf8

if (-not $ok) {
  Write-Host ("[Mediary] 审计：本次提交 {0} 没有对应的通过门禁（{1}）。" -f $hash, $detail) -ForegroundColor Yellow
  Write-Host ("[Mediary] 已记入 _gate_audit.log：{0}" -f $row) -ForegroundColor Yellow
  Write-Host "[Mediary] 建议现在补跑：pwsh -File test\gate.ps1" -ForegroundColor Yellow
}
exit 0