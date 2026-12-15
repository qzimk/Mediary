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

# 2026-12-11：窗口偶尔会以「存在但不可见」的状态创建（进程活着、hwnd 在，
# WS_VISIBLE 没置上）。这种实例用户看不到、也关不掉，而启动器按进程判断
# 「已经在运行」，于是双击再也不会启动新窗口。这里在启动后把隐藏/最小化的
# 窗口叫回来，兜住这一类失败。
# 注意：C# 源码用字符串数组拼，不用 here-string——PS5 的 here-string 终止符
# 在 LF 行尾下解析失败，而本文件是 LF。
if (-not ('MediaryWindowApi' -as [type])) {
  $winApiSource = @(
    'using System;',
    'using System.Runtime.InteropServices;',
    'public static class MediaryWindowApi {',
    '  delegate bool EnumProc(IntPtr h, IntPtr l);',
    '  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);',
    '  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);',
    '  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);',
    '  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);',
    '  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);',
    '  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);',
    '  public static int Restore(uint target) {',
    '    int acted = 0;',
    '    EnumWindows(delegate(IntPtr h, IntPtr l) {',
    '      uint p;',
    '      GetWindowThreadProcessId(h, out p);',
    '      if (p == target && (!IsWindowVisible(h) || IsIconic(h))) {',
    '        ShowWindow(h, 9);',
    '        SetForegroundWindow(h);',
    '        acted++;',
    '      }',
    '      return true;',
    '    }, IntPtr.Zero);',
    '    return acted;',
    '  }',
    '}'
  ) -join "`n"
  Add-Type -TypeDefinition $winApiSource
}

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

  # 等窗口真正出现；8 秒还没有就把隐藏的窗口叫回来。
  for ($w = 0; $w -lt 16; $w++) {
    Start-Sleep -Milliseconds 500
    if ($proc.HasExited -or $proc.MainWindowHandle -ne 0) { break }
  }
  if (-not $proc.HasExited -and $proc.MainWindowHandle -eq 0) {
    try {
      if ([MediaryWindowApi]::Restore([uint32]$proc.Id) -gt 0) { Write-Note 'window was hidden, restored' }
    } catch {
      Write-Note ('restore window failed: ' + $_.Exception.Message)
    }
  }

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