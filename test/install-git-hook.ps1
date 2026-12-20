# 把硬性提交门禁挂到 git 上
#
#   用法：
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\install-git-hook.ps1
#     powershell -NoProfile -ExecutionPolicy Bypass -File test\install-git-hook.ps1 -InitRepo
#
# 装完效果：
#   · 每次 `git commit` 前自动跑 test\gate.ps1 -Fast（回归 C8* + 压测 gate 档）；
#   · 每次 `git push` 前自动跑 test\gate.ps1 -Push（重建 + 全部回归 + 压测 full 档）；
#   · `--no-verify` 跳过时，post-commit 会记 NO-GATE 并落 .gate-bypass，
#     下一次提交直接被 gate.ps1（退出码 3）拒绝，直到补跑全量门禁通过。
#
# 钩子优先用 pwsh；没有 pwsh 时回退到 Windows PowerShell 5.1。

param([switch]$InitRepo)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot

if (-not (Test-Path -LiteralPath (Join-Path $project '.git'))) {
  if (-not $InitRepo) {
    Write-Host "这个目录还不是 git 仓库（没有 .git）。" -ForegroundColor Yellow
    Write-Host "想接 git 就加 -InitRepo 重跑；不想接 git，就每次提交前手动跑：" -ForegroundColor Yellow
    Write-Host "  powershell -NoProfile -ExecutionPolicy Bypass -File test\verify.ps1" -ForegroundColor White
    exit 1
  }
  Push-Location $project
  git init | Out-Null
  Pop-Location
  Write-Host "已执行 git init" -ForegroundColor Green
}

$hooks = Join-Path $project '.githooks'
New-Item -ItemType Directory -Force -Path $hooks | Out-Null

$pre = @'
#!/bin/sh
# Mediary 提交门禁（硬关卡）
#
# 默认口径：回归（run_all.ps1 -RequireAll，C8* 子集）+ 压测（stress.ps1 -RequireAll，gate 档）。
# 两个 runner 都只有 PASS / FAIL：原生崩溃、无证据退出、指标超线、该跑的检查被跳过，
# 全部拦。没有 "PASS-WITH-FLAKY" 这种放行状态。
#
# 想让这一次提交按全量跑（重建 + 全部回归 + 压测 full 档）：
#   MEDIARY_GATE=full git commit ...
#
# 不要 --no-verify：post-commit 会记 NO-GATE 并落 .gate-bypass，下一次提交直接被拒，
# 而且必须补跑全量门禁（test/gate.ps1 -ClearBypass）才能销账。
root=$(git rev-parse --show-toplevel)
if command -v pwsh >/dev/null 2>&1; then
  PS_BIN=pwsh
  PS_ARGS="-NoProfile"
else
  PS_BIN=powershell
  PS_ARGS="-NoProfile -ExecutionPolicy Bypass"
fi

echo "[Mediary] pre-commit: 跑 test/gate.ps1 ..."
if [ "$MEDIARY_GATE" = "full" ]; then
  "$PS_BIN" $PS_ARGS -File "$root/test/gate.ps1"
else
  "$PS_BIN" $PS_ARGS -File "$root/test/gate.ps1" -Fast
fi
code=$?
if [ $code -ne 0 ]; then
  echo "[Mediary] 门禁未通过（exit $code），提交已拒绝。"
  exit $code
fi
exit 0
'@

$prepush = @'
#!/bin/sh
# Mediary 推送门禁（硬关卡）
#
# 推送必须过全量：Release 重建 + 全部行为回归（RequireAll）+ 压测 full 档。
# 提交档（gate.ps1 -Fast）只覆盖高频路径，不能拿来放行推送。
root=$(git rev-parse --show-toplevel)
if command -v pwsh >/dev/null 2>&1; then
  PS_BIN=pwsh
  PS_ARGS="-NoProfile"
else
  PS_BIN=powershell
  PS_ARGS="-NoProfile -ExecutionPolicy Bypass"
fi

echo "[Mediary] pre-push: 跑全量门禁 test/gate.ps1 -Push ..."
"$PS_BIN" $PS_ARGS -File "$root/test/gate.ps1" -Push
code=$?
if [ $code -ne 0 ]; then
  echo "[Mediary] 推送门禁未通过（exit $code），推送已拒绝。"
  exit $code
fi
exit 0
'@

$post = @'
#!/bin/sh
# Mediary 提交后审计：post-commit 是 `--no-verify` 跳不过的钩子，所以「跳过门禁」
# 这件事一定留痕（_gate_audit.log 的 NO-GATE 行），并落 .gate-bypass 挡住下一次提交。
root=$(git rev-parse --show-toplevel)
if command -v pwsh >/dev/null 2>&1; then
  PS_BIN=pwsh
  PS_ARGS="-NoProfile"
else
  PS_BIN=powershell
  PS_ARGS="-NoProfile -ExecutionPolicy Bypass"
fi
"$PS_BIN" $PS_ARGS -File "$root/test/commit_audit.ps1"
exit 0
'@

$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $hooks 'pre-commit'), ($pre -replace "`r`n", "`n"), $utf8)
[System.IO.File]::WriteAllText((Join-Path $hooks 'post-commit'), ($post -replace "`r`n", "`n"), $utf8)
[System.IO.File]::WriteAllText((Join-Path $hooks 'pre-push'), ($prepush -replace "`r`n", "`n"), $utf8)

Push-Location $project
git config --local core.hooksPath .githooks
Pop-Location

Write-Host "已写入 .githooks\pre-commit、post-commit、pre-push，并设置 core.hooksPath=.githooks" -ForegroundColor Green
Write-Host "此后每次 git commit / git push 都会先跑门禁；--no-verify 会留痕并挡住下一次提交。" -ForegroundColor Green
