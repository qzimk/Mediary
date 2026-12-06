$ErrorActionPreference = 'Stop'
$root = 'C:\Users\qq_25\Desktop\Mediary\app\lib'
$files = @(
  'src\ui\preview.dart',
  'src\ui\scroll_memory.dart',
  'src\ui\inspector.dart',
  'src\app\sidebar.dart',
  'src\ui\common.dart'
)
# 只改「半径字面量」本身，不删不改任何其他行：把随手写下的 6..40 归到令牌上。
# 20+ → pill（胶囊/圆环），16..18 → panel，10..15 → card，6..9 → control。
$map = {
  if ($n -ge 20) { 'Radii.pill' }
  elseif ($n -ge 16) { 'Radii.panel' }
  elseif ($n -ge 10) { 'Radii.card' }
  elseif ($n -ge 6) { 'Radii.control' }
  else { $null }
}
$total = 0
foreach ($f in $files) {
  $path = Join-Path $root $f
  $lines = [System.Collections.Generic.List[string]](Get-Content -Encoding UTF8 -LiteralPath $path)
  $changed = 0
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $line = $lines[$i]
    if ($line -notmatch 'BorderRadius\.circular\(') { continue }
    if ($line -match 'Radii\.') { continue }
    $new = [regex]::Replace($line, 'BorderRadius\.circular\(\s*(\d+(?:\.\d+)?)\s*\)', {
      param($m)
      $n = [double]$m.Groups[1].Value
      $tok = $null
      if ($n -ge 20) { $tok = 'Radii.pill' }
      elseif ($n -ge 16) { $tok = 'Radii.panel' }
      elseif ($n -ge 10) { $tok = 'Radii.card' }
      elseif ($n -ge 6) { $tok = 'Radii.control' }
      if ($tok) { "BorderRadius.circular($tok)" } else { $m.Value }
    })
    if ($new -ne $line) {
      Write-Output ("{0}:{1}  {2}" -f $f, ($i + 1), $line.Trim())
      $lines[$i] = $new
      $changed++
    }
  }
  if ($changed -gt 0) {
    [System.IO.File]::WriteAllLines($path, $lines, (New-Object System.Text.UTF8Encoding($false)))
  }
  $total += $changed
}
Write-Output "changed=$total"