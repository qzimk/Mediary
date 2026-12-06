param([int]$x = 0, [int]$y = 0)
# 离屏点击：把鼠标消息直接投给 FLUTTERVIEW，不移动真实光标、不抢前台。
# 坐标是相对窗口左上角的。
Add-Type -Namespace C -Name K -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder sb, int max);
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
public struct RECT { public int Left, Top, Right, Bottom; }
'@
$p = Get-Process mediary | Select-Object -First 1
$top = $p.MainWindowHandle
$view = [C.K]::GetWindow($top, 5)
$sb = New-Object System.Text.StringBuilder 64
[void][C.K]::GetClassName($view, $sb, 64)
if ($sb.ToString() -ne 'FLUTTERVIEW') { "unexpected child=$($sb.ToString())"; exit 1 }
$r = New-Object C.K+RECT
[void][C.K]::GetWindowRect($top, [ref]$r)
$px = $r.Left + $x
$py = $r.Top + $y
$lp = [IntPtr](($py -shl 16) -bor ($px -band 0xFFFF))
[void][C.K]::PostMessage($view, 0x0200, [IntPtr]::Zero, $lp)   # WM_MOUSEMOVE
Start-Sleep -Milliseconds 60
[void][C.K]::PostMessage($view, 0x0201, [IntPtr]1, $lp)        # WM_LBUTTONDOWN
Start-Sleep -Milliseconds 70
[void][C.K]::PostMessage($view, 0x0202, [IntPtr]::Zero, $lp)   # WM_LBUTTONUP
"click window-local $x,$y -> screen $px,$py"
Start-Sleep -Milliseconds 400
"alive=$(-not $p.HasExited)"