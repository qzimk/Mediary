# Mediary 提交前门禁
#
#   用法：pwsh -File test\gate.ps1            # 全量（构建 + 全部行为）
#         pwsh -File test\gate.ps1 -Fast      # 只跑 analyze + 单测 + 关键路径（不重新构建）
#
# 退出码 0 = 允许提交；非 0 = 拒绝提交（并把最近的失败场景打出来）。
#
# 这是「提交」这个动作的唯一判定点：仓库以后接 git 就由 .githooks/pre-commit 调它，
# 没接 git 就用人手在提交前敲这一条。

param([switch]$Fast)

$ErrorActionPreference = 'Stop'
$runner = Join-Path $PSScriptRoot 'run_all.ps1'

if (-not (Test-Path -LiteralPath $runner)) {
  Write-Host "找不到 run_all.ps1" -ForegroundColor Red
  exit 2
}

$argsList = @('-NoProfile', '-File', $runner)
if ($Fast) { $argsList += @('-SkipBuild', '-Only', '*') }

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