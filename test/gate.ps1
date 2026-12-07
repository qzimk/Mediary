# Mediary 提交前门禁
#
#   用法：pwsh -File test\gate.ps1            # 全量（重建 + 全部行为场景）
#         pwsh -File test\gate.ps1 -Fast      # 快速档（不重建，只跑启动 + C8 滚轮/触底加载 + 断言）
#
# 退出码 0 = 允许提交；非 0 = 拒绝提交（并把最近的失败场景打出来）。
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
# 所以不需要 `git commit --no-verify`：代码真没问题时，这一档一定放行。

param(
  [switch]$Fast,
  [switch]$Build        # 加 -Fast 仍想重建时传这个
)

$ErrorActionPreference = 'Stop'
$runner = Join-Path $PSScriptRoot 'run_all.ps1'

if (-not (Test-Path -LiteralPath $runner)) {
  Write-Host "找不到 run_all.ps1" -ForegroundColor Red
  exit 2
}

$argsList = @('-NoProfile', '-File', $runner)
if ($Fast) {
  if (-not $Build) { $argsList += '-SkipBuild' }
  # 快速档挑的是「每次提交都可能碰坏的地方」：进程能不能活、触底加载与滚轮跟不
  # 跟手（C8 同时产出 F4 进页构建与 F6 滚轮两个数），加上 analyze 与 F1。
  $argsList += @('-Only', 'C8*')
} else {
  Write-Host "（全量含 Release 重建，约 7–10 分钟；日常提交用 -Fast）" -ForegroundColor DarkGray
}

Write-Host "=== 提交门禁开始（$(if ($Fast) { '快速' } else { '全量' })）===" -ForegroundColor Cyan
& pwsh @argsList
$code = $LASTEXITCODE

if ($code -eq 0) {
  Write-Host "=== 门禁通过，可以提交 ===" -ForegroundColor Green
  exit 0
}

Write-Host "=== 门禁未通过，本次不允许提交 ===" -ForegroundColor Red
Write-Host "看最新报告：$PSScriptRoot\reports\ 里时间最新的那份 report.md" -ForegroundColor Yellow
exit 1