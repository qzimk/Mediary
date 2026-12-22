# Mediary 真实光标输入驱动（手动用例，不进无人值守门禁）
#
# 为什么单独放这里：悬停 / 拖拽 / 滚轮需要「真实指针存在态」，PostMessage 和
# SetCursorPos 造不出 Flutter 的 MouseRegion hover。本脚本用 user32 的
# SendInput 移动真实的系统光标，所以：
#   · **不要**接进 test\gate.ps1 / test\stress.ps1 / test\run_all.ps1；
#   · 运行期间请勿操作鼠标（光标会被临时借走，结束后移回原位）；
#   · 不抢前台、不点按钮、不发键盘：只做 SendInput 的绝对坐标移动；
#   · 窗口只在屏幕内用 SWP_NOACTIVATE 置顶，结束后放回 Z 序底部并还原矩形。
#
# 当前只实现一个用例：
#   scrollbar-hover
#     1) 确保应用在跑（没跑就以 MEDIARY_NOACTIVATE=1 拉起，不激活）；
#     2) 通过 `_cmd.req` 切到 page=all、scroll=0（现有调试通道，不动鼠标）；
#     3) 拍 before（光标不悬停滚动条）；
#     4) SendInput 把光标移进右缘 24px 滚动条命中区；
#     5) 从 `_trace.log` 的 `SB ... w=` 确认 hover（静默 w=6，悬停 w=7）；
#     6) 拍 after；两张 PNG 字节数必须不同；
#     7) 立即把光标移回、前台窗口不变、窗口矩形不变。
#
# 调用：
#   powershell -NoProfile -ExecutionPolicy Bypass -File test\real_cursor.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File test\real_cursor.ps1 -DwellMs 600
#
# 退出码：0 = 用例通过；1 = 任一断言失败。

