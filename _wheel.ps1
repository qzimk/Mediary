param(
  [int]$clicks = 3,      # 正数=向下滚，负数=向上滚
  [int]$px = 800,        # 窗口内坐标
  [int]$py = 400,
  [int]$sleepMs = 60
)
Add-Type -Namespace W -Name N -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
public struct RECT { public int Left, Top, Right, Bottom; }
'@ -ErrorAction SilentlyContinue

$p = Get-Process mediary -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { "no process"; exit 1 }
$h = $p.MainWindowHandle
if ($h -eq [IntPtr]::Zero) { "no window"; exit 1 }
$r = New-Object W.N+RECT
[void][W.N]::GetWindowRect($h, [ref]$r)
$sx = $r.Left + $px
$sy = $r.Top + $py
$lparam = [IntPtr](($sy -shl 16) -bor ($sx -band 0xFFFF))
$dir = if ($clicks -ge 0) { -120 } else { 120 }
$n = [Math]::Abs($clicks)
for ($i = 0; $i -lt $n; $i++) {
  $wparam = [IntPtr]($dir -shl 16)
  [void][W.N]::PostMessage($h, 0x020A, $wparam, $lparam)
  Start-Sleep -Milliseconds $sleepMs
}
"posted $n wheel events"