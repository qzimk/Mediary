# Mediary 提交前门禁（硬关卡）
#
#   用法（PowerShell 5.1 或 pwsh 均可）：
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1            # 全量
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1 -Fast      # 快速档（不重建，C8）
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1 -ClearBypass -Fast
#         ^ 上一次提交用 --no-verify 绕过门禁后，用这条补验证并销账
#
# 退出码：0 = 允许提交；1 = 门禁未通过；3 = 存在未销账的绕过记录（先 -ClearBypass）。
#
# 这是「提交」这个动作的唯一判定点：.githooks/pre-commit 调它。
#
# 判定口径（谁能拦提交）：
#   · FAIL 才拦——Dart 异常、断言不过、帧预算超标、进程正常退出、页面回退错位，
#     这些是代码问题，必须改。
#   · FLAKY 不拦——原生崩溃（0xC0000005/0xC0000409，GPU 驱动把进程送走）、渲染停摆、
#     截图把进程带走，这些是这台机器的环境问题（见 test\README.md「五、环境级不稳定」），
#     只记录、写进报告，不靠骰子决定能不能提交。
#
# 不需要 `git commit --no-verify`。真要绕，客户端拦不住，但：
#   · post-commit 会写 _gate_audit.log 的 NO-GATE 行，并落 .gate-bypass 标记；
#   · 下一次提交会被本脚本以退出码 3 直接拒绝，直到用 -ClearBypass 补跑通过。

param(
  [switch]$Fast,
  [switch]$Build,
  [switch]$ClearBypass
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$runner = Join-Path $PSScriptRoot 'run_all.ps1'
$bypass = Join-Path $project '.gate-bypass'

if (-not (Test-Path -LiteralPath $runner)) {
  Write-Host "找不到 run_all.ps1" -ForegroundColor Red
  exit 2
}

# 上一次提交绕过门禁留下的债：不补验证，后续提交一律拒绝。
if ((Test-Path -LiteralPath $bypass) -and -not $ClearBypass) {
  Write-Host "=== 门禁拒绝：检测到未销账的绕过记录 ===" -ForegroundColor Red
  Write-Host "上一次提交没有经过门禁（--no-verify），记录在 .gate-bypass。" -ForegroundColor Yellow
  Write-Host "先补验证再提交：" -ForegroundColor Yellow
  Write-Host "  powershell -NoProfile -ExecutionPolicy Bypass -File test\gate.ps1 -ClearBypass -Fast" -ForegroundColor White
  exit 3
}

# 这台机器没有 pwsh（只装了 Windows PowerShell 5.1）时也能跑门禁。
$psExe = 'powershell.exe'
if (Get-Command pwsh -ErrorAction SilentlyContinue) { $psExe = 'pwsh' }
$argsList = @('-NoProfile')
if ($psExe -eq 'powershell.exe') { $argsList += @('-ExecutionPolicy', 'Bypass') }
$argsList += @('-File', $runner)
if ($Fast) {
  if (-not $Build) { $argsList += '-SkipBuild' }
  # 快速档挑的是「每次提交都可能碰坏的地方」：进程能不能活、触底加载与滚轮跟不
  # 跟手（C8 同时产出 F4 进页构建与 F6 滚轮两个数），加上 analyze 与 F1。
  $argsList += @('-Only', 'C8*')
} else {
  Write-Host "（全量含 Release 重建，约 7–10 分钟；日常提交用 -Fast）" -ForegroundColor DarkGray
}

Write-Host "=== 提交门禁开始（$(if ($Fast) { '快速' } else { '全量' })）===" -ForegroundColor Cyan
& $psExe @argsList
$code = $LASTEXITCODE

if ($code -eq 0) {
  if (Test-Path -LiteralPath $bypass) {
    Remove-Item -LiteralPath $bypass -Force -ErrorAction SilentlyContinue
    Write-Host "=== 补验证通过，已清除 .gate-bypass ===" -ForegroundColor Green
  }
  Write-Host "=== 门禁通过，可以提交 ===" -ForegroundColor Green
  exit 0
}

Write-Host "=== 门禁未通过，本次不允许提交 ===" -ForegroundColor Red
Write-Host "看最新报告：$PSScriptRoot\reports\ 里时间最新的那份 report.md" -ForegroundColor Yellow
exit 1
