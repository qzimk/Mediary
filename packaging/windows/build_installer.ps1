# Mediary Windows installer one-click build (run from repo root or anywhere)
#
# Prerequisites: Flutter SDK, NSIS 3 (https://nsis.sourceforge.io/Download;
# makensis need not be on PATH, this script checks default install locations).
# Quit Mediary first (title menu > Quit), otherwise Release files are locked
# and the flutter build install stage fails. This script checks for a running
# Mediary up front and refuses to build, instead of dying halfway through.
#
# Usage (PowerShell):
#   powershell -ExecutionPolicy Bypass -File packaging\windows\build_installer.ps1
#   ... -FlutterExe "D:\sdk\flutter\bin\flutter.bat"   # pin a specific SDK
#   ... -Pub                                          # resolve packages first
#
# The default build passes --no-pub: on the way to a release package the
# packages are already resolved, and an extra pub run rewrites the generated
# plugin list under app\. Both the gate (test\run_all.ps1) and this script then
# use the same resolved state. Pass -Pub on a fresh clone, when
# app\.dart_tool\package_config.json does not exist yet.
#
# Output: dist\Mediary-<version>-build<build>-windows-x64-setup.exe
# NOTE: keep this file pure ASCII. Windows PowerShell 5.1 reads BOM-less
# UTF-8 as ANSI, which garbles non-ASCII text and breaks parsing.

param(
  [string]$FlutterExe,
  [string]$DartExe,
  [switch]$Pub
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
Write-Host "[1/5] Mediary $Version+$Build"

# Resolve the Flutter SDK: -FlutterExe, then MEDIARY_FLUTTER, then
# mediary.local.json at the repo root, then PATH. (2027-01-02: the old
# FLUTTER_ROOT and per-user install-location guesses are gone; machine paths
# live in the git-ignored mediary.local.json, template mediary.local.example.json.)
# One machine can hold several SDKs and the one picked here decides the engine
# and Dart used for the build, so keep the gate and this packaging script on
# the same SDK (pass -FlutterExe when unsure).
# 2027-01-02 dynamic paths: tool lookup order is explicit parameter,
# MEDIARY_FLUTTER / MEDIARY_DART environment variable, mediary.local.json at
# the repo root (copy mediary.local.example.json), then PATH. No absolute
# machine path is baked into this script any more.
function Get-MediaryLocalConfig([string]$repoRoot) {
  $cfgPath = Join-Path $repoRoot 'mediary.local.json'
  if (Test-Path -LiteralPath $cfgPath) {
    try { return (Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json) } catch {}
  }
  return $null
}
function Resolve-MediaryTool([string]$name, [string]$explicit, [string]$envValue, $config) {
  $cands = @()
  if ($explicit) { $cands += $explicit }
  if ($envValue) { $cands += $envValue }
  if ($config -and $config.$name) { $cands += [string]$config.$name }
  foreach ($c in $cands) {
    if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path }
  }
  $onPath = Get-Command $name -ErrorAction SilentlyContinue
  if ($onPath) { return $onPath.Source }
  return $null
}
$localConfig = Get-MediaryLocalConfig $Root
$flutter = Resolve-MediaryTool 'flutter' $FlutterExe $env:MEDIARY_FLUTTER $localConfig
if (-not $flutter) {
  throw "flutter not found. Pass -FlutterExe <path to flutter.bat>, set MEDIARY_FLUTTER, or copy mediary.local.example.json to mediary.local.json and fill in flutter."
}

# dart: -DartExe, then MEDIARY_DART, then mediary.local.json, then the dart
# shipped inside the same SDK (<sdk>\bin\cache\dart-sdk), then PATH.
$dart = Resolve-MediaryTool 'dart' $DartExe $env:MEDIARY_DART $localConfig
if (-not $dart) {
  $besideFlutter = Join-Path (Split-Path $flutter) "cache\dart-sdk\bin\dart.exe"
  if (Test-Path $besideFlutter) { $dart = $besideFlutter }
}
if (-not $dart) { throw "dart not found. Pass -DartExe <path>, set MEDIARY_DART, or fill in dart in mediary.local.json." }
Write-Host "      flutter: $flutter"
Write-Host "      dart:    $dart"

# The Release exe is locked while Mediary runs; fail early with a clear reason.
$busy = @(Get-Process -Name mediary, mediary_service, mediary_service_v28 -ErrorAction SilentlyContinue)
if ($busy.Count -gt 0) {
  $names = ($busy | ForEach-Object { "$($_.ProcessName)#$($_.Id)" }) -join ", "
  throw "Mediary is running ($names). Quit it first: the Release folder cannot be overwritten while it holds the exe."
}
if (-not $Pub) {
  if (-not (Test-Path (Join-Path $App ".dart_tool\package_config.json"))) {
    throw "app\.dart_tool\package_config.json is missing. Rerun with -Pub once to resolve packages."
  }
}

Push-Location $App
try {
  if ($Pub) {
    Write-Host "[2/5] flutter pub get"
    & cmd /c "`"$flutter`" pub get"
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed (exit $LASTEXITCODE)" }
  }
  Write-Host "[3/5] flutter build windows --release$(if ($Pub) { '' } else { ' --no-pub' })"
  $buildArgs = "build windows --release"
  if (-not $Pub) { $buildArgs += " --no-pub" }
  & cmd /c "`"$flutter`" $buildArgs"
  if ($LASTEXITCODE -ne 0) { throw "flutter build failed (exit $LASTEXITCODE). Quit Mediary first if it is running." }
}
finally { Pop-Location }

Write-Host "[4/5] compile index service into Release (app looks for mediary_service.exe beside itself)"
if ($Pub) {
  Push-Location $Service
  try {
    & $dart pub get
    if ($LASTEXITCODE -ne 0) { throw "service pub get failed (exit $LASTEXITCODE)" }
  } finally { Pop-Location }
}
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

# makensis reads a BOM-less script as ANSI. mediary.nsi carries Chinese text, so
# without a UTF-8 BOM it aborts at line 1 with "Bad text encoding". Check here so
# the reason is obvious instead of surfacing as a cryptic makensis failure.
$nsi = Join-Path $PSScriptRoot "mediary.nsi"
$nsiBytes = [System.IO.File]::ReadAllBytes($nsi)
$hasBom = $nsiBytes.Length -ge 3 -and $nsiBytes[0] -eq 0xEF -and $nsiBytes[1] -eq 0xBB -and $nsiBytes[2] -eq 0xBF
$hasNonAscii = $false
foreach ($byte in $nsiBytes) { if ($byte -gt 127) { $hasNonAscii = $true; break } }
if ($hasNonAscii -and -not $hasBom) {
  throw "mediary.nsi has non-ASCII text but no UTF-8 BOM. Re-save it as UTF-8 with BOM, otherwise makensis aborts with 'Bad text encoding'."
}

Write-Host "[5/5] makensis packaging"
New-Item -ItemType Directory -Force $Dist | Out-Null
& $makensis "/DVERSION=$Version" "/DBUILD=$Build" $nsi
if ($LASTEXITCODE -ne 0) { throw "makensis failed (exit $LASTEXITCODE)" }

$out = Join-Path $Dist "Mediary-$Version-build$Build-windows-x64-setup.exe"
$size = [math]::Round((Get-Item $out).Length / 1MB, 1)
Write-Host "Done: $out ($size MB)"
Write-Host "Silent install (same as update helper): $out /S"
