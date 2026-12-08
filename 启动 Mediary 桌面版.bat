@echo off
chcp 936 >nul
setlocal
cd /d "%~dp0"

rem ============================================================
rem Mediary 桌面版启动器（原生 Flutter Windows 窗口，不是浏览器壳）
rem   - 源码比 Release 里的 app.so 新，就先自动构建一遍
rem   - 已经在跑就不重复起第二个实例
rem   - 先确保本机索引服务在 8790 上跑着
rem   - 再拉起 Release 原生 exe
rem 注意：本文件必须存成 GBK（代码页 936）。
rem      之前存成 UTF-8 又写 chcp 65001，cmd 会按旧代码页逐行读文件，
rem      含中文的行被切碎当成命令执行，整个 bat 直接崩掉——服务根本没起来，
rem      应用就一直显示「全部文件 0 个文件」。
rem
rem 为什么现在要自动构建：Flutter Windows 的 Dart 代码全部编进
rem data\app.so，几十 KB 的 exe 只是外壳、几乎不变。以前只判断 exe 在不在，
rem 所以改完代码忘了构建，双击看到的还是上一版界面——实测 18:48 双击起来的
rem 仍是 18:17 那一版构建，正是「改了但没看到」的来源。
rem 现在把 app\lib、app\windows、pubspec.yaml 里最新的修改时间和 app.so 比，
rem 源码更新就先构建，保证双击一次看到的就是当前源码。
rem ============================================================

set "EXE=%~dp0app\build\windows\x64\runner\Release\mediary.exe"
set "SO=%~dp0app\build\windows\x64\runner\Release\data\app.so"

rem --- 0) 已经在跑：别再起第二个。两个实例会抢同一份缩略图缓存互相踩 ---
powershell -NoProfile -Command "if(Get-Process mediary -ErrorAction SilentlyContinue){exit 0}else{exit 1}"
if not errorlevel 1 (
  echo [i] Mediary 已经在运行，本次不再启动第二个实例。
  echo     要先换成本次构建，请关掉现有窗口后再双击本图标。
  exit /b 0
)

rem --- 1) 源码是否比 app.so 新：退出码 0=要构建，1=已是最新 ---
powershell -NoProfile -Command "$so=(Get-Item -LiteralPath '%SO%' -ErrorAction SilentlyContinue).LastWriteTime; if(-not $so){exit 0}; $src=@(); $src+=(Get-ChildItem -LiteralPath '%~dp0app\lib' -Recurse -File).LastWriteTime; $src+=(Get-ChildItem -LiteralPath '%~dp0app\windows' -Recurse -File).LastWriteTime; $src+=(Get-Item -LiteralPath '%~dp0app\pubspec.yaml').LastWriteTime; $newest=($src | Sort-Object -Descending | Select-Object -First 1); if($newest -gt $so){exit 0}else{exit 1}"
if errorlevel 1 (
  echo [i] Release 已是当前源码的构建，直接启动
) else (
  call :build || exit /b 1
)

if not exist "%EXE%" (
  echo [x] 找不到原生 exe：
  echo     %EXE%
  pause
  exit /b 1
)

rem --- 2) 索引服务：探一下 8790，别重复拉起；没起就拉起并等它就绪 ---
powershell -NoProfile -Command "try{ $r=Invoke-WebRequest -Uri 'http://127.0.0.1:8790/api/health' -TimeoutSec 2 -UseBasicParsing; if($r.StatusCode -eq 200){exit 0} }catch{}; exit 1"
if errorlevel 1 (
  echo [i] 索引服务没在跑，先启动 service\run_service.ps1
  start "" /min powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0service\run_service.ps1"
  powershell -NoProfile -Command "for($i=0;$i -lt 25;$i++){ try{ $r=Invoke-WebRequest -Uri 'http://127.0.0.1:8790/api/health' -TimeoutSec 2 -UseBasicParsing; if($r.StatusCode -eq 200){ exit 0 } }catch{}; Start-Sleep -Milliseconds 1000 }; exit 1"
  if errorlevel 1 echo [!] 索引服务 25 秒内没就绪，应用会自己重试连接
) else (
  echo [i] 索引服务已在 8790 运行
)

for %%I in ("%SO%") do echo [i] 本次运行的构建时间：%%~tI
echo [i] 启动 Mediary 原生窗口
start "" "%EXE%"
exit /b 0

rem ============================================================
rem 子过程：构建 Release。失败就停在这里，不启动窗口。
rem ============================================================
:build
echo [i] 源码比 Release 新，先构建（约一分钟，构建完自动开窗口）
set "FLB=flutter"
if exist "%USERPROFILE%\flutter\flutter\bin\flutter.bat" set "FLB=%USERPROFILE%\flutter\flutter\bin\flutter.bat"
pushd "%~dp0app"
call "%FLB%" build windows --release
set "RC=%ERRORLEVEL%"
popd
if not "%RC%"=="0" (
  echo [x] 构建失败，退出码 %RC%，窗口没有启动。
  pause
  exit /b 1
)
exit /b 0