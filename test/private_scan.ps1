# 推送前的隐私过滤扫描。
#
# 只回答一件事：本次要推上去的内容里，还有没有本机 / 本地私密信息。
# 不自动改写文件——替换口径写在 .trae/rules/project_rules.md 的
# 「推送前的隐私过滤」里，先替换、再提交、最后推送。
#
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File test/private_scan.ps1
#   powershell ... -File test/private_scan.ps1 -Range "origin/main..HEAD"
#   pre-push 会把 stdin 的范围文件传进来：-RangeFile <tmp>
#
# 退出码：0 = 干净；1 = 发现残留，禁止推送。

param(
  [string]$Range = 'origin/main..HEAD',
  [string]$RangeFile = '',
  [string[]]$Files = @()
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Invoke-Git([string[]]$a) { & git -C $root -c core.quotepath=false @a 2>$null }

# ---- 1. 收集要扫的范围 ----
$revs = New-Object System.Collections.Generic.List[string]
if ($RangeFile -and -not (Test-Path -LiteralPath $RangeFile)) {
  Write-Host "[private-scan] 范围文件不可见（$RangeFile），回退到 $Range" -ForegroundColor DarkYellow
}
if ($RangeFile -and (Test-Path -LiteralPath $RangeFile)) {
  foreach ($line in Get-Content -LiteralPath $RangeFile) {
    $parts = @($line -split '\s+' | Where-Object { $_ -ne '' })
    if ($parts.Count -ge 4) {
      $localSha = $parts[1]
      $remoteSha = $parts[3]
      if ($localSha -match '^0+$') { continue }  # 删除分支/标签，没有内容要扫
      if ($remoteSha -match '^0+$') {
        # 新分支：至少扫 tip 这一笔，避免整段历史误报。
        $revs.Add("$localSha^..$localSha")
      } else {
        $revs.Add("$remoteSha..$localSha")
      }
    }
  }
}
if ($revs.Count -eq 0) { $revs.Add($Range) }

$changedFiles = New-Object System.Collections.Generic.List[string]
foreach ($r in $revs) {
  foreach ($p in @(Invoke-Git @('diff', '--name-only', '--diff-filter=ACMR', $r))) {
    if ($p) { $changedFiles.Add($p) }
  }
}
$scanFiles = @()
if ($Files.Count -gt 0) {
  $scanFiles = @($Files | Sort-Object -Unique)
} else {
  $scanFiles = @($changedFiles | Sort-Object -Unique)
}
if ($scanFiles.Count -eq 0) {
  Write-Host '[private-scan] 没有要扫的文件' -ForegroundColor DarkYellow
  exit 0
}

# ---- 2. 规则 ----
# 允许出现的占位用户名（不区分大小写）。
$allowUsers = @('demo', 'user', 'public', 'shared', 'test', 'example', 'default')
$hits = New-Object System.Collections.Generic.List[string]
$binaryExt = '(?i)\.(png|jpg|jpeg|gif|webp|ico|bmp|dll|exe|so|dylib|pdf|zip|7z|rar|gz|mp4|mov|mkv|mp3|wav|flac|woff2?|ttf|otf|dmp|db)$'
$localUser = $env:USERNAME
$localHost = $env:COMPUTERNAME

foreach ($f in $scanFiles) {
  if ($f -match '^app/windows/third_party/') { continue }
  if ($f -match $binaryExt) { continue }
  $full = Join-Path $root $f
  if (-not (Test-Path -LiteralPath $full)) { continue }

  $bytes = [System.IO.File]::ReadAllBytes($full)
  if ($bytes.Length -eq 0) { continue }
  # 含 NUL 的按二进制处理，不逐行扫。
  if ([Array]::IndexOf($bytes, [byte]0) -ge 0) { continue }

  $text = [System.IO.File]::ReadAllText($full, [System.Text.Encoding]::UTF8)
  $lines = $text -split "`r?`n"
  for ($i = 0; $i -lt $lines.Length; $i++) {
    $ln = $lines[$i]
    $lineNo = $i + 1
    $pathHit = $false

    # 2.1 带真实用户名的绝对路径（Windows / macOS / Linux）。
    foreach ($m in [regex]::Matches($ln, '(?i)([A-Z]:[\\/]+Users[\\/]+)([^\\/\s"''<>]+)')) {
      $name = ($m.Groups[2].Value -replace '[^\w.-]+$', '')
      if ($name -and $allowUsers -notcontains $name.ToLowerInvariant() -and $name -notmatch '^[%<]') {
        $hits.Add("${f}:$lineNo 本机用户路径：$($m.Groups[1].Value)$name")
        $pathHit = $true
      }
    }
    foreach ($m in [regex]::Matches($ln, '(?i)(?<![A-Za-z]:)(/(?:home|Users)/)([^/\s"''<>]+)')) {
      $name = ($m.Groups[2].Value -replace '[^\w.-]+$', '')
      if ($name -and $allowUsers -notcontains $name.ToLowerInvariant() -and $name -notmatch '^[%<]' -and $name -ne 'Shared') {
        $hits.Add("${f}:$lineNo 本机用户路径：$($m.Groups[1].Value)$name")
        $pathHit = $true
      }
    }

    # 2.1b 直接出现的本机用户名 / 机器名（不在路径里也要拦）。
    if (-not $pathHit -and $localUser -and $ln.IndexOf($localUser, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
      $hits.Add("${f}:$lineNo 本机用户名：$localUser")
    }
    if ($localHost -and $ln.IndexOf($localHost, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
      $hits.Add("${f}:$lineNo 本机机器名：$localHost")
    }

    # 2.2 凭据 / 密钥。只报字段名，不回显值。
    foreach ($m in [regex]::Matches($ln, '(?i)\b(password|passwd|pwd|secret|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret)\b\s*[:=]\s*(\S{6,})')) {
      $val = $m.Groups[2].Value
      if ($val -notmatch '^[<%$]' -and $val -notmatch '^(changeme|example|redacted|\*\*\*|none|null|false|true)$') {
        $hits.Add("${f}:$lineNo 疑似凭据（$($m.Groups[1].Value)）：<不显示值>")
      }
    }
    if ($ln -match 'BEGIN (RSA|OPENSSH|EC|DSA|PGP) PRIVATE KEY') {
      $hits.Add("${f}:$lineNo 私钥块")
    }
    if ($ln -match '(AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{36}|xox[baprs]-[A-Za-z0-9-]{10,})') {
      $hits.Add("${f}:$lineNo 常见令牌格式")
    }

    # 2.3 个人邮箱。占位域名放行。
    foreach ($m in [regex]::Matches($ln, '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')) {
      $mail = $m.Value
      if ($mail -match '(?i)@(example\.(com|org|net)|test\.|localhost|users\.noreply\.github\.com)$') { continue }
      if ($mail -match '(?i)@(qq|163|126|gmail|outlook|hotmail|icloud|foxmail)\.') {
        $hits.Add("${f}:$lineNo 个人邮箱：$mail")
      }
    }
  }
}

# ---- 3. 结论 ----
if ($hits.Count -gt 0) {
  Write-Host '[private-scan] 发现本机 / 私密信息，禁止推送：' -ForegroundColor Red
  $hits | Select-Object -First 40 | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
  if ($hits.Count -gt 40) { Write-Host "  ... 还有 $($hits.Count - 40) 处" -ForegroundColor Red }
  Write-Host ''
  Write-Host '按 .trae/rules/project_rules.md「推送前的隐私过滤」做同义替换，重新提交后再推。'
  exit 1
}

Write-Host ("[private-scan] 通过（扫描 {0} 个文件）" -f $scanFiles.Count) -ForegroundColor Green
exit 0
