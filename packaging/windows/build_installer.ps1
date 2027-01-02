# Mediary Windows installer one-click build (run from repo root or anywhere)
#
# Prerequisites: Flutter SDK, NSIS 3 (https://nsis.sourceforge.io/Download;
# makensis need not be on PATH, this script checks default install locations).
# Quit Mediary first (title menu > Quit), otherwise Release files are locked
# and the flutter build install stage fails.
#
# Usage (PowerShell):
#   powershell -ExecutionPolicy Bypass -File packaging\windows\build_installer.ps1
# Output: dist\Mediary-<version>-build<build>-windows-x64-setup.exe
# NOTE: keep this file pure ASCII. Windows PowerShell 5.1 reads BOM-less
# UTF-8 as ANSI, which garbles non-ASCII text and breaks parsing.

param(
  [string]$FlutterExe,
  [string]$DartExe
)

$ErrorActionPreference = "Stop"
$Root = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$App = Join-Path $Root "app"
$Service = Join-Path $Root "service"
$Release = Join-Path $App "build\windows\x64\runner\Release"
$Dist = Join-Path $Root "dist"

# Version from app/pubspec.yaml (0.3.3+10 -> VERSION=0.3.3 BUILD=10)
$pubspec = Get-Content (Join-Path $App "pubspec.yaml") -Raw
if ($pubspec -notmatch "(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)") {
  throw "version x.y.z+n not found in pubspec.yaml"
}
$Version = $Matches[1]
$Build = $Matches[2]
Write-Host "[1/4] Mediary $Version+$Build"

# 2027-01-02 dynamic paths: tool lookup order is explicit parameter,
# MEDIARY_FLUTTER / MEDIARY_DART environment variable, mediary.local.json at
# the repo root (copy mediary.local.example.json), then PATH. No absolute
# machine path is baked into this script any more. Candidates whose SDK
# reports version 0.0.0-unknown are skipped when a usable alternative exists:
# pub rejects such a FLUTTER_ROOT.
function Get-MediaryLocalConfig([string]$repoRoot) {
  $cfgPath = Join-Path $repoRoot 'mediary.local.json'
  if (Test-Path -LiteralPath $cfgPath) {
    try { return (Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json) } catch {}
  }
  return $null
}
function Test-FlutterSdkUsable([string]$flutterBat) {
  $verFile = Join-Path (Split-Path -Parent $flutterBat) 'cache\flutter.version.json'
  if (Test-Path -LiteralPath $verFile) {
    try {
      $v = (Get-Content -LiteralPath $verFile -Raw | ConvertFrom-Json).frameworkVersion
      if ($v -eq '0.0.0-unknown') { return $false }
    } catch {}
  }
  return $true
}
function Resolve-MediaryFlutter([string]$explicit, [string]$repoRoot) {
  $cfg = Get-MediaryLocalConfig $repoRoot
  $cands = @()
  if ($explicit) { $cands += $explicit }
  if ($env:MEDIARY_FLUTTER) { $cands += $env:MEDIARY_FLUTTER }
  if ($cfg -and $cfg.flutter) { $cands += [string]$cfg.flutter }
  $onPath = Get-Command flutter -ErrorAction SilentlyContinue
  if ($onPath) { $cands += $onPath.Source }
  $existing = @($cands | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
  foreach ($c in $existing) {
    if (Test-FlutterSdkUsable $c) { return (Resolve-Path -LiteralPath $c).Path }
  }
  if ($existing.Count -gt 0) { return (Resolve-Path -LiteralPath $existing[0]).Path }
  return $null
}
$flutter = Resolve-MediaryFlutter $FlutterExe $Root
if (-not $flutter) { throw 'flutter not found. Pass -FlutterExe <path to flutter.bat>, set MEDIARY_FLUTTER, or copy mediary.local.example.json to mediary.local.json and fill in flutter.' }
# dart: -DartExe, then MEDIARY_DART, then mediary.local.json, then the dart
# shipped inside the same SDK (flutter\bin\cache\dart-sdk; 2027-01-01 fix:
# dart lives under flutter\bin\cache, not flutter\cache).
$dart = $null
$cfgDart = Get-MediaryLocalConfig $Root
foreach ($c in @($DartExe, $env:MEDIARY_DART, $(if ($cfgDart) { [string]$cfgDart.dart }))) {
  if ($c -and (Test-Path -LiteralPath $c)) { $dart = (Resolve-Path -LiteralPath $c).Path; break }
}
if (-not $dart) {
  $beside = Join-Path (Split-Path $flutter) "cache\dart-sdk\bin\dart.exe"
  if (Test-Path $beside) { $dart = $beside }
}
if (-not $dart) { throw 'dart not found. Pass -DartExe <path>, set MEDIARY_DART, or fill in dart in mediary.local.json.' }

Write-Host "[2/4] flutter build windows --release"
Push-Location $App
try {
  & cmd /c "`"$flutter`" build windows --release"
  if ($LASTEXITCODE -ne 0) { throw "flutter build failed (exit $LASTEXITCODE). Quit Mediary first if it is running." }
} finally { Pop-Location }

# LGPL compliance: third-party notices + license texts ship beside the exe
# (libmpv-2.dll is an LGPL build; see docs/spec compliance doc).
$Licenses = Join-Path $Root "licenses"
if (-not (Test-Path (Join-Path $Licenses "THIRD_PARTY_NOTICES.md"))) {
  throw "licenses\THIRD_PARTY_NOTICES.md missing, refusing to package"
}
Copy-Item $Licenses (Join-Path $Release "licenses") -Recurse -Force

Write-Host "[3/4] compile index service into Release (app looks for mediary_service.exe beside itself)"
Push-Location $Service
try {
  & $dart compile exe bin\mediary_service.dart -o (Join-Path $Release "mediary_service.exe")
  if ($LASTEXITCODE -ne 0) { throw "service compile failed (exit $LASTEXITCODE)" }
} finally { Pop-Location }

$makensis = (Get-Command makensis -ErrorAction SilentlyContinue).Source
if (-not $makensis) {
  foreach ($p in @("${env:ProgramFiles(x86)}\NSIS\makensis.exe", "$env:ProgramFiles\NSIS\makensis.exe")) {
    if (Test-Path $p) { $makensis = $p; break }
  }
}
if (-not $makensis) { throw "makensis not found, install NSIS 3: https://nsis.sourceforge.io/Download" }

Write-Host "[4/4] makensis packaging"
New-Item -ItemType Directory -Force $Dist | Out-Null
& $makensis "/DVERSION=$Version" "/DBUILD=$Build" (Join-Path $PSScriptRoot "mediary.nsi")
if ($LASTEXITCODE -ne 0) { throw "makensis failed (exit $LASTEXITCODE)" }

$out = Join-Path $Dist "Mediary-$Version-build$Build-windows-x64-setup.exe"
$size = [math]::Round((Get-Item $out).Length / 1MB, 1)
Write-Host "Done: $out ($size MB)"
Write-Host "Silent install (same as update helper): $out /S"
