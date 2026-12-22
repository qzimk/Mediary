# 把 docs/changes 里未消费的碎片按类别汇总成 Markdown 打印到屏幕（不写文件）。
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File test\changes.ps1
#   powershell ... -File test\changes.ps1 -Status draft
#   powershell ... -File test\changes.ps1 -Kind ui
#
# 只读 front matter 的 kind/status 和正文第一段；status=draft 视为未消费。

param(
  [string]$Dir = 'docs/changes',
  [string]$Status = 'draft',
  [string]$Kind = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$path = Join-Path $root $Dir
if (-not (Test-Path -LiteralPath $path)) {
  Write-Host "没有目录：$path"
  exit 0
}

$items = New-Object System.Collections.Generic.List[object]
foreach ($f in (Get-ChildItem -LiteralPath $path -Filter '*.md' | Sort-Object Name)) {
  if ($f.Name -in @('0000-template.md', 'README.md')) { continue }
  $lines = @(Get-Content -LiteralPath $f.FullName -Encoding UTF8 -ErrorAction SilentlyContinue)
  if ($lines.Count -eq 0) { continue }

  $kind = 'misc'
  $st = 'draft'
  $i = 0
  if ($lines[0].Trim() -eq '---') {
    $i = 1
    while ($i -lt $lines.Count -and $lines[$i].Trim() -ne '---') {
      if ($lines[$i] -match '^kind:\s*(.+)$') { $kind = $Matches[1].Trim() }
      if ($lines[$i] -match '^status:\s*(.+)$') { $st = $Matches[1].Trim() }
      $i++
    }
    $i++
  }
  if ($Kind -and $kind -ne $Kind) { continue }
  if ($Status -and $st -ne $Status) { continue }

  $title = ''
  $body = New-Object System.Collections.Generic.List[string]
  $inItem = $false
  for (; $i -lt $lines.Count; $i++) {
    $l = $lines[$i]
    if ($l -match '^-\s+(.+)$') {
      if ($inItem) { break }
      $title = $Matches[1].Trim()
      $inItem = $true
      continue
    }
    if ($inItem -and $l.Trim().Length -gt 0) { $body.Add($l.Trim()) }
  }
  if (-not $title) { $title = $f.BaseName }
  $items.Add([pscustomobject]@{
    kind  = $kind
    title = $title
    body  = ($body -join ' ')
    file  = $f.Name
  })
}

if ($items.Count -eq 0) {
  Write-Host "没有 status=$Status 的变更碎片。"
  exit 0
}

Write-Output "## 变更汇总（status=$Status，共 $($items.Count) 条）"
foreach ($g in ($items | Group-Object kind | Sort-Object Name)) {
  Write-Output ''
  Write-Output "### $($g.Name)"
  foreach ($it in $g.Group) {
    Write-Output "- $($it.title)"
    if ($it.body) { Write-Output "  $($it.body)" }
  }
}
Write-Output ''
Write-Output '<!-- 复制到 release notes 后，把对应文件的 status 改成 consumed。 -->'
