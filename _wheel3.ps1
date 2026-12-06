param(
  [int]$clicks = 3,
  [int]$px = 640,
  [int]$py = 400,
  [int]$sleepMs = 30
)
Add-Type -Namespace W4 -Name N -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, IntPtr extra);
[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, IntPtr extra);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
public struct RECT { public int Left, Top, Right, Bottom; }
'@ -ErrorAction SilentlyContinue

$p = Get-Process mediary -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { "no process"; exit 1 }
$h = $p.MainWindowHandle
$r = New-Object W4.N+RECT
[void][W4.N]::GetWindowRect($h, [ref]$r)

# ALT 抢前台：Windows 允许「刚按过 ALT」的进程切换前台窗口
[W4.N]::keybd_event(0x12, 0, 0, [IntPtr]::Zero)
[void][W4.N]::ShowWindow($h, 9)
[void][W4.N]::BringWindowToTop($h)
[void][W4.N]::SetForegroundWindow($h)
[W4.N]::keybd_event(0x12, 0, 2, [IntPtr]::Zero)
Start-Sleep -Milliseconds 400

$x = $r.Left + $px
$y = $r.Top + $py
[void][W4.N]::SetCursorPos($x, $y)
Start-Sleep -Milliseconds 200

$dir = if ($clicks -ge 0) { -120 } else { 120 }
$n = [Math]::Abs($clicks)
for ($i = 0; $i -lt $n; $i++) {
  [W4.N]::mouse_event(0x0800, 0, 0, $dir, [IntPtr]::Zero)
  Start-Sleep -Milliseconds $sleepMs
}
"front + $n wheel ticks at $x,$y"