param(
  [ValidateSet('scrollbar-hover', 'click', 'dblclick', 'drag', 'dragv')][string]$Probe = 'scrollbar-hover',
  [int]$DwellMs = 450,
  # click / drag / dragv 探针：客户区坐标（相对窗口左上角）。
  [int]$ClickX = -1,
  [int]$ClickY = -1,
  [int]$DragX0 = -1,
  [int]$DragX1 = -1,
  [int]$DragY = -1,
  # dragv（竖向拖动）：起点 (DragX, DragY0)、终点 DragY1。
  [int]$DragX = -1,
  [int]$DragY0 = -1,
  [int]$DragY1 = -1,
  [string]$ClickShotPrefix = 'real_click',
  # click / drag 探针会把窗口摆到这个尺寸再量坐标：客户区坐标是相对窗口的，
  # 窗口尺寸一变，列宽和行高就跟着变，坐标就废了。
  [int]$WinW = 1400,
  [int]$WinH = 900,
  # 两种探针都支持：点之前先通过调试通道把界面摆到目标状态，
  # 多条用分号分隔，例如 "page=all;view=table;side=collapse;scroll=0"。
  [string]$Cmd = '',
  [switch]$StopAppIfStarted
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$rel = Join-Path $project 'app\build\windows\x64\runner\Release'
$exe = Join-Path $rel 'mediary.exe'
$cmdFile = Join-Path $rel '_cmd.req'
$traceFile = Join-Path $project '_trace.log'
$shotReq = Join-Path $rel '_shot.req'
$outBefore = Join-Path $project 'real_cursor_before.png'
$outAfter = Join-Path $project 'real_cursor_after.png'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MediaryRealCursor {
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public MOUSEINPUT mi; }
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int n);
  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] p, int cb);
  [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  // 还原光标位置用这个：SetCursorPos 与 GetCursorPos 是同一套坐标，
  // SendInput 的绝对坐标要经过 0..65535 归一化，跨 DPI 时会差一个缩放比，
  // 于是「还原」把光标还到了 1.4 倍的地方，被断言成「没复位」。
  [DllImport("user32.dll", SetLastError = true)]
  public static extern bool SetCursorPos(int x, int y);
  // 物理坐标版本：进程若被 DPI 虚拟化，GetCursorPos/SetCursorPos 走的是
  // 缩放后的虚拟坐标，还原会差一个比例；物理坐标不受虚拟化影响，还原用这对。
  [DllImport("user32.dll", SetLastError = true)]
  public static extern bool GetPhysicalCursorPos(out POINT p);
  [DllImport("user32.dll", SetLastError = true)]
  public static extern bool SetPhysicalCursorPos(int x, int y);
  public static uint MoveAbs(int x, int y) {    int sw = GetSystemMetrics(0);    int sh = GetSystemMetrics(1);
    if (sw < 2) sw = 2;
    if (sh < 2) sh = 2;
    INPUT inp = new INPUT();
    inp.type = 0;
    inp.mi.dx = (int)Math.Round(x * 65535.0 / (sw - 1));
    inp.mi.dy = (int)Math.Round(y * 65535.0 / (sh - 1));
    inp.mi.dwFlags = 0x0001 | 0x8000; // MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE
    INPUT[] arr = new INPUT[] { inp };
    return SendInput(1, arr, Marshal.SizeOf(typeof(INPUT)));
  }
  // 真实左键单击：按下 + 抬起，走 SendInput，不是 PostMessage。
  public static uint LeftClick() {
    INPUT down = new INPUT();
    down.type = 0;
    down.mi.dwFlags = 0x0002; // MOUSEEVENTF_LEFTDOWN
    INPUT up = new INPUT();
    up.type = 0;
    up.mi.dwFlags = 0x0004; // MOUSEEVENTF_LEFTUP
    INPUT[] arr = new INPUT[] { down, up };
    return SendInput(2, arr, Marshal.SizeOf(typeof(INPUT)));
  }
  // 真实双击：两次按下+抬起，间隔远小于应用的 280ms 双击窗口。
  public static uint LeftDoubleClick() {
    INPUT down = new INPUT();
    down.type = 0;
    down.mi.dwFlags = 0x0002; // MOUSEEVENTF_LEFTDOWN
    INPUT up = new INPUT();
    up.type = 0;
    up.mi.dwFlags = 0x0004; // MOUSEEVENTF_LEFTUP
    INPUT[] one = new INPUT[] { down, up };
    uint n = SendInput(2, one, Marshal.SizeOf(typeof(INPUT)));
    System.Threading.Thread.Sleep(120);
    n += SendInput(2, one, Marshal.SizeOf(typeof(INPUT)));
    return n;
  }
  // 单独按下 / 抬起：竖向拖动探针要在「按住」的中间态里截图取证。
  public static uint LeftDown() {
    INPUT d = new INPUT();
    d.type = 0;
    d.mi.dwFlags = 0x0002; // MOUSEEVENTF_LEFTDOWN
    INPUT[] arr = new INPUT[] { d };
    return SendInput(1, arr, Marshal.SizeOf(typeof(INPUT)));
  }
  public static uint LeftUp() {
    INPUT u = new INPUT();
    u.type = 0;
    u.mi.dwFlags = 0x0004; // MOUSEEVENTF_LEFTUP
    INPUT[] arr = new INPUT[] { u };
    return SendInput(1, arr, Marshal.SizeOf(typeof(INPUT)));
  }
  // 按下 → 沿 x 轴拖动 → 抬起。用来验横向滚动条真的跟手。
  public static uint DragX(int x0, int y0, int x1) {    INPUT d = new INPUT();
    d.type = 0;
    d.mi.dwFlags = 0x0002;
    INPUT[] press = new INPUT[] { d };
    SendInput(1, press, Marshal.SizeOf(typeof(INPUT)));
    int steps = 12;
    for (int i = 1; i <= steps; i++) {
      int x = x0 + (x1 - x0) * i / steps;
      MoveAbs(x, y0);
      System.Threading.Thread.Sleep(16);
    }
    INPUT u = new INPUT();
    u.type = 0;
    u.mi.dwFlags = 0x0004;
    INPUT[] release = new INPUT[] { u };
    return SendInput(1, release, Marshal.SizeOf(typeof(INPUT)));
  }
  public static void ToTopNoActivate(IntPtr h) {
    // HWND_TOP=0, SWP_NOSIZE|SWP_NOMOVE|SWP_NOACTIVATE|SWP_SHOWWINDOW
    SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, 0x1 | 0x2 | 0x10 | 0x40);
  }
  public static void ToTopmostNoActivate(IntPtr h) {
    // 临时置顶：解决被微信/终端盖住时指针落不到应用上；仍然 SWP_NOACTIVATE。
    SetWindowPos(h, (IntPtr)(-1), 0, 0, 0, 0, 0x1 | 0x2 | 0x10 | 0x40);
  }
  public static void NotTopmostNoActivate(IntPtr h) {
    SetWindowPos(h, (IntPtr)(-2), 0, 0, 0, 0, 0x1 | 0x2 | 0x10 | 0x40);
  }
  public static void ToBottomNoActivate(IntPtr h) {
    // HWND_BOTTOM=1
    SetWindowPos(h, (IntPtr)1, 0, 0, 0, 0, 0x1 | 0x2 | 0x10 | 0x40);
  }
}
'@

$utf8 = New-Object System.Text.UTF8Encoding($false)
$SWP_KEEP = 0x10 -bor 0x40  # SWP_NOACTIVATE | SWP_SHOWWINDOW
$fail = New-Object System.Collections.Generic.List[string]
$startedByUs = $false
$movedWindow = $false
$hwnd = [IntPtr]::Zero
$rectBefore = New-Object MediaryRealCursor+RECT
$curBefore = New-Object MediaryRealCursor+POINT
$fgBefore = [IntPtr]::Zero
$cursorRestored = $false
$tDisplaceStart = $null

