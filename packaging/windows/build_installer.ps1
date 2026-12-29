# Mediary Windows 安装包一键构建（在仓库根或任意目录跑均可）
#
# 前置：Flutter SDK、NSIS 3（https://nsis.sourceforge.io/Download，
# 装完 makensis 不在 PATH 也行，本脚本按默认安装位置找）。
# 跑之前先退出正在运行的 Mediary（标题菜单「退出应用」），
# 否则 Release 文件被占用，flutter build 的 install 阶段会失败。
#
# 用法（PowerShell）：
#   powershell -ExecutionPolicy Bypass -File packaging\windows\build_installer.ps1
# 产物：dist\Mediary-<版本>-build<构建号>-windows-x64-setup.exe

$ErrorActionPreference = "Stop"
$Root = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$App = Join-Path $Root "app"
$Service = Join-Path $Root "service"
$Release = Join-Path $App "build\windows\x64\runner\Release"
$Dist = Join-Path $Root "dist"

# 版本号以 app/pubspec.yaml 为准（0.3.3+10 → VERSION=0.3.3 BUILD=10）
$pubspec = Get-Content (Join-Path $App "pubspec.yaml") -Raw
if ($pubspec -notmatch "(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)") {
  throw "pubspec.yaml 里读不到 version: x.y.z+n"
}
$Version = $Matches[1]
$Build = $Matches[2]
Write-Host "[1/4] Mediary $Version+$Build"

$flutter = (Get-Command flutter -ErrorAction SilentlyContinue).Source
if (-not $flutter) { $flutter = "C:\Users\qq_25\flutter\bin\flutter.bat" }
if (-not (Test-Path $flutter)) { throw "找不到 flutter：$flutter" }
$dart = Join-Path (Split-Path (Split-Path $flutter)) "cache\dart-sdk\bin\dart.exe"
if (-not (Test-Path $dart)) { throw "找不到 dart：$dart" }

Write-Host "[2/4] flutter build windows --release"
Push-Location $App
try {
  & cmd /c "`"$flutter`" build windows --release"
  if ($LASTEXITCODE -ne 0) { throw "flutter build 失败（退出码 $LASTEXITCODE）。Mediary 还在运行的话先退出再跑。" }
} finally { Pop-Location }

Write-Host "[3/4] 编索引服务进 Release（应用按同目录找 mediary_service.exe）"
Push-Location $Service
try {
  & $dart compile exe bin\mediary_service.dart -o (Join-Path $Release "mediary_service.exe")
  if ($LASTEXITCODE -ne 0) { throw "服务编译失败（退出码 $LASTEXITCODE）" }
} finally { Pop-Location }

$makensis = (Get-Command makensis -ErrorAction SilentlyContinue).Source
if (-not $makensis) {
  foreach ($p in @("${env:ProgramFiles(x86)}\NSIS\makensis.exe", "$env:ProgramFiles\NSIS\makensis.exe")) {
    if (Test-Path $p) { $makensis = $p; break }
  }
}
if (-not $makensis) { throw "找不到 makensis，先装 NSIS 3：https://nsis.sourceforge.io/Download" }

Write-Host "[4/4] makensis 打包"
New-Item -ItemType Directory -Force $Dist | Out-Null
& $makensis "/DVERSION=$Version" "/DBUILD=$Build" (Join-Path $PSScriptRoot "mediary.nsi")
if ($LASTEXITCODE -ne 0) { throw "makensis 失败（退出码 $LASTEXITCODE）" }

$out = Join-Path $Dist "Mediary-$Version-build$Build-windows-x64-setup.exe"
$size = [math]::Round((Get-Item $out).Length / 1MB, 1)
Write-Host "完成：$out（$size MB）"
Write-Host "静默安装（更新 helper 同款）：$out /S"
