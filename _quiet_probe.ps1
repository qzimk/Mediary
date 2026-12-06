# 不打扰桌面的取证工具：不抢前台、不动鼠标、不切虚拟桌面。
#   截图：PrintWindow(hwnd, ..., PW_RENDERFULLCONTENT) 直接向窗口 DC 取图，
#         窗口被人挡住、被最小化到后台也照样拿到自己的画面。
#   滚动：PostMessage(WM_MOUSEWHEEL) 直接投递给目标窗口的窗口过程，
#         不需要焦点，也不经过系统级的鼠标事件队列。
# 用法：
#   powershell -File _quiet_probe.ps1 -shot out.png
#   powershell -File _quiet_probe.ps1 -wheel 20        正数向上，负数向下
param(
  [string]$shot = "",
  [int]$wheel = 0,
  [int]$sx = 0,      # 相对窗口左上角的点击/滚动点 x
  [int]$sy = 0,
  [int]$sleepMs = 17,
  [string]$click = "", # "x,y" 用 PostMessage 发一次左键按下+抬起
  [switch]$blit      # 额外用 BitBlt 从窗口 DC 拷一份（覆盖在 PrintWindow 之上）
)

Add-Type -Namespace Q -Name N -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
[DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hWnd, out RECT r);
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll")] public static extern IntPtr GetWindowDC(IntPtr h);
[DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr h, IntPtr dc);
[DllImport("gdi32.dll")] public static extern bool BitBlt(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, uint rop);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder sb, int max);
public struct RECT { public int Left, Top, Right, Bottom; }
'@

$proc = Get-Process mediary -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { "no process"; exit 1 }
$hwnd = $proc.MainWindowHandle
if ($hwnd -eq 0) { "no window"; exit 1 }

$wr = New-Object Q.N+RECT
[void][Q.N]::GetWindowRect($hwnd, [ref]$wr)

if ($shot -ne "") {
  Add-Type -AssemblyName System.Drawing
  $w = $wr.Right - $wr.Left
  $h = $wr.Bottom - $wr.Top
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $hdc = $g.GetHdc()
  # 2 = PW_RENDERFULLCONTENT。顶层窗口是 FLUTTER_RUNNER_WIN32_WINDOW，画面在
  # FLUTTERVIEW 子窗口上；先抓子窗口，失败再退回顶层。
  $view = [Q.N]::GetWindow($hwnd, 5)
  $sb = New-Object System.Text.StringBuilder 64
  [void][Q.N]::GetClassName($view, $sb, 64)
  $mode = "none"
  if ($sb.ToString() -eq 'FLUTTERVIEW') {
    $mode = "printview"
    [void][Q.N]::PrintWindow($view, $hdc, 2)
  } else {
    $mode = "printtop"
    [void][Q.N]::PrintWindow($hwnd, $hdc, 2)
  }
  # 兜底：直接从窗口 DC 位块拷贝（要求窗口没被完全遮住）
  if ($blit) {
    $wdc = [Q.N]::GetWindowDC($hwnd)
    [void][Q.N]::BitBlt($hdc, 0, 0, $w, $h, $wdc, 0, 0, 0x00CC0020)
    [void][Q.N]::ReleaseDC($hwnd, $wdc)
    $mode = "$mode+blit"
  }
  $g.ReleaseHdc($hdc)
  $g.Dispose()
  $bmp.Save($shot, [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  "shot=$shot mode=$mode size=${w}x${h} iconic=$([Q.N]::IsIconic($hwnd)) visible=$([Q.N]::IsWindowVisible($hwnd))"
}

if ($click -ne "") {
  $parts = $click.Split(',')
  $cx = [int]$parts[0]; $cy = [int]$parts[1]
  $px = $wr.Left + $cx
  $py = $wr.Top + $cy
  $lp = [IntPtr](($py -shl 16) -bor ($px -band 0xFFFF))
  # WM_MOUSEMOVE / WM_LBUTTONDOWN / WM_LBUTTONUP，wParam=MK_LBUTTON
  [void][Q.N]::PostMessage($hwnd, 0x0200, [IntPtr]::Zero, $lp)
  Start-Sleep -Milliseconds 40
  [void][Q.N]::PostMessage($hwnd, 0x0201, [IntPtr]1, $lp)
  Start-Sleep -Milliseconds 60
  [void][Q.N]::PostMessage($hwnd, 0x0202, [IntPtr]::Zero, $lp)
  "click=$cx,$cy"
}

if ($wheel -ne 0) {
  $px = $wr.Left + $sx
  $py = $wr.Top + $sy
  $lp = [IntPtr](($py -shl 16) -bor ($px -band 0xFFFF))
  $dir = if ($wheel -gt 0) { 120 } else { -120 }
  $n = [Math]::Abs($wheel)
  for ($i = 0; $i -lt $n; $i++) {
    $wp = [IntPtr]((($dir -band 0xFFFF) -shl 16))
    [void][Q.N]::PostMessage($hwnd, 0x020A, $wp, $lp)
    Start-Sleep -Milliseconds $sleepMs
  }
  "wheel=$n at $px,$py"
}

"alive=$(-not $proc.HasExited)"