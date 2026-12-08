# Mediary · 原生窗口看护
#
# 为什么需要它：这台机器的显卡驱动偶发在纹理上传阶段让进程以 0xC0000005
# 直接消失——窗口出来几秒就没了，WER 里只有一条 flutter_windows.dll /
# nvwgf2umx 的访问违例，Dart 侧什么都抓不到。它不是每次必现（同一次构建
# 同日实测 6 次里崩 3 次），但双击一次就该拿到窗口，不能靠用户再点第二遍。
#
# 所以启动器不再直接 start exe，而是交给这个看护脚本：
#   * 正常关窗（退出码 0）→ 结束，不重启；
#   * 崩溃退出（非 0）→ 等 2 秒再拉起，最多 3 次；
#   * 每次进出都往 _ui_start.log 记一行，事后能看出「今天崩过几次」。
#
# 它自己用隐藏窗口跑，不占用户的注意力；进程很小，随窗口一起结束。

param(
  [Parameter(Mandatory = $true)][string]$Exe,
  [Parameter(Mandatory = $true)][string]$WorkDir,
  [int]$MaxTries = 3,
  [int]$CrashDelaySeconds = 2
)

$ErrorActionPreference = 'Stop'
$log = Join-Path $WorkDir '_ui_start.log'

function Write-Note([string]$text) {
  try {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $text
    Add-Content -LiteralPath $log -Value $line -Encoding UTF8
  } catch {}
}

for ($try = 1; $try -le $MaxTries; $try++) {
  try {
    $proc = Start-Process -FilePath $Exe -WorkingDirectory $WorkDir -PassThru
  } catch {
    Write-Note 'start failed: ' + $_.Exception.Message
    if ($try -lt $MaxTries) { Start-Sleep -Seconds $CrashDelaySeconds; continue }
    break
  }

  Write-Note ("start #{0} pid={1}" -f $try, $proc.Id)
  $proc.WaitForExit()
  $elapsed = [int]((Get-Date) - $proc.StartTime).TotalSeconds
  $code = $proc.ExitCode
  Write-Note ("exit  #{0} code={1} lived={2}s" -f $try, $code, $elapsed)

  # 0 = 用户正常关闭窗口；-1 也按正常看待，避免把人为结束当成崩溃反复拉起。
  if ($code -eq 0 -or $code -eq -1) { break }

  if ($try -lt $MaxTries) {
    Write-Note 'crashed, restarting'
    Start-Sleep -Seconds $CrashDelaySeconds
  } else {
    Write-Note ("gave up after {0} tries" -f $MaxTries)
  }
}