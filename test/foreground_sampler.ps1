# Mediary · 前台采样器
#
# 目的：证明「测试期间 mediary 一次都没把前台抢走」。
#
# 为什么要单独一个进程：门禁/压测的主进程里全是同步跑场景的代码，没有地方
# 插一个 500ms 的采样循环；这个脚本被主进程以隐藏窗口拉起，定时把
# `毫秒|pid|进程名|窗口标题` 追加到文件，主进程结束时放一个 stop 文件收工。
#
# 判据只有一条：采样到的前台窗口属于 `mediary` 就 FAIL——不是「持续多久」，
# 是「一次都不许」。采样序列本身写进报告，便于事后核对时间点。
#
# 归因（2026-12-19 用户要求）：用户手动点托盘图标也会把 mediary 变成前台，
# 那是用户操作，不是自动化抢的。每一行后面加一个归因字段：
#   u —— 命中 mediary，且 `GetLastInputInfo` 距现在 < 800ms：判定为用户输入引发
#   a —— 命中 mediary，但最近 800ms 没有任何输入：判定为自动化自己抢的
#   - —— 前台不是 mediary
# 只有 `a` 计入 FAIL；`u` 照样列出来，但按「用户操作」记录。

param(
  [Parameter(Mandatory = $true)][string]$Out,
  [Parameter(Mandatory = $true)][string]$StopFile,
  [int]$IntervalMs = 400,
  [string]$WatchName = 'mediary',
  [int]$UserInputMs = 800
)

$ErrorActionPreference = 'Continue'

if (-not ('FgSamplerApi' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public class FgSamplerApi {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
  [DllImport("kernel32.dll")] public static extern ulong GetTickCount64();
  public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
}
'@
}

Set-Content -LiteralPath $Out -Value '' -Encoding UTF8
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$buf = New-Object System.Collections.Generic.List[string]
$lastFlush = 0

while (-not (Test-Path -LiteralPath $StopFile)) {
  try {
    $h = [FgSamplerApi]::GetForegroundWindow()
    $fgPid = 0
    [void][FgSamplerApi]::GetWindowThreadProcessId($h, [ref]$fgPid)
    $sb = New-Object System.Text.StringBuilder 256
    [void][FgSamplerApi]::GetWindowTextW($h, $sb, 256)
    $name = ''
    if ($fgPid -gt 0) {
      $p = Get-Process -Id $fgPid -ErrorAction SilentlyContinue
      if ($p) { $name = $p.ProcessName }
    }
    $tag = '-'
    if ($name -ieq $WatchName) {
      # 最近一次键鼠输入距现在多久（毫秒）。差值用 32 位回绕修正。
      $idle = 999999
      try {
        $lii = New-Object FgSamplerApi+LASTINPUTINFO
        $lii.cbSize = [uint32][System.Runtime.InteropServices.Marshal]::SizeOf($lii)
        if ([FgSamplerApi]::GetLastInputInfo([ref]$lii)) {
          $tick = [uint32](([FgSamplerApi]::GetTickCount64()) -band 0xFFFFFFFF)
          $idle = [int]($tick - $lii.dwTime)
          if ($idle -lt 0) { $idle += 0x100000000 }
        }
      } catch {}
      if ($idle -lt $UserInputMs) { $tag = 'u' } else { $tag = 'a' }
    }
    $title = $sb.ToString().Replace('|', '/')
    $buf.Add(('{0}|{1}|{2}|{3}|{4}' -f $sw.ElapsedMilliseconds, $fgPid, $name, $title, $tag))
  } catch {}
  $now = $sw.ElapsedMilliseconds
  if ($buf.Count -ge 8 -or ($now - $lastFlush) -ge 4000) {
    try {
      Add-Content -LiteralPath $Out -Value $buf -Encoding UTF8
      $buf.Clear()
      $lastFlush = $now
    } catch {}
  }
  Start-Sleep -Milliseconds $IntervalMs
}

if ($buf.Count -gt 0) {
  try { Add-Content -LiteralPath $Out -Value $buf -Encoding UTF8 } catch {}
}
