# 轻量提交前检查（pre-commit 调用）
#
# 这里**不跑门禁**：重量门禁在 pre-push（test\gate.ps1 -Push）。
# 目标是在 2–5 秒内挡住明显不该进仓库的东西：
#   1. 暂存清单里的取证/构建/日志/大文件；
#   2. `git diff --cached --check`（冲突标记、行尾空白）；
#   3. 暂存 .ps1 的语法；暂存 .dart 的格式（默认只告警，MEDIARY_LIGHT_STRICT=1 时阻断）。
#
# 跳过格式检查：$env:MEDIARY_LIGHT_SKIP_FORMAT=1
# 强制格式阻断：$env:MEDIARY_LIGHT_STRICT=1

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.Generic.List[string]

# git 输出的中文路径按 UTF-8 读，否则 PS5 会按 GBK 解成乱码，后面的 Test-Path 直接炸。
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Invoke-Git([string[]]$a) { & git -C $root -c core.quotepath=false @a 2>$null }

$staged = @(Invoke-Git @('diff', '--cached', '--name-only', '--diff-filter=ACMR'))
if ($staged.Count -eq 0) {
  Write-Host '[pre-commit] 没有暂存文件，跳过。'
  exit 0
}

# ---- 1. 暂存清单：不该进仓库的路径 ----
# 取证截图/日志、门禁报告、构建产物、索引缓存、上传附件、二进制大包。
$deny = @(
  '^_trace\.(log|on|enabled)$',
  '^_cmd\.req$',
  '^_shot\.req$',
  '^_gate_audit\.log$',
  '^\.gate-bypass$',
  '^\.gate-pending$',
  '(^|/)test/reports/',
  '(^|/)app/build/',
  '(^|/)app/\.dart_tool/',
  '(^|/)service/\.cache/',
  '(^|/)\.trae/attachments/',
  '\.(dmp|zip|7z|rar|exe|msi|pdb)$'
)
foreach ($p in $staged) {
  foreach ($rx in $deny) {
    if ($p -match $rx) {
      $failures.Add("暂存了不该提交的路径：$p（匹配 /$rx/）")
      break
    }
  }
}

# ---- 2. 冲突标记 / 行尾空白 ----
$check = @(Invoke-Git @('diff', '--cached', '--check'))
if ($check.Count -gt 0) {
  $failures.Add("git diff --cached --check 报错：`n" + (($check | Select-Object -First 8) -join "`n"))
}

# ---- 3. 暂存 .ps1 语法 + 大文件 ----
foreach ($p in $staged) {
  $full = Join-Path $root $p
  if (-not (Test-Path -LiteralPath $full)) { continue }
  $sizeTxt = (Invoke-Git @('cat-file', '-s', ":$p")) | Select-Object -First 1
  if ($sizeTxt -match '^\d+$' -and [int64]$sizeTxt -gt 5MB) {
    $failures.Add(("文件太大（{0:N1} MB，上限 5 MB）：{1}" -f ([int64]$sizeTxt / 1MB), $p))
  }
  if ($p -match '\.ps1$') {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($full, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors -and $errors.Count -gt 0) {
      $failures.Add(("PowerShell 语法错误：{0}（{1}）" -f $p, $errors[0].Message))
    }
  }
}

# ---- 4. 暂存 .dart 格式（可选；工具链缺失只告警） ----
$dartFiles = @($staged | Where-Object { $_ -match '\.dart$' -and (Test-Path -LiteralPath (Join-Path $root $_)) })
if ($dartFiles.Count -gt 0 -and $env:MEDIARY_LIGHT_SKIP_FORMAT -ne '1') {
  $dart = $null
  $cmd = Get-Command dart -ErrorAction SilentlyContinue
  if ($cmd) { $dart = $cmd.Source }
  if (-not $dart) {
    $guess = ($env:USERPROFILE + '\flutter\flutter\bin\cache\dart-sdk\bin\dart.exe')
    if (Test-Path -LiteralPath $guess) { $dart = $guess }
  }
  if (-not $dart) {
    Write-Host '[pre-commit] 找不到 dart，跳过格式检查（只告警）。' -ForegroundColor DarkYellow
  } else {
    Push-Location $root
    try {
      $out = & $dart format --output=none --set-exit-if-changed @dartFiles 2>&1
      if ($LASTEXITCODE -ne 0) {
        $msg = "Dart 格式未通过（先跑 dart format）：`n" + (($out | Select-Object -First 8) -join "`n")
        if ($env:MEDIARY_LIGHT_STRICT -eq '1') {
          $failures.Add($msg)
        } else {
          Write-Host '[pre-commit] Dart 格式告警（默认不阻断；MEDIARY_LIGHT_STRICT=1 可强制）：' -ForegroundColor DarkYellow
          Write-Host $msg -ForegroundColor DarkYellow
        }
      }
    } finally { Pop-Location }
  }
}

