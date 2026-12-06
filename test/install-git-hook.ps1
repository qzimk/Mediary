# 把「提交前门禁」挂到 git 上（可选，仓库现在还不是 git）
#
#   用法：
#     pwsh -File test\install-git-hook.ps1             # 已经 git init 过：只装钩子
#     pwsh -File test\install-git-hook.ps1 -InitRepo   # 没 init：先 git init 再装钩子
#
# 装完效果：每次 `git commit` 前自动跑 test\gate.ps1，未通过则提交被拒。
# 想临时跳过（明确知道自己在干什么时）：git commit --no-verify

param([switch]$InitRepo)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot

if (-not (Test-Path -LiteralPath (Join-Path $project '.git'))) {
  if (-not $InitRepo) {
    Write-Host "这个目录还不是 git 仓库（没有 .git）。" -ForegroundColor Yellow
    Write-Host "想接 git 就加 -InitRepo 重跑；不想接 git，就每次提交前手动跑：" -ForegroundColor Yellow
    Write-Host "  pwsh -File test\gate.ps1" -ForegroundColor White
    exit 1
  }
  Push-Location $project
  git init | Out-Null
  Pop-Location
  Write-Host "已执行 git init" -ForegroundColor Green
}

# 仓库内钩子目录（跟着仓库走，不依赖单个机器的 .git/hooks）
$hooks = Join-Path $project '.githooks'
New-Item -ItemType Directory -Force -Path $hooks | Out-Null

$hookFile = Join-Path $hooks 'pre-commit'
$body = @'
#!/bin/sh
# Mediary 提交前门禁：跑全量回归，失败则拒绝提交。
# 快速自查可用：pwsh -File test\gate.ps1 -Fast
echo "[Mediary] pre-commit: 跑 test/gate.ps1 ..."
pwsh -NoProfile -File "$(git rev-parse --show-toplevel)/test/gate.ps1"
if [ $? -ne 0 ]; then
  echo "[Mediary] 门禁未通过，提交已拒绝。"
  exit 1
fi
exit 0
'@
Set-Content -LiteralPath $hookFile -Value $body -Encoding utf8 -NoNewline

Push-Location $project
git config core.hooksPath .githooks
Pop-Location

Write-Host "已写入 $hookFile 并设置 core.hooksPath=.githooks" -ForegroundColor Green
Write-Host "此后每次 git commit 都会先跑全量回归。" -ForegroundColor Green