function LastSbLine {
  if (-not (Test-Path -LiteralPath $traceFile)) { return '' }
  $rows = @(Get-Content -LiteralPath $traceFile -Tail 80 -ErrorAction SilentlyContinue |
    Where-Object { $_ -match 'SB vp=' })
  if ($rows.Count -eq 0) { return '' }
  return $rows[$rows.Count - 1]
}
function SbWidth([string]$line) {
  if ($line -match ' w=(\d+)') { return [int]$Matches[1] }
  return -1
}
function SbHover([string]$line) {
  if ($line -match ' hov=(\d)') { return [int]$Matches[1] }
  return -1
}
# 在 trace 尾部找最后一条匹配某个模式的行（双击探针用它确认「进了编辑态」）。
function LastMatch([string]$pattern) {
  if (-not (Test-Path -LiteralPath $traceFile)) { return '' }
  $rows = @(Get-Content -LiteralPath $traceFile -Tail 600 -ErrorAction SilentlyContinue |
    Where-Object { $_ -match $pattern })
  if ($rows.Count -eq 0) { return '' }
  return $rows[$rows.Count - 1]
}
function Shot([string]$name) {
  $out = Join-Path $project $name
  Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $shotReq -Force -ErrorAction SilentlyContinue
  [System.IO.File]::WriteAllText($shotReq, "$name`n", $utf8)
  $deadline = (Get-Date).AddSeconds(8)
  while ((Get-Date) -lt $deadline) {
    if (Test-Path -LiteralPath $out) {
      try {
        $a = (Get-Item -LiteralPath $out).Length
        Start-Sleep -Milliseconds 150
        $b = (Get-Item -LiteralPath $out).Length
        if ($a -gt 0 -and $a -eq $b) { return Get-Item -LiteralPath $out }
      } catch {}
    }
    Start-Sleep -Milliseconds 100
  }
  return $null
}
function Stamp([string]$line) {
  if ($line -match '^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})') {
    try { return [datetime]::Parse($Matches[1]) } catch {}
  }
  return [datetime]::MinValue
}

