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

$flutter = (Get-Command flutter -ErrorAction SilentlyContinue).Source
if (-not $flutter) { $flutter = "C:\Users\qq_25\flutter\bin\flutter.bat" }
if (-not (Test-Path $flutter)) { throw "flutter not found: $flutter" }
# 2027-01-01 fix: dart lives under flutter\bin\cache, not flutter\cache (fallback path was untested)
$dart = Join-Path (Split-Path $flutter) "cache\dart-sdk\bin\dart.exe"
if (-not (Test-Path $dart)) { throw "dart not found: $dart" }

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
