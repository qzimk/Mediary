param([int]$notches = 20, [int]$sx = 650, [int]$sy = 410, [int]$sleepMs = 20, [switch]$v)
# 滚轮：分别尝试投递到 FLUTTERVIEW 子窗口，判断 Flutter 收哪一层的消息。
Add-Type -Namespace V -Name W -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder sb, int max);
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
public struct RECT { public int Left, Top, Right, Bottom; }
'@

$p = Get-Process mediary | Select-Object -First 1
$top = $p.MainWindowHandle
$view = [V.W]::GetWindow($top, 5)
$sb = New-Object System.Text.StringBuilder 64
[void][V.W]::GetClassName($view, $sb, 64)
$cls = $sb.ToString()
$r = New-Object V.W+RECT
[void][V.W]::GetWindowRect($top, [ref]$r)
$px = $r.Left + $sx
$py = $r.Top + $sy
$lp = [IntPtr](($py -shl 16) -bor ($px -band 0xFFFF))
$dir = if ($notches -gt 0) { 120 } else { -120 }
$n = [Math]::Abs($notches)
"target=$view cls=$cls at screen $px,$py"

for ($i = 0; $i -lt $n; $i++) {
  $wp = [IntPtr]((($dir -band 0xFFFF) -shl 16))
  $ok = [V.W]::PostMessage($view, 0x020A, $wp, $lp)
  if ($v) { "post#$i ok=$ok" }
  Start-Sleep -Milliseconds $sleepMs
}
"done alive=$(-not $p.HasExited)"