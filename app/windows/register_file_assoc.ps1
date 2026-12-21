# Mediary · Windows「打开方式」注册
#
# 做什么：把 mediary.exe 注册成一个能打开媒体文件的程序，于是
#   · 资源管理器 → 右键 →「打开方式」里能看到 Mediary；
#   · 「设置 → 应用 → 默认应用」里能把它设成某些扩展名的默认程序；
#   · 用户选定之后，双击文件就是 `mediary.exe "<路径>"`，应用启动后直接
#     落到那个文件的预览（Dart 侧 main 收参数，见 `_ShellState.openPath`）。
#
# 为什么只写 HKCU：不需要管理员权限，也不动系统级 HKLM。代价是「只为当前
# 用户生效」——对一个桌面个人媒体库来说这就是想要的粒度。
#
# 为什么不去直接写 `UserChoice`（把某个扩展名的默认程序硬改成 Mediary）：
# 从 Win8 起 UserChoice 带一个由系统校验的哈希，程序写进去会被判为篡改并被
# 系统重置。所以这里只做**注册 + 提供能力声明**，把「设为默认」这个动作留给
# 用户在系统设置 / 「打开方式 → 始终使用」里点——那是唯一稳定的做法。
#
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File app\windows\register_file_assoc.ps1
#   powershell ... -File app\windows\register_file_assoc.ps1 -Exe "D:\Mediary\mediary.exe"
#   powershell ... -File app\windows\register_file_assoc.ps1 -Unregister
#
# 幂等：反复跑只是把同一批键写回同样的值，不会产生重复项。

param(
  # mediary.exe 的完整路径。默认取仓库里 Release 产物的位置。
  [string]$Exe = '',
  # 撤销注册（删掉本脚本写过的所有键和值）。
  [switch]$Unregister
)

$ErrorActionPreference = 'Stop'

$progId = 'Mediary.Media'
$appName = 'Mediary'
$appDesc = 'Mediary 媒体库：直接打开并预览媒体文件'
$appKey = 'HKCU:\Software\Classes\Applications\mediary.exe'
$progKey = "HKCU:\Software\Classes\$progId"
$capKey = 'HKCU:\Software\Mediary\Capabilities'
$regApps = 'HKCU:\Software\RegisteredApplications'

# 注册的扩展名 = 预览层在 Windows 上真能渲染的那些。
# 有意不含 svg / ico（桌面端还没接栅格化）、heic / avif / tif（Flutter 的
# 解码器不认）、office（只能给出说明页，不伪造预览）。多注册一个「打不开」
# 的类型，比少注册一个更糟：用户会认为 Mediary 坏了。
$exts = @(
  'jpg', 'jpeg', 'jpe', 'png', 'gif', 'webp', 'bmp',
  'mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi', 'ogv',
  'mp3', 'wav', 'aac', 'm4a', 'flac', 'ogg', 'opus',
  'pdf',
  'md', 'markdown', 'txt', 'log', 'text', 'nfo', 'srt', 'vtt', 'ass', 'ssa',
  'html', 'htm'
)

function Ensure-Key([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) {
    New-Item -Path $path -Force | Out-Null
  }
  return Get-Item -LiteralPath $path
}

function Set-String([string]$path, [string]$name, [string]$value) {
  if (-not (Test-Path -LiteralPath $path)) {
    New-Item -Path $path -Force | Out-Null
  }
  # 默认值（没名字的那个）在 PowerShell 里叫 `(default)`。这里不能用
  # `RegistryKey.SetValue`：`Get-Item` 拿到的键句柄是只读打开的，写会报
  # "Cannot write to the registry key"。
  if ($name -eq '') { $name = '(default)' }
  New-ItemProperty -LiteralPath $path -Name $name -Value $value `
    -PropertyType String -Force | Out-Null
}

function Remove-Value([string]$path, [string]$name) {
  if (-not (Test-Path -LiteralPath $path)) { return }
  if ($name -eq '') { $name = '(default)' }
  Remove-ItemProperty -LiteralPath $path -Name $name -ErrorAction SilentlyContinue
}

if ($Unregister) {
  Remove-Item -LiteralPath $progKey -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $appKey -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath 'HKCU:\Software\Mediary' -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Value $regApps $appName
  foreach ($ext in $exts) {
    Remove-Value "HKCU:\Software\Classes\.$ext\OpenWithProgids" $progId
  }
  Write-Host "[Mediary] 已撤销「打开方式」注册。"
  exit 0
}

if (-not $Exe) {
  $Exe = Join-Path $PSScriptRoot '..\build\windows\x64\runner\Release\mediary.exe'
}
if (-not (Test-Path -LiteralPath $Exe)) {
  Write-Host "[Mediary] 找不到 mediary.exe：$Exe" -ForegroundColor Red
  Write-Host '           先构建（flutter build windows --release），或用 -Exe 指定路径。'
  exit 1
}
$Exe = (Resolve-Path -LiteralPath $Exe).Path
# 命令行模板：引号必须留着——路径里带空格时（Program Files、中文目录名）没有
# 引号就会把路径截成两段。
$command = '"{0}" "%1"' -f $Exe

# 1) ProgId：右键菜单与「打开方式」点开之后到底跑什么。
Set-String $progKey '' 'Mediary 媒体文件'
Set-String "$progKey\DefaultIcon" '' ('"{0}",0' -f $Exe)
Set-String "$progKey\shell\open\command" '' $command

# 2) 每个扩展名的「打开方式」候选（OpenWithProgids 只加候选，不改默认程序）。
foreach ($ext in $exts) {
  Set-String "HKCU:\Software\Classes\.$ext\OpenWithProgids" $progId ''
}

# 3) 老式「打开方式 → 选择其他应用」列表认这条：Applications\<exe>。
Set-String $appKey 'FriendlyAppName' $appName
Set-String "$appKey\shell\open\command" '' $command
foreach ($ext in $exts) {
  Set-String "$appKey\SupportedTypes" ".$ext" ''
}

# 4) 「设置 → 默认应用」里能被选中的正式做法：能力声明 + 注册表登记。
Set-String $capKey 'ApplicationName' $appName
Set-String $capKey 'ApplicationDescription' $appDesc
Set-String $capKey 'ApplicationIcon' ('"{0}",0' -f $Exe)
foreach ($ext in $exts) {
  Set-String "$capKey\FileAssociations" ".$ext" $progId
}
Set-String $regApps $appName 'Software\Mediary\Capabilities'

Write-Host "[Mediary] 已注册：$Exe" -ForegroundColor Green
Write-Host ("   ProgId   {0}" -f $progId)
Write-Host ("   命令     {0}" -f $command)
Write-Host ("   扩展名   {0} 个：{1}" -f $exts.Count, ($exts -join ' '))
Write-Host '   设为默认：资源管理器右键文件 → 打开方式 → 选择其他应用 → Mediary → 始终使用'
