# 把 Mediary 的 git 钩子接到仓库上
#
#   用法：
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\install-git-hook.ps1
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\install-git-hook.ps1 -InitRepo
#
# 装完效果：
#   · pre-commit：轻量检查（暂存清单、冲突标记、.ps1 语法、.dart 格式），不跑门禁；
#   · commit-msg：校验 docs/COMMITS.md 的约定式前缀；
#   · post-commit：写 git notes（refs/notes/gate）与 _gate_audit.log，不写 .gate-bypass；
#   · pre-push：跑 gate.ps1 -Push（全量），把 PASS/FAIL 写进 notes 后再放行/拒绝。
#
# 钩子文件本身在 .githooks/ 里（随仓库走）；这里只校验存在并设置 core.hooksPath。

param([switch]$InitRepo)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot

if (-not (Test-Path -LiteralPath (Join-Path $project '.git'))) {
  if (-not $InitRepo) {
    Write-Host "这个目录还不是 git 仓库（没有 .git）。" -ForegroundColor Yellow
    Write-Host "想接 git 就加 -InitRepo 重跑。" -ForegroundColor Yellow
    exit 1
  }
  Push-Location $project
  git init | Out-Null
  Pop-Location
  Write-Host "已执行 git init" -ForegroundColor Green
}

$hooks = Join-Path $project '.githooks'
$required = @(
  (Join-Path $hooks 'pre-commit'),
  (Join-Path $hooks 'commit-msg'),
  (Join-Path $hooks 'post-commit'),
  (Join-Path $hooks 'pre-push'),
  (Join-Path $PSScriptRoot 'precommit_light.ps1'),
  (Join-Path $PSScriptRoot 'gate_note.ps1')
)
$missing = @($required | Where-Object { -not (Test-Path -LiteralPath $_) })
if ($missing.Count -gt 0) {
  Write-Host "缺少钩子/脚本文件：" -ForegroundColor Red
  foreach ($m in $missing) { Write-Host "  - $m" -ForegroundColor Red }
  Write-Host "先把 .githooks/ 与 test/ 下的对应文件补齐，再重跑本脚本。" -ForegroundColor Yellow
  exit 1
}

Push-Location $project
git config --local core.hooksPath .githooks
$current = (git config --local --get core.hooksPath)
Pop-Location

Write-Host "core.hooksPath = $current" -ForegroundColor Green
Write-Host "已接好四个钩子：pre-commit（轻量）、commit-msg（前缀）、post-commit（notes）、pre-push（全量门禁）" -ForegroundColor Green
Write-Host "重量门禁在 push 前；提交层不再跑 6–9 分钟门禁。" -ForegroundColor Yellow