try {
  # ---- 应用：没跑就拉起（不激活），跑着就用 ----
  $proc = Get-Process -Name mediary -ErrorAction SilentlyContinue |
    Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
  if (-not $proc) {
    $env:MEDIARY_NOACTIVATE = '1'
    $proc = Start-Process -FilePath $exe -WorkingDirectory $rel -PassThru
    $startedByUs = $true
    for ($i = 0; $i -lt 120; $i++) {
      Start-Sleep -Milliseconds 250
      $proc.Refresh()
      if ($proc.HasExited) { break }
      if ($proc.MainWindowHandle -ne 0) { break }
    }
  }
  if ($proc.HasExited -or $proc.MainWindowHandle -eq 0) {
    throw "mediary 窗口没起来（exe=$exe）"
  }
  $hwnd = [IntPtr]$proc.MainWindowHandle
  Write-Output ("[app] pid={0} hwnd={1}" -f $proc.Id, $hwnd)

  # ---- 记录还原点：光标 / 前台窗口 / 窗口矩形 ----
  [void][MediaryRealCursor]::GetCursorPos([ref]$curBefore)
  $physBefore = New-Object MediaryRealCursor+POINT
  [void][MediaryRealCursor]::GetPhysicalCursorPos([ref]$physBefore)
  $fgBefore = [MediaryRealCursor]::GetForegroundWindow()
  [void][MediaryRealCursor]::GetWindowRect($hwnd, [ref]$rectBefore)
  Write-Output ("[before] cursor=({0},{1}) fg={2} rect=({3},{4})-({5},{6})" -f
    $curBefore.X, $curBefore.Y, $fgBefore, $rectBefore.Left, $rectBefore.Top, $rectBefore.Right, $rectBefore.Bottom)

  # ---- 窗口放回屏幕内（不激活），保证指针能落到它上面 ----
  # 用虚拟桌面边界判断：多屏时负坐标仍可能在桌面内，不能只看主屏。
  $vx = [MediaryRealCursor]::GetSystemMetrics(76)
  $vy = [MediaryRealCursor]::GetSystemMetrics(77)
  $vw = [MediaryRealCursor]::GetSystemMetrics(78)
  $vh = [MediaryRealCursor]::GetSystemMetrics(79)
  if ($rectBefore.Left -lt $vx -or $rectBefore.Top -lt $vy -or
      $rectBefore.Right -gt ($vx + $vw) -or $rectBefore.Bottom -gt ($vy + $vh) -or
      ($rectBefore.Right - $rectBefore.Left) -lt 400 -or
      ($rectBefore.Bottom - $rectBefore.Top) -lt 300) {
    $w = [Math]::Min(1400, $vw - 80)
    $h = [Math]::Min(900, $vh - 80)
    [void][MediaryRealCursor]::SetWindowPos($hwnd, [IntPtr]::Zero, ($vx + 40), ($vy + 40), $w, $h, $SWP_KEEP)
    $movedWindow = $true
    Start-Sleep -Milliseconds 250
  }
  if ([MediaryRealCursor]::IsIconic($hwnd)) {
    [void][MediaryRealCursor]::ShowWindow($hwnd, 4) # SW_SHOWNOACTIVATE
    Start-Sleep -Milliseconds 250
  }
  [MediaryRealCursor]::ToTopNoActivate($hwnd)
  Start-Sleep -Milliseconds 200

  # ---- 应用侧准备：可选的外部命令（两种探针都要） ----
  if ($Cmd) {
    try {
      $cmdLines = @($Cmd -split ';' | Where-Object { $_.Trim() -ne '' })
      [System.IO.File]::WriteAllText($cmdFile, (($cmdLines -join "`n") + "`n"), $utf8)
      Start-Sleep -Milliseconds 1100
    } catch {}
  }

  if ($Probe -eq 'click') {
    # ---- 点击探针：真实光标移到客户区 (ClickX, ClickY) 点一下 ----
    if ($ClickX -lt 0 -or $ClickY -lt 0) {
      throw 'click 探针需要 -ClickX / -ClickY（客户区坐标）'
    }
    # 固定窗口尺寸与位置：下面用的是客户区坐标，窗口一变布局就变。
    [void][MediaryRealCursor]::SetWindowPos($hwnd, [IntPtr]::Zero, 20, 20, $WinW, $WinH, 0x4 -bor 0x10)
    Start-Sleep -Milliseconds 700
    $crC = New-Object MediaryRealCursor+RECT
    [void][MediaryRealCursor]::GetClientRect($hwnd, [ref]$crC)
    $org = New-Object MediaryRealCursor+POINT
    $org.X = $crC.Left
    $org.Y = $crC.Top
    [void][MediaryRealCursor]::ClientToScreen($hwnd, [ref]$org)
    $cx = $org.X + $ClickX
    $cy = $org.Y + $ClickY
    [MediaryRealCursor]::ToTopmostNoActivate($hwnd)
    Start-Sleep -Milliseconds 250
    $pt2 = New-Object MediaryRealCursor+POINT
    $pt2.X = $cx; $pt2.Y = $cy
    $h2 = [MediaryRealCursor]::WindowFromPoint($pt2)
    $pid2 = [uint32]0
    [void][MediaryRealCursor]::GetWindowThreadProcessId($h2, [ref]$pid2)
    Write-Output ("[hit] click=({0},{1}) pid={2} want={3}" -f $cx, $cy, $pid2, $proc.Id)
    if ($pid2 -ne [uint32]$proc.Id) {
      throw ("点击点被 pid={0} 的窗口盖住，指针落不到 mediary 上" -f $pid2)
    }
    [void][MediaryRealCursor]::MoveAbs($cx, $cy)
    Start-Sleep -Milliseconds 350
    $pre = Shot "$ClickShotPrefix`_before.png"
    if ($null -eq $pre) { throw '点击前截图没落盘' }
    [void][MediaryRealCursor]::LeftClick()
    Start-Sleep -Milliseconds 650
    $post = Shot "$ClickShotPrefix`_after.png"
    [void][MediaryRealCursor]::SetCursorPos($curBefore.X, $curBefore.Y)
    if ($null -eq $post) { throw '点击后截图没落盘' }
    $pBytes = (Get-Item -LiteralPath $pre).Length
    $qBytes = (Get-Item -LiteralPath $post).Length
    $pSha = (Get-FileHash -LiteralPath $pre -Algorithm SHA256).Hash
    $qSha = (Get-FileHash -LiteralPath $post -Algorithm SHA256).Hash
    Write-Output ("[shot] before={0}B {1}" -f $pBytes, $pSha)
    Write-Output ("[shot] after ={0}B {1}" -f $qBytes, $qSha)
    if ($pSha -eq $qSha) { $fail.Add('点击前后画面完全相同（这一下没生效）') }
  } elseif ($Probe -eq 'dblclick') {
    # ---- 双击探针：真实光标在客户区 (ClickX, ClickY) 连点两下，断言「进了编辑态」----
    #
    # 单看截图变没变不够：点一下选中行，画面也会变。所以判据是应用日志里
    # 这次双击之后出现 `DBG tedit ...`（进编辑态时写的那一行）。
    if ($ClickX -lt 0 -or $ClickY -lt 0) {
      throw 'dblclick 探针需要 -ClickX / -ClickY（客户区坐标）'
    }
    [void][MediaryRealCursor]::SetWindowPos($hwnd, [IntPtr]::Zero, 20, 20, $WinW, $WinH, 0x4 -bor 0x10)
    Start-Sleep -Milliseconds 700
    $crD2 = New-Object MediaryRealCursor+RECT
    [void][MediaryRealCursor]::GetClientRect($hwnd, [ref]$crD2)
    $orgD2 = New-Object MediaryRealCursor+POINT
    $orgD2.X = $crD2.Left
    $orgD2.Y = $crD2.Top
    [void][MediaryRealCursor]::ClientToScreen($hwnd, [ref]$orgD2)
    $dx = $orgD2.X + $ClickX
    $dy = $orgD2.Y + $ClickY
    [MediaryRealCursor]::ToTopmostNoActivate($hwnd)
    Start-Sleep -Milliseconds 250
    $ptD2 = New-Object MediaryRealCursor+POINT
    $ptD2.X = $dx; $ptD2.Y = $dy
    $hD2 = [MediaryRealCursor]::WindowFromPoint($ptD2)
    $pidD2 = [uint32]0
    [void][MediaryRealCursor]::GetWindowThreadProcessId($hD2, [ref]$pidD2)
    Write-Output ("[hit] dblclick=({0},{1}) pid={2} want={3}" -f $dx, $dy, $pidD2, $proc.Id)
    if ($pidD2 -ne [uint32]$proc.Id) {
      throw ("双击点被 pid={0} 的窗口盖住，指针落不到 mediary 上" -f $pidD2)
    }
    [void][MediaryRealCursor]::MoveAbs($dx, $dy)
    Start-Sleep -Milliseconds 350
    $preD2 = Shot "$ClickShotPrefix`_before.png"
    if ($null -eq $preD2) { throw '双击前截图没落盘' }
    $clickAt = Get-Date
    [void][MediaryRealCursor]::LeftDoubleClick()
    Start-Sleep -Milliseconds 900
    $postD2 = Shot "$ClickShotPrefix`_after.png"
    [void][MediaryRealCursor]::SetCursorPos($curBefore.X, $curBefore.Y)
    if ($null -eq $postD2) { throw '双击后截图没落盘' }
    $pShaD2 = (Get-FileHash -LiteralPath $preD2 -Algorithm SHA256).Hash
    $qShaD2 = (Get-FileHash -LiteralPath $postD2 -Algorithm SHA256).Hash
    Write-Output ("[shot] before={0}B {1}" -f (Get-Item -LiteralPath $preD2).Length, $pShaD2)
    Write-Output ("[shot] after ={0}B {1}" -f (Get-Item -LiteralPath $postD2).Length, $qShaD2)
    if ($pShaD2 -eq $qShaD2) { $fail.Add('双击前后画面完全相同') }
    $editLine = LastMatch 'DBG tedit'
    if (-not $editLine) {
      $fail.Add('双击后日志里没有 DBG tedit（这一下没进编辑态）')
    } elseif ((Stamp $editLine) -lt $clickAt.AddSeconds(-1)) {
      $fail.Add("DBG tedit 早于这次双击，不能算数：$editLine")
    }
    Write-Output ("[edit] {0}" -f $editLine)
  } elseif ($Probe -eq 'dragv') {
    # ---- 竖向拖动探针：按住 (DragX, DragY0) 往下拖到 DragY1，拖到一半截一张 ----
    #
    # 为什么要有「一半」那张：拖动档（6px）只在按住的时候存在，松手就回到 3px，
    # 前后两张都拍不到它。
    if ($DragX -lt 0 -or $DragY0 -lt 0 -or $DragY1 -lt 0) {
      throw 'dragv 探针需要 -DragX / -DragY0 / -DragY1（客户区坐标）'
    }
    [void][MediaryRealCursor]::SetWindowPos($hwnd, [IntPtr]::Zero, 20, 20, $WinW, $WinH, 0x4 -bor 0x10)
    Start-Sleep -Milliseconds 700
    $crV = New-Object MediaryRealCursor+RECT
    [void][MediaryRealCursor]::GetClientRect($hwnd, [ref]$crV)
    $orgV = New-Object MediaryRealCursor+POINT
    $orgV.X = $crV.Left
    $orgV.Y = $crV.Top
    [void][MediaryRealCursor]::ClientToScreen($hwnd, [ref]$orgV)
    $vx = $orgV.X + $DragX
    $vy0 = $orgV.Y + $DragY0
    $vy1 = $orgV.Y + $DragY1
    [MediaryRealCursor]::ToTopmostNoActivate($hwnd)
    Start-Sleep -Milliseconds 250
    $ptV = New-Object MediaryRealCursor+POINT
    $ptV.X = $vx; $ptV.Y = $vy0
    $hV = [MediaryRealCursor]::WindowFromPoint($ptV)
    $pidV = [uint32]0
    [void][MediaryRealCursor]::GetWindowThreadProcessId($hV, [ref]$pidV)
    Write-Output ("[hit] dragv=({0},{1}) pid={2} want={3}" -f $vx, $vy0, $pidV, $proc.Id)
    if ($pidV -ne [uint32]$proc.Id) {
      throw ("拖动起点被 pid={0} 的窗口盖住" -f $pidV)
    }
    [void][MediaryRealCursor]::MoveAbs($vx, $vy0)
    Start-Sleep -Milliseconds 350
    $preV = Shot "$ClickShotPrefix`_before.png"
    if ($null -eq $preV) { throw '拖动前截图没落盘' }
    [void][MediaryRealCursor]::LeftDown()
    Start-Sleep -Milliseconds 60
    $midY = [int](($vy0 + $vy1) / 2)
    for ($i = 1; $i -le 8; $i++) {
      [void][MediaryRealCursor]::MoveAbs($vx, ($vy0 + ($midY - $vy0) * $i / 8))
      Start-Sleep -Milliseconds 20
    }
    # SB 日志 300ms 节流：按住多停一会，确保 drag=1 那行落盘。
    Start-Sleep -Milliseconds 420
    $midV = Shot "$ClickShotPrefix`_mid.png"
    for ($i = 1; $i -le 8; $i++) {
      [void][MediaryRealCursor]::MoveAbs($vx, ($midY + ($vy1 - $midY) * $i / 8))
      Start-Sleep -Milliseconds 20
    }
    [void][MediaryRealCursor]::LeftUp()
    Start-Sleep -Milliseconds 800
    $postV = Shot "$ClickShotPrefix`_after.png"
    [void][MediaryRealCursor]::SetCursorPos($curBefore.X, $curBefore.Y)
    if ($null -eq $postV) { throw '拖动后截图没落盘' }
    $pShaV = (Get-FileHash -LiteralPath $preV -Algorithm SHA256).Hash
    $mShaV = (Get-FileHash -LiteralPath $midV -Algorithm SHA256).Hash
    $qShaV = (Get-FileHash -LiteralPath $postV -Algorithm SHA256).Hash
    Write-Output ("[shot] before={0}B {1}" -f (Get-Item -LiteralPath $preV).Length, $pShaV)
    Write-Output ("[shot] mid   ={0}B {1}" -f (Get-Item -LiteralPath $midV).Length, $mShaV)
    Write-Output ("[shot] after ={0}B {1}" -f (Get-Item -LiteralPath $postV).Length, $qShaV)
    if ($pShaV -eq $mShaV) { $fail.Add('按下拖动后画面没变（横线没动）') }
    $dragLine = LastMatch 'SB vp=.*drag=1'
    if (-not $dragLine) {
      $fail.Add('拖动过程中日志里没有 drag=1')
    }
    Write-Output ("[drag] {0}" -f $dragLine)
  } elseif ($Probe -eq 'drag') {
    # ---- 拖动探针：真实光标按住 (DragX0, DragY) 拖到 DragX1 再松手 ----
    if ($DragX0 -lt 0 -or $DragX1 -lt 0 -or $DragY -lt 0) {
      throw 'drag 探针需要 -DragX0 / -DragX1 / -DragY（客户区坐标）'
    }
    [void][MediaryRealCursor]::SetWindowPos($hwnd, [IntPtr]::Zero, 20, 20, $WinW, $WinH, 0x4 -bor 0x10)
    Start-Sleep -Milliseconds 700
    $crD = New-Object MediaryRealCursor+RECT
    [void][MediaryRealCursor]::GetClientRect($hwnd, [ref]$crD)
    $orgD = New-Object MediaryRealCursor+POINT
    $orgD.X = $crD.Left
    $orgD.Y = $crD.Top
    [void][MediaryRealCursor]::ClientToScreen($hwnd, [ref]$orgD)
    $sx0 = $orgD.X + $DragX0
    $sx1 = $orgD.X + $DragX1
    $sy = $orgD.Y + $DragY
    [MediaryRealCursor]::ToTopmostNoActivate($hwnd)
    Start-Sleep -Milliseconds 250
    $ptD = New-Object MediaryRealCursor+POINT
    $ptD.X = $sx0; $ptD.Y = $sy
    $hD = [MediaryRealCursor]::WindowFromPoint($ptD)
    $pidD = [uint32]0
    [void][MediaryRealCursor]::GetWindowThreadProcessId($hD, [ref]$pidD)
    Write-Output ("[hit] drag=({0},{1}) pid={2} want={3}" -f $sx0, $sy, $pidD, $proc.Id)
    if ($pidD -ne [uint32]$proc.Id) {
      throw ("拖动起点被 pid={0} 的窗口盖住" -f $pidD)
    }
    [void][MediaryRealCursor]::MoveAbs($sx0, $sy)
    Start-Sleep -Milliseconds 350
    $preD = Shot "$ClickShotPrefix`_before.png"
    if ($null -eq $preD) { throw '拖动前截图没落盘' }
    [void][MediaryRealCursor]::DragX($sx0, $sy, $sx1)
    Start-Sleep -Milliseconds 700
    $postD = Shot "$ClickShotPrefix`_after.png"
    [void][MediaryRealCursor]::SetCursorPos($curBefore.X, $curBefore.Y)
    if ($null -eq $postD) { throw '拖动后截图没落盘' }
    $pShaD = (Get-FileHash -LiteralPath $preD -Algorithm SHA256).Hash
    $qShaD = (Get-FileHash -LiteralPath $postD -Algorithm SHA256).Hash
    Write-Output ("[shot] before={0}B {1}" -f (Get-Item -LiteralPath $preD).Length, $pShaD)
    Write-Output ("[shot] after ={0}B {1}" -f (Get-Item -LiteralPath $postD).Length, $qShaD)
    if ($pShaD -eq $qShaD) { $fail.Add('拖动前后画面完全相同（横滚没动）') }
  } else {

  # ---- 应用侧准备：切到有滚动条的页面（调试通道，不碰鼠标） ----
  try {
    $cmdText = if ($Cmd) { (($Cmd -split ';' | Where-Object { $_.Trim() -ne '' }) -join "`n") + "`n" } else { "page=all`nscroll=0`n" }
    [System.IO.File]::WriteAllText($cmdFile, $cmdText, $utf8)
    Start-Sleep -Milliseconds 700
  } catch {}

  # ---- 几何：右缘 24px 命中区，中心 = 客户区右边 - 14 ----
  $cr = New-Object MediaryRealCursor+RECT
  [void][MediaryRealCursor]::GetClientRect($hwnd, [ref]$cr)
  $p0 = New-Object MediaryRealCursor+POINT
  $p0.X = $cr.Left; $p0.Y = $cr.Top
  [void][MediaryRealCursor]::ClientToScreen($hwnd, [ref]$p0)
  $p1 = New-Object MediaryRealCursor+POINT
  $p1.X = $cr.Right; $p1.Y = $cr.Bottom
  [void][MediaryRealCursor]::ClientToScreen($hwnd, [ref]$p1)
  $clientH = $p1.Y - $p0.Y
  $x = $p1.X - 14
  $y = $p0.Y + [Math]::Min(400, [Math]::Max(80, $clientH - 80))
  Write-Output ("[geom] client=({0},{1})-({2},{3}) hover=({4},{5})" -f $p0.X, $p0.Y, $p1.X, $p1.Y, $x, $y)

  # 应用是 WS_EX_NOACTIVATE 的置后姿态，普通 HWND_TOP 抬不过微信/终端；
  # 临时置顶（仍 SWP_NOACTIVATE）保证指针真的落在它上面，测完再撤。
  [MediaryRealCursor]::ToTopmostNoActivate($hwnd)
  Start-Sleep -Milliseconds 250
  $hitPt = New-Object MediaryRealCursor+POINT
  $hitPt.X = $x; $hitPt.Y = $y
  $hitHwnd = [MediaryRealCursor]::WindowFromPoint($hitPt)
  $hitPid = [uint32]0
  [void][MediaryRealCursor]::GetWindowThreadProcessId($hitHwnd, [ref]$hitPid)
  Write-Output ("[hit] hover=({0},{1}) hwnd={2} pid={3} want={4}" -f $x, $y, $hitHwnd, $hitPid, $proc.Id)
  if ($hitPid -ne [uint32]$proc.Id) {
    throw ("悬停点被 pid={0} 的窗口盖住，指针落不到 mediary 上" -f $hitPid)
  }

  # ---- before：先把光标放到不影响滚动条的位置（左上角），再截图 ----
  [void][MediaryRealCursor]::MoveAbs(2, 2)
  Start-Sleep -Milliseconds 250
  $sbBeforeLine = LastSbLine
  $sbBefore = SbWidth $sbBeforeLine
  Write-Output ("[shot] before ... sbW={0}" -f $sbBefore)
  $before = Shot 'real_cursor_before.png'
  if ($null -eq $before) { throw 'before 截图没落盘' }

  # ---- 进入滚动条命中区：只移动，不点击、不激活 ----
  $tDisplaceStart = Get-Date
  $moveAt = Get-Date
  [void][MediaryRealCursor]::MoveAbs($x, $y)
  Start-Sleep -Milliseconds $DwellMs

  # SB 日志节流：判据是 hov=1（悬停态）。旧判据看 w=7，宽度改成连续过渡后
  # 已经不会出现 7 这个值，那个循环永远等不到，属于脚本自己的过期判据。
  $sbAfterLine = ''
  for ($i = 0; $i -lt 6; $i++) {
    $line = LastSbLine
    if ((SbHover $line) -eq 1 -and (Stamp $line) -ge $moveAt.AddSeconds(-1)) {
      $sbAfterLine = $line
      break
    }
    [void][MediaryRealCursor]::MoveAbs(($x + 2), $y)
    Start-Sleep -Milliseconds 150
    [void][MediaryRealCursor]::MoveAbs($x, $y)
    Start-Sleep -Milliseconds 300
  }
  Write-Output ("[hover] sbAfter={0}" -f $(if ($sbAfterLine) { $sbAfterLine } else { '<not logged>' }))

  # ---- after：悬停还在时截图，落盘后立刻还原光标 ----
  # 多等一拍：抓手的悬停态是渐变（粗细/透明度），450ms 的驻留可能还停在
  # 和静默态一样的中间帧上，截出来就和 before 一模一样。
  Start-Sleep -Milliseconds 900
  $after = Shot 'real_cursor_after.png'
  $tDisplace = [int]((Get-Date) - $tDisplaceStart).TotalMilliseconds
  [void][MediaryRealCursor]::SetPhysicalCursorPos($physBefore.X, $physBefore.Y)
  Start-Sleep -Milliseconds 220
  $curNow = New-Object MediaryRealCursor+POINT
  [void][MediaryRealCursor]::GetPhysicalCursorPos([ref]$curNow)
  $cursorRestored = ([Math]::Abs($curNow.X - $physBefore.X) -le 1 -and [Math]::Abs($curNow.Y - $physBefore.Y) -le 1)
  Write-Output ("[restore] cursor=({0},{1}) expect=({2},{3}) restored={4} displaced={5}ms" -f
    $curNow.X, $curNow.Y, $physBefore.X, $physBefore.Y, $cursorRestored, $tDisplace)

  # ---- 还原窗口：撤置顶、恢复原矩形（断言在还原之后做，避免把“测试中临时挪动”算成失败） ----
  [MediaryRealCursor]::NotTopmostNoActivate($hwnd)
  if ($movedWindow) {
    [void][MediaryRealCursor]::SetWindowPos($hwnd, [IntPtr]::Zero,
      $rectBefore.Left, $rectBefore.Top,
      ($rectBefore.Right - $rectBefore.Left), ($rectBefore.Bottom - $rectBefore.Top),
      $SWP_KEEP)
    $movedWindow = $false
  }
  Start-Sleep -Milliseconds 150

  }  # end of non-click probes

  if ($Probe -eq 'scrollbar-hover') {
  if ($null -eq $after) { throw 'after 截图没落盘' }
  $bBytes = (Get-Item -LiteralPath $outBefore).Length
  $aBytes = (Get-Item -LiteralPath $outAfter).Length
  $bSha = (Get-FileHash -LiteralPath $outBefore -Algorithm SHA256).Hash
  $aSha = (Get-FileHash -LiteralPath $outAfter -Algorithm SHA256).Hash
  Write-Output ("[shot] before={0}B {1}" -f $bBytes, $bSha)
  Write-Output ("[shot] after ={0}B {1}" -f $aBytes, $aSha)

  # ---- 断言 ----
  if ($bBytes -eq $aBytes) { $fail.Add('两张截图字节数相同（悬停没有改变画面）') }
  if ($bSha -eq $aSha) { $fail.Add('两张截图 SHA256 相同') }
  if ((SbHover $sbBeforeLine) -ne 0) { $fail.Add(("before 的 SB hov={0}，不是静默态 0" -f (SbHover $sbBeforeLine))) }
  if ((SbHover $sbAfterLine) -ne 1) { $fail.Add(("悬停后日志里没有 hov=1（实际 {0}）" -f (SbHover $sbAfterLine))) }
  if (-not $cursorRestored) { $fail.Add('光标没有复位') }

  $fgNow = [MediaryRealCursor]::GetForegroundWindow()
  $rectNow = New-Object MediaryRealCursor+RECT
  [void][MediaryRealCursor]::GetWindowRect($hwnd, [ref]$rectNow)
  $sameRect = ($rectNow.Left -eq $rectBefore.Left -and $rectNow.Top -eq $rectBefore.Top -and
    $rectNow.Right -eq $rectBefore.Right -and $rectNow.Bottom -eq $rectBefore.Bottom)
  Write-Output ("[restore] fgBefore={0} fgAfter={1} same={2}" -f $fgBefore, $fgNow, ($fgBefore -eq $fgNow))
  Write-Output ("[restore] rect=({0},{1})-({2},{3}) same={4}" -f
    $rectNow.Left, $rectNow.Top, $rectNow.Right, $rectNow.Bottom, $sameRect)
  if ($fgBefore -ne $fgNow) { $fail.Add('前台窗口被抢走了') }
  if (-not $sameRect) { $fail.Add('窗口矩形变了') }
  }
}
catch {
  $fail.Add("异常：$($_.Exception.Message)")
}
finally {
  # 无论成败：光标还回去；窗口放回 Z 序底部；如果测试中挪过窗口，恢复原矩形。
  try {
    if ($null -ne $curBefore -and ($curBefore.X -ne 0 -or $curBefore.Y -ne 0)) {
      [void][MediaryRealCursor]::SetPhysicalCursorPos($physBefore.X, $physBefore.Y)
    }
  } catch {}
  try {
    if ($hwnd -ne [IntPtr]::Zero) {
      [MediaryRealCursor]::NotTopmostNoActivate($hwnd)
      if ($movedWindow) {
        [void][MediaryRealCursor]::SetWindowPos($hwnd, [IntPtr]::Zero,
          $rectBefore.Left, $rectBefore.Top,
          ($rectBefore.Right - $rectBefore.Left), ($rectBefore.Bottom - $rectBefore.Top),
          $SWP_KEEP)
      }
      [MediaryRealCursor]::ToBottomNoActivate($hwnd)
    }
  } catch {}
  if ($startedByUs -and $StopAppIfStarted) {
    try { Stop-Process -Id $proc.Id -Force } catch {}
  }
  Remove-Item -LiteralPath $shotReq -Force -ErrorAction SilentlyContinue
}

Write-Output ''
if ($fail.Count -eq 0) {
  Write-Output "PASS  $Probe"
  exit 0
}
Write-Output "FAIL  $Probe"
foreach ($f in $fail) { Write-Output "  - $f" }
exit 1