# ---- 5. 代码根本对不对：analyze（只把 error 当失败）+ 单测 ----
#
# 这一档只回答「代码能不能跑」：静态分析 + 单测；UI 行为回归、压测、截图比对
# 全部留在 pre-push（gate.ps1 -Push），不在这里拖慢提交。
# 暂存里没有 .dart 时不跑：纯文档/脚本提交跑一遍是白等一分钟。
function Invoke-Native([scriptblock]$Block) {
  # PS5 下 $ErrorActionPreference='Stop' 会把原生 stderr 当终止错误；
  # flutter analyze/test 即便只有 info 也会非 0 退出并写 stderr，必须降级捕获。
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $code = 0
  try {
    $out = & $Block 2>&1
    $code = $LASTEXITCODE
  }
  finally { $ErrorActionPreference = $old }
  return [pscustomobject]@{ Output = @($out); Code = $code }
}

$dartStaged = @($staged | Where-Object { $_ -match '\.dart$' })
$auditLine = $null
if ($dartStaged.Count -eq 0) {
  Write-Host '[pre-commit] 没有 .dart 暂存，跳过 analyze / 单测。' -ForegroundColor DarkYellow
}
elseif ($env:MEDIARY_LIGHT_SKIP_VERIFY -eq '1') {
  Write-Host '[pre-commit] MEDIARY_LIGHT_SKIP_VERIFY=1：跳过 analyze / 单测（仅本机临时用，推送门禁照跑）。' -ForegroundColor DarkYellow
}
else {
  $flutter = $null
  # 本机 \flutter\flutter 是 version=0.0.0-unknown 的克隆目录（连 PATH 里的 flutter 也可能指它），
  # 拿它当 FLUTTER_ROOT 会让 custom_lint 内部的 pub 求解拒绝 flutter sdk 依赖；
  # 因此对每个候选都校验 flutter.version.json，优先带真实版本号的。
  $hints = @()
  $fc = Get-Command flutter -ErrorAction SilentlyContinue
  if ($fc) { $hints += $fc.Source }
  $hints += ($env:USERPROFILE + '\flutter\bin\flutter.bat')
  $hints += ($env:USERPROFILE + '\flutter\flutter\bin\flutter.bat')
  foreach ($cand in $hints) {
    if (-not (Test-Path -LiteralPath $cand)) { continue }
    $sdkRoot = Split-Path -Parent (Split-Path -Parent $cand)
    $ver = Join-Path $sdkRoot 'bin\cache\flutter.version.json'
    if ((Test-Path -LiteralPath $ver) -and ((Get-Content -LiteralPath $ver -Raw) -notmatch '0\.0\.0-unknown')) { $flutter = $cand; break }
  }
  if (-not $flutter -and $hints.Count -gt 0) { $flutter = $hints[0] }
  if (-not $flutter) {
    $failures.Add('找不到 flutter（PATH 与默认路径都没有），无法跑 analyze / 单测')
  }
  else {
    $tAll = Get-Date
    Push-Location (Join-Path $root 'app')
    try {
      $t0 = Get-Date
      $r = Invoke-Native { & $flutter analyze --no-pub }
      # custom_lint 的私有规则必须显式跑 CLI：新版分析器会提示 legacy 插件迁移，
      # 不能只凭 analyze 没有报错就假设项目规则已经执行。
      $dartExe = Join-Path (Split-Path -Parent $flutter) 'cache\dart-sdk\bin\dart.exe'
      # custom_lint 会自行跑一次 pub get；用 dart 而非 flutter 调用时，
      # 只有 FLUTTER_ROOT 在场才能解析 `sdk: flutter` 依赖，否则依赖求解必失败。
      $flutterRootOld = $env:FLUTTER_ROOT
      $env:FLUTTER_ROOT = Split-Path -Parent (Split-Path -Parent $flutter)
      $lint = if (Test-Path -LiteralPath $dartExe) {
        Invoke-Native { & $dartExe run custom_lint }
      } else {
        [pscustomobject]@{ Output = @("找不到 Dart: $dartExe"); Code = 1 }
      }
      $env:FLUTTER_ROOT = $flutterRootOld
      # custom_lint 启动前会自己跑一次 pub get；本机离线/代理抽风时它会以「求依赖失败」退出，
      # 那不是规则问题，不能拿来卡提交（真正的规则违规会在推送门禁里再跑一遍）。
      $lintText = (@($lint.Output) -join "`n")
      $lintEnvBroken = ($lint.Code -ne 0) -and ($lintText -match 'version solving failed|SocketException|Got socket error|socket error|rate limit|OS Error')
      if ($lintEnvBroken) {
        Write-Host '[pre-commit] custom_lint 未能启动（依赖解析/网络），记 SKIP；推送门禁会再跑。' -ForegroundColor DarkYellow
      }
      $anSec = [int]((Get-Date) - $t0).TotalSeconds
      $errs = @($r.Output | Where-Object { $_ -match '^\s*error\s+-' })
      $analyzeOk = ($errs.Count -eq 0 -and ($lint.Code -eq 0 -or $lintEnvBroken))
      if ($errs.Count -gt 0) {
        $failures.Add(("dart analyze 有 {0} 个 error：`n{1}" -f $errs.Count, (($errs | Select-Object -First 8) -join "`n")))
      }
      if ($lint.Code -ne 0 -and -not $lintEnvBroken) {
        $failures.Add("custom_lint 私有规则未通过：`n" + (($lint.Output | Select-Object -Last 20) -join "`n"))
      }
      # 后端与 test 1.34 的 analyzer 主版本不同，不能强塞同一 custom_lint 插件；
      # 改 service 生产代码时，执行等价文件契约测试，避免后端规则只存在于本地手动命令。
      if ((Test-Path -LiteralPath $dartExe) -and @($staged | Where-Object { $_ -like 'service/*.dart' }).Count -gt 0) {
        Push-Location (Join-Path $root 'service')
        $serviceContract = Invoke-Native { & $dartExe test test/file_contract_test.dart }
        Pop-Location
        if ($serviceContract.Code -ne 0) {
          $failures.Add("service 文件契约测试未通过：`n" + (($serviceContract.Output | Select-Object -Last 20) -join "`n"))
        }
      }

      $t1 = Get-Date
      $rt = Invoke-Native { & $flutter test --no-pub }
      $testSec = [int]((Get-Date) - $t1).TotalSeconds
      $testOk = ($rt.Code -eq 0)
      if (-not $testOk) {
        # 首次红再给一次机会：用户 2026-12-21 裁定的「偶发」档只管单测首次失败，
        # 这里不重跑失败文件（脚本要简单），重跑整批一次。
        $rt2 = Invoke-Native { & $flutter test --no-pub }
        if ($rt2.Code -eq 0) {
          $testOk = $true
          $rt = $rt2
          $note = '（首次失败、重跑通过 → 偶发，不计 FAIL）'
          Write-Host ("[pre-commit] 单测首次失败、重跑通过{0}" -f $note) -ForegroundColor Yellow
        }
      }
      $testTail = (@($rt.Output | Where-Object { $_ -match 'All tests passed|Some tests failed|failed' } | Select-Object -Last 2) -join ' / ')
      if (-not $testOk) {
        $failures.Add(("单测未通过（{0}s）：`n{1}" -f $testSec, (($rt.Output | Select-Object -Last 30) -join "`n")))
      }
      $totalSec = [int]((Get-Date) - $tAll).TotalSeconds
      $verdict = if ($analyzeOk -and $testOk) { 'PASS' } else { 'FAIL' }
      Write-Host ("[pre-commit] 提交档：analyze {0}s（{1}）/ 单测 {2}s（{3}）/ 合计 {4}s {5}" -f `
          $anSec, $(if ($analyzeOk) { 'no error' } else { 'error' }), $testSec, `
          $(if ($testOk) { '全绿' } else { '有红' }), $totalSec, $testTail) -ForegroundColor $(if ($verdict -eq 'PASS') { 'Green' } else { 'Red' })
      # 记账：哪一档、跑了什么、耗时多少（每轮一行，方便事后对账）。
      $auditLine = ("PRE-COMMIT 提交档  analyze={0}s tests={1}s 合计={2}s 结果={3}" -f $anSec, $testSec, $totalSec, $verdict)
    }
    finally { Pop-Location }
  }
}
if ($auditLine) {
  try {
    Add-Content -LiteralPath (Join-Path $root '_gate_audit.log') -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $auditLine) -Encoding utf8
  }
  catch { }
}

if ($failures.Count -gt 0) {  Write-Host ''
  Write-Host '[pre-commit] 轻量检查未通过：' -ForegroundColor Red
  foreach ($f in $failures) { Write-Host "  - $f" -ForegroundColor Red }
  Write-Host ''
  Write-Host '只改了暂存清单/格式的话，修好后重新 git add；重量门禁在 push 前才跑。'
  exit 1
}

Write-Host ("[pre-commit] 轻量检查通过（{0} 个文件）；重量门禁在 pre-push。" -f $staged.Count) -ForegroundColor Green
exit 0
