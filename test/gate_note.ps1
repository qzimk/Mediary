# 门禁附注：git notes（refs/notes/gate）读写
#
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File test\gate_note.ps1
#   powershell ... -File test\gate_note.ps1 -Commit 86d7bf6
#   powershell ... -File test\gate_note.ps1 -Range 'v0.1.0.2..HEAD'
#   powershell ... -File test\gate_note.ps1 -RecordCommit      # post-commit 调用
#   powershell ... -File test\gate_note.ps1 -RecordPush -ExitCode 0 -RangeFile <pre-push 的 stdin>
#
# 附注是 JSON：gate / verdict / reds / readings / recorded / subject。
# verdict 只有 PASS / FAIL / BLOCKED / PENDING；没有附注就是「无门禁」。
# _gate_audit.log 仍追加，作为不依赖 notes 的旁证。
#
# 分工口径（2026-12-23）：提交档只跑 analyze + 单测（precommit_light），重量门禁在
# pre-push。所以 -RecordCommit **只认 PASS 的现成报告**；抓到 FAIL 时记 PENDING，
# 由 push 的 -RecordPush 写真实结论。NO-GATE 只留给真正 --no-verify 的提交，
# 不能因为「推送档恰好是红的」就给一笔走了提交档的提交扣上绕过帽子。

param(
  [string]$Commit = 'HEAD',
  [string]$Range = '',
  [switch]$RecordCommit,
  [switch]$RecordPush,
  [int]$ExitCode = 0,
  [string]$RangeFile = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$notesRef = 'refs/notes/gate'
$log = Join-Path $root '_gate_audit.log'
$bypass = Join-Path $root '.gate-bypass'

function Invoke-Git([string[]]$a) {
  # 原生命令的 stderr 在 PS5 会变成 ErrorRecord；用局部 SilentlyContinue 避免
  # “no note found” 这种正常缺失被 $ErrorActionPreference='Stop' 放大成崩溃。
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'SilentlyContinue'
  $out = @(& git -C $root @a 2>&1)
  $ErrorActionPreference = $prev
  return $out
}
function GitText([string[]]$a) { (@(Invoke-Git $a) -join "`n").Trim() }
function ShortHash([string]$h) { if ($h.Length -ge 7) { $h.Substring(0, 7) } else { $h } }
function SubjectOf([string]$h) { (GitText @('log', '-1', '--format=%s', $h)) }

function Get-LatestGateDir {
  $reports = Join-Path $PSScriptRoot 'reports'
  if (-not (Test-Path -LiteralPath $reports)) { return $null }
  $dirs = @(Get-ChildItem -LiteralPath $reports -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^gate-\d{8}-\d{6}$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'report.md')) } |
    Sort-Object Name -Descending)
  if ($dirs.Count -eq 0) {
    $dirs = @(Get-ChildItem -LiteralPath $reports -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match '^\d{8}-\d{6}$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'report.md')) } |
      Sort-Object Name -Descending)
  }
  if ($dirs.Count -eq 0) { return $null }
  return $dirs[0]
}

function Get-ReportInfo($dir) {
  $md = @(Get-Content -LiteralPath (Join-Path $dir.FullName 'report.md') -ErrorAction SilentlyContinue)
  $verdict = 'UNKNOWN'
  foreach ($l in $md) {
    if ($l -match '结论：\*\*(.+?)\*\*') { $verdict = $Matches[1]; break }
  }
  $reds = @($md |
    Where-Object { $_ -match 'FAIL|红项|超阈值|未通过' -and $_ -notmatch '^#' } |
    Select-Object -First 5 | ForEach-Object { $_.Trim() })
  $read = @($md |
    Where-Object { $_ -match 'RSS|p99|漂移|峰值|TOLERATED' } |
    Select-Object -First 8 | ForEach-Object { $_.Trim() })
  return [pscustomobject]@{
    gate     = $dir.Name
    verdict  = $verdict
    reds     = ($reds -join ' | ')
    readings = ($read -join ' | ')
    stamp    = (Get-ReportStamp $dir.Name)
  }
}

function Get-ReportStamp([string]$name) {
  if ($name -match '^(?:gate-)?(\d{8})-(\d{6})$') {
    try { return [datetime]::ParseExact(($Matches[1] + $Matches[2]), 'yyyyMMddHHmmss', $null) } catch {}
  }
  return [datetime]::MinValue
}

function Write-Note([string]$hash, $obj) {
  $json = $obj | ConvertTo-Json -Depth 6
  $tmp = [System.IO.Path]::GetTempFileName()
  [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
  $refArg = '--ref=' + $notesRef
  # PS5 在 Stop 档下会把原生 stderr 当终止错误：git notes 覆盖旧附注时会往
  # stderr 打一句「Overwriting existing notes」，不降级就会把后面的记账行吞掉。
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & git -C $root notes $refArg add -f -F $tmp $hash 2>$null | Out-Null }
  finally { $ErrorActionPreference = $old }
  Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
}

function Read-Note([string]$hash) {
  $refArg = '--ref=' + $notesRef
  $raw = @(Invoke-Git @('notes', $refArg, 'show', $hash))
  if ($LASTEXITCODE -ne 0 -or $raw.Count -eq 0) { return $null }
  try { return (($raw -join "`n") | ConvertFrom-Json) } catch { return $null }
}

function Add-Audit([string]$tag, [string]$hash, [string]$gate, [string]$verdict, [string]$subject) {
  $row = '{0} {1}  {2:yyyy-MM-dd HH:mm:ss}  {3}（{4}）  {5}' -f $tag, (ShortHash $hash), (Get-Date), $gate, $verdict, $subject
  Add-Content -LiteralPath $log -Value $row -Encoding utf8
}

function Get-PushCommits {
  $list = New-Object System.Collections.Generic.List[string]
  if ($RangeFile -and (Test-Path -LiteralPath $RangeFile)) {
    foreach ($line in (Get-Content -LiteralPath $RangeFile -ErrorAction SilentlyContinue)) {
      $p = @($line -split '\s+' | Where-Object { $_ -ne '' })
      if ($p.Count -lt 4) { continue }
      $local = $p[1]
      $remote = $p[3]
      if ($remote -match '^0+$') {
        @(Invoke-Git @('rev-list', $local, '--not', '--remotes')) | ForEach-Object { $list.Add($_) }
      } else {
        @(Invoke-Git @('rev-list', ($remote + '..' + $local))) | ForEach-Object { $list.Add($_) }
      }
    }
  }
  $u = @($list | Select-Object -Unique)
  if ($u.Count -eq 0) {
    $u = @(Invoke-Git @('rev-list', 'HEAD', '--not', '--remotes'))
  }
  if ($u.Count -eq 0) { $u = @(GitText @('rev-parse', 'HEAD')) }
  return $u
}

# ---------------------------------------------------------------- 区间查询
if ($Range) {
  $hashes = @(Invoke-Git @('rev-list', '--reverse', $Range))
  if ($hashes.Count -eq 0) { Write-Host "区间内没有提交：$Range"; exit 0 }
  Write-Host ("{0,-9} {1,-8} {2,-22} {3}" -f 'commit', 'verdict', 'gate', 'subject')
  foreach ($h in $hashes) {
    $n = Read-Note $h
    $subj = SubjectOf $h
    if ($null -eq $n) {
      Write-Host ("{0,-9} {1,-8} {2,-22} {3}" -f (ShortHash $h), '无门禁', '-', $subj)
    } else {
      Write-Host ("{0,-9} {1,-8} {2,-22} {3}" -f (ShortHash $h), $n.verdict, $(if ($n.gate) { $n.gate } else { '-' }), $subj)
    }
  }
  exit 0
}

# ---------------------------------------------------------------- 单条查询
if (-not $RecordCommit -and -not $RecordPush) {
  $h = GitText @('rev-parse', $Commit)
  $n = Read-Note $h
  if ($null -eq $n) {
    Write-Host ("无门禁附注：{0}（{1}）" -f (ShortHash $h), (SubjectOf $h))
    exit 0
  }
  $n | ConvertTo-Json -Depth 6
  exit 0
}

