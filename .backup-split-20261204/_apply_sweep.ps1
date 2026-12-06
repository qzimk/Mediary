$ErrorActionPreference = 'Stop'
$base = 'C:\Users\qq_25\Desktop\Mediary\app\lib'
$ops = Get-Content -Encoding UTF8 -LiteralPath 'C:\Users\qq_25\Desktop\Mediary\.backup-split-20261204\_ops.txt'
$groups = @{}
foreach ($op in $ops) {
  if ([string]::IsNullOrWhiteSpace($op)) { continue }
  $parts = $op.Split('|')
  $f = $parts[0]; $ln = [int]$parts[1]; $act = $parts[2]
  if (-not $groups.ContainsKey($f)) { $groups[$f] = New-Object System.Collections.ArrayList }
  [void]$groups[$f].Add([pscustomobject]@{ Line = $ln; Act = $act })
}
foreach ($f in $groups.Keys) {
  $path = Join-Path $base $f
  $lines = [System.Collections.Generic.List[string]](Get-Content -Encoding UTF8 -LiteralPath $path)
  $items = $groups[$f] | Sort-Object -Property Line -Descending
  foreach ($it in $items) {
    $idx = $it.Line - 1
    if ($idx -lt 0 -or $idx -ge $lines.Count) { Write-Output "OOR $f $($it.Line)"; continue }
    if ($it.Act -eq 'del') { $lines.RemoveAt($idx) }
    else {
      $new = $it.Act.Substring(5)
      $old = $lines[$idx].Trim()
      $lines[$idx] = $new
      Write-Output ("{0}:{1}  - {2}" -f $f, $it.Line, $old)
      Write-Output ("{0}:{1}  + {2}" -f $f, $it.Line, $new.Trim())
    }
  }
  [System.IO.File]::WriteAllLines($path, $lines, (New-Object System.Text.UTF8Encoding($false)))
}
Write-Output 'DONE'