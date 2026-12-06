param(
  [int]$clicks = 3,
  [int]$px = 800,
  [int]$py = 400,
  [int]$sleepMs = 40
)
Add-Type -Namespace W2 -Name N -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, IntPtr extra);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
public struct RECT { public int Left, Top, Right, Bottom; }
'@ -ErrorAction SilentlyContinue

$p = Get-Process mediary -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { "no process"; exit 1 }
$h = $p.MainWindowHandle
if ($h -eq [IntPtr]::Zero) { "no window"; exit 1 }
$r = New-Object W2.N+RECT
[void][W2.N]::GetWindowRect($h, [ref]$r)
[void][W2.N]::SetForegroundWindow($h)
Start-Sleep -Milliseconds 300
[void][W2.N]::SetCursorPos($r.Left + $px, $r.Top + $py)
Start-Sleep -Milliseconds 150
$dir = if ($clicks -ge 0) { -120 } else { 120 }
$n = [Math]::Abs($clicks)
for ($i = 0; $i -lt $n; $i++) {
  [W2.N]::mouse_event(0x0800, 0, 0, $dir, [IntPtr]::Zero)
  Start-Sleep -Milliseconds $sleepMs
}
"sent $n wheel ticks"