# ---------------------------------------------------------------- post-commit：记 PENDING 或真实结果
if ($RecordCommit) {
  $h = GitText @('rev-parse', 'HEAD')
  $subj = SubjectOf $h
  $dir = Get-LatestGateDir
  $fresh = $false
  $info = $null
  if ($dir) {
    $info = Get-ReportInfo $dir
    $old = [datetime]::MinValue
    $oldTxt = GitText @('log', '-1', '--format=%ct', 'HEAD~1')
    if ($oldTxt -match '^\d+$') {
      $old = [DateTimeOffset]::FromUnixTimeSeconds([int64]$oldTxt).LocalDateTime
    }
    # 只认「这次提交之前 60 分钟内」的报告：重量门禁已经挪到 pre-push，
    # 几小时前的旧报告不能再冒充本次提交的门禁结果。
    $fresh = ($info.stamp -ne [datetime]::MinValue) -and
      ($info.stamp -ge $old.AddSeconds(-1)) -and
      ($info.stamp -ge (Get-Date).AddMinutes(-60))
  }

  if ($fresh -and $info -and $info.verdict -eq 'PASS') {
    $obj = [pscustomobject]@{
      gate     = $info.gate
      verdict  = $info.verdict
      reds     = $info.reds
      readings = $info.readings
      recorded = (Get-Date).ToString('o')
      subject  = $subj
    }
    Write-Note $h $obj
    $tag = if ($info.verdict -eq 'PASS') { 'GATED  ' } else { 'NO-GATE' }
    Add-Audit $tag $h $info.gate $info.verdict $subj
    if ($info.verdict -eq 'PASS' -and (Test-Path -LiteralPath $bypass)) {
      Remove-Item -LiteralPath $bypass -Force -ErrorAction SilentlyContinue
    }
    Write-Host ("[gate-note] {0} 写入真实门禁附注：{1} {2}" -f (ShortHash $h), $info.gate, $info.verdict)
  } else {
    $obj = [pscustomobject]@{
      gate     = ''
      verdict  = 'PENDING'
      reds     = ''
      readings = '等待 pre-push 全量门禁（gate.ps1 -Push）'
      recorded = (Get-Date).ToString('o')
      subject  = $subj
    }
    Write-Note $h $obj
    Add-Audit 'PENDING' $h '未验证' 'PENDING' $subj
    Write-Host ("[gate-note] {0} 记为 PENDING；push 前会跑全量门禁并补写结果。" -f (ShortHash $h))
  }
  exit 0
}

# ---------------------------------------------------------------- pre-push：给推送范围内的提交写结果
if ($RecordPush) {
  $dir = Get-LatestGateDir
  $info = if ($dir) { Get-ReportInfo $dir } else { $null }
  if ($ExitCode -eq 0) {
    $verdict = if ($info) { $info.verdict } else { 'PASS' }
    $gate = if ($info) { $info.gate } else { 'gate（报告缺失）' }
    $reds = if ($info) { $info.reds } else { '' }
    $read = if ($info) { $info.readings } else { '' }
  } elseif ($ExitCode -eq 3) {
    $verdict = 'BLOCKED'
    $gate = if ($info) { $info.gate } else { '' }
    $reds = '.gate-bypass 未销账（gate.ps1 退出码 3）'
    $read = ''
  } else {
    $verdict = 'FAIL'
    $gate = if ($info) { $info.gate } else { 'gate（无报告）' }
    $reds = if ($info -and $info.reds) { $info.reds } else { "gate.ps1 退出码 $ExitCode" }
    $read = if ($info) { $info.readings } else { '' }
  }

  $hashes = @(Get-PushCommits)
  foreach ($h in $hashes) {
    $subj = SubjectOf $h
    $obj = [pscustomobject]@{
      gate     = $gate
      verdict  = $verdict
      reds     = $reds
      readings = $read
      recorded = (Get-Date).ToString('o')
      subject  = $subj
    }
    Write-Note $h $obj
    $tag = if ($verdict -eq 'PASS') { 'GATED  ' } else { 'FAIL    ' }
    Add-Audit $tag $h $gate $verdict $subj
    Write-Host ("[gate-note] {0} → {1}（{2}）" -f (ShortHash $h), $verdict, $gate)
  }
  exit 0
}
