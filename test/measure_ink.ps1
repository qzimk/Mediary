# 墨迹居中检查（可复用）
#
# 用法：
#   powershell -NoProfile -File test\measure_ink.ps1 -Png <截图路径> [-X0 1055 -X1 1195 -Y0 0 -Y1 60]
# 输出：
#   shell  rows a..b  h=..  center=..
#   ink    rows a..b  h=..  center=..  x a..b
#   delta  inkCenter - shellCenter = +?.?px   （|delta| <= 0.5 视为居中）
#
# 为什么不用部件几何：中文墨迹在行盒里重心偏上/偏下，几何居中不等于视觉居中，
# 所以这里量的是**像素**——容器填充色的上下沿、文字墨迹（与填充有明显反差）
# 的上下沿，两者的中心差才是要校正的量。

param(
  [Parameter(Mandatory = $true)][string]$Png,
  [int]$X0 = 1055,
  [int]$X1 = 1195,
  [int]$Y0 = 0,
  [int]$Y1 = 60,
  [double]$InkThreshold = 70,
  [double]$FillMin = 24,
  [double]$FillMax = 60,
  # 固定高度的容器（状态栏、按钮）没有明显的填充色带时，直接给上下沿。
  [int]$ShellTop = -1,
  [int]$ShellBottom = -1
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
function Lum($c) { [int](0.2126 * $c.R + 0.7152 * $c.G + 0.0722 * $c.B) }

$img = [System.Drawing.Bitmap]::FromFile($Png)
$fillTop = -1; $fillBottom = -1
$inkTop = -1; $inkBottom = -1; $inkLeft = -1; $inkRight = -1
for ($y = $Y0; $y -lt $Y1; $y++) {
  for ($x = $X0; $x -lt $X1; $x++) {
    $l = Lum $img.GetPixel($x, $y)
    if ($l -ge $FillMin -and $l -le $FillMax) {
      if ($fillTop -lt 0) { $fillTop = $y }
      $fillBottom = $y
    }
    if ($l -gt $InkThreshold) {
      if ($inkTop -lt 0) { $inkTop = $y }
      $inkBottom = $y
      if ($inkLeft -lt 0 -or $x -lt $inkLeft) { $inkLeft = $x }
      if ($x -gt $inkRight) { $inkRight = $x }
    }
  }
}
$img.Dispose()

# 固定高度的容器：上下沿由调用方给，不靠填充色带猜。
if ($ShellTop -ge 0 -and $ShellBottom -gt $ShellTop) {
  $fillTop = $ShellTop
  $fillBottom = $ShellBottom
}

if ($fillTop -lt 0 -or $inkTop -lt 0) {
  Write-Output 'MEASURE FAILED: shell or ink not found in the given window'
  exit 2
}
$shellCenter = ($fillTop + $fillBottom) / 2
$inkCenter = ($inkTop + $inkBottom) / 2
$delta = $inkCenter - $shellCenter
Write-Output ("shell  rows {0}..{1}  h={2}  center={3}" -f $fillTop, $fillBottom, ($fillBottom - $fillTop + 1), $shellCenter)
Write-Output ("ink    rows {0}..{1}  h={2}  center={3}  x {4}..{5}" -f $inkTop, $inkBottom, ($inkBottom - $inkTop + 1), $inkCenter, $inkLeft, $inkRight)
Write-Output ("delta  {0:+0.0;-0.0;0.0}px" -f $delta)
if ([Math]::Abs($delta) -le 0.5) { Write-Output 'verdict OK (|delta| <= 0.5px)' } else { Write-Output 'verdict OFF' }
