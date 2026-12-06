Add-Type -Namespace W -Name T -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder sb, int max);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder sb, int max);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
public struct RECT { public int Left, Top, Right, Bottom; }
'@

$p = Get-Process mediary | Select-Object -First 1
$top = $p.MainWindowHandle

function Dump($h, $depth) {
  $sb = New-Object System.Text.StringBuilder 256
  [void][W.T]::GetClassName($h, $sb, 256)
  $cls = $sb.ToString()
  $sb2 = New-Object System.Text.StringBuilder 256
  [void][W.T]::GetWindowText($h, $sb2, 256)
  $r = New-Object W.T+RECT
  [void][W.T]::GetWindowRect($h, [ref]$r)
  $pad = "  " * $depth
  "$pad hwnd=$h cls=$cls vis=$([W.T]::IsWindowVisible($h)) rect=$($r.Left),$($r.Top)-$($r.Right),$($r.Bottom) title='$($sb2.ToString())'"
  $c = [W.T]::GetWindow($h, 5) # GW_CHILD
  while ($c -ne [IntPtr]::Zero) {
    if ($depth -lt 3) { Dump $c ($depth + 1) }
    $c = [W.T]::GetWindow($c, 2) # GW_HWNDNEXT
  }
}

"top=$top"
Dump $top 0