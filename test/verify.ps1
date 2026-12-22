# Mediary 硬性验证入口
#
#   用法（PowerShell 5.1 或 pwsh 均可）：
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\verify.ps1
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\verify.ps1 -Fast
#
# 它做三件事，任何一步不过都返回非 0：
#   1. 有 .gate-bypass（上次提交绕过门禁）→ 直接失败，除非 -ClearBypass 补验证；
#   2. 跑 test\gate.ps1（真正的回归门禁）；
#   3. 检查 HEAD 的审计行：如果 HEAD 是 NO-GATE，默认告警（历史欠账），
#      加 -AuditHead 则视为失败（用于 CI / 提交后复核）。
#
# 也就是说：日常只需要认准 `test\verify.ps1` 这一个入口。不要用
# `git commit --no-verify` 绕过；绕过后既留痕，也会挡住下一次提交。

param(
  [switch]$Fast,
  [switch]$ClearBypass,
  [switch]$AuditHead
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$gate = Join-Path $PSScriptRoot 'gate.ps1'
$bypass = Join-Path $root '.gate-bypass'
$log = Join-Path $root '_gate_audit.log'

if ((Test-Path -LiteralPath $bypass) -and -not $ClearBypass) {
  Write-Host "=== 验证失败：存在未销账的绕过记录 .gate-bypass ===" -ForegroundColor Red
  Write-Host "补验证（全量，不能用快档销账）：powershell -NoProfile -ExecutionPolicy Bypass -File test\verify.ps1 -ClearBypass" -ForegroundColor Yellow
  exit 1
}

$psExe = 'powershell.exe'
if (Get-Command pwsh -ErrorAction SilentlyContinue) { $psExe = 'pwsh' }
$argsList = @('-NoProfile')
if ($psExe -eq 'powershell.exe') { $argsList += @('-ExecutionPolicy', 'Bypass') }
$argsList += @('-File', $gate)
if ($ClearBypass) {
  # 销账必须全量：快档只覆盖高频路径，不足以证明"绕过的这次提交没问题"。
  if ($Fast) { Write-Host "补验证按全量执行：忽略 -Fast。" -ForegroundColor Yellow }
  $argsList += '-ClearBypass'
}
elseif ($Fast) { $argsList += '-Fast' }

& $psExe @argsList
$code = $LASTEXITCODE
if ($code -ne 0) {
  Write-Host "=== 验证失败：门禁未通过（exit $code）===" -ForegroundColor Red
  exit $code
}

if (Test-Path -LiteralPath $bypass) {
  Write-Host "=== 验证失败：门禁已通过，但 .gate-bypass 未清除 ===" -ForegroundColor Red
  exit 1
}

$hash = (& git -C $root rev-parse --short HEAD 2>$null | Select-Object -First 1)
if ($hash -and (Test-Path -LiteralPath $log)) {
  $esc = [regex]::Escape($hash)
  # 审计日志是追加的；同一个 hash 可能先被误记 NO-GATE、后被补记 GATED。以最后一行为准。
  $rows = @(Select-String -LiteralPath $log -Pattern ("^(GATED|NO-GATE|PENDING)\s+" + $esc + "\s") -ErrorAction SilentlyContinue)
  $lastTag = $null
  if ($rows.Count -gt 0) {
    $last = $rows[$rows.Count - 1].Line
    if ($last -match '^GATED') { $lastTag = 'GATED' }
    elseif ($last -match '^PENDING') { $lastTag = 'PENDING' }
    else { $lastTag = 'NO-GATE' }
  }
  if ($lastTag -eq 'PENDING') {
    if ($AuditHead) {
      Write-Host ("=== 验证失败：HEAD {0} 还没有 pre-push 门禁结果（PENDING）===" -f $hash) -ForegroundColor Red
      exit 1
    }
    Write-Host ("[Mediary] 提示：HEAD {0} 是 PENDING（提交档只做轻量检查）；push 前会跑全量门禁。" -f $hash) -ForegroundColor DarkYellow
  }
  elseif ($lastTag -eq 'NO-GATE') {
    if ($AuditHead) {
      Write-Host ("=== 验证失败：HEAD {0} 是绕过门禁的提交（NO-GATE）===" -f $hash) -ForegroundColor Red
      exit 1
    }
    Write-Host ("[Mediary] 注意：HEAD {0} 是历史绕过提交（NO-GATE）。本次通过的新提交会覆盖它。" -f $hash) -ForegroundColor DarkYellow
  }
  elseif ($null -eq $lastTag) {
    Write-Host ("[Mediary] 提示：HEAD {0} 没有审计行（可能是装门禁前的旧提交），本次只校验工作区。" -f $hash) -ForegroundColor DarkYellow
  }
}

Write-Host "=== 验证通过 ===" -ForegroundColor Green
exit 0
