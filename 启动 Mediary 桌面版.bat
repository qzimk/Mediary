@echo off
chcp 936 >nul
setlocal
cd /d "%~dp0"

rem ============================================================
rem Mediary 桌面版启动器（原生 Flutter Windows 窗口，不是浏览器壳）
rem   - 源码比构建印记新，就先自动构建一遍
rem   - 已经在跑就不重复起第二个实例
rem   - 先确保本机索引服务在 8790 上跑着
rem   - 再拉起 Release 原生 exe
rem 注意：本文件必须存成 GBK（代码页 936），且行尾必须是 CRLF。
rem      UTF-8 会被 cmd 按旧代码页逐行读碎；只有 LF 的 bat 在 cmd 里会
rem      直接当坏文件处理——双击什么都不出现，连窗口都没有。
rem      .gitattributes 里已锁 *.bat 用 eol=crlf，别让 git 再改回 LF。
rem
rem 为什么要看构建印记：Flutter Windows 的 Dart 代码全部编进
rem data\app.so，几十 KB 的 exe 只是外壳、几乎不变。以前只判断 exe 在不在，
rem 所以改完代码忘了构建，双击看到的还是上一版界面（实测 18:48 双击起来的
rem 仍是 18:17 那一版构建）。
rem 也不能直接拿 app.so 的时间戳比：源码内容没变时 flutter 认为无事可做，
rem 只花 14 秒走一遍流程、app.so 原封不动，于是永远「看着像旧构建」。
rem 所以构建成功后写一个 .build_stamp 记下当时源码的最新修改时间，
rem 下次比的就是这个印记，既不会漏构建，也不会每次白跑一遍。
rem ============================================================

set "EXE=%~dp0app\build\windows\x64\runner\Release\mediary.exe"
set "SO=%~dp0app\build\windows\x64\runner\Release\data\app.so"
set "STAMP=%~dp0app\build\windows\x64\runner\Release\.build_stamp"

rem --- 0) 已经在跑：别再起第二个。两个实例会抢同一份缩略图缓存互相踩 ---
rem 2026-12-11 修正：以前只看「mediary 进程在不在」。进程活着但窗口不可见时
rem （实测 12-11 09:54 拉起的那次：进程活了几小时，窗口 hwnd 存在但 hidden），
rem 这里会永远判定「已经在运行」然后静默退出——双击没反应，也永远走不到构建。
rem 现在按「有没有窗口」区分：
rem   0 = 已有窗口         → 正常退出
rem   2 = 等了一下才出窗口 → 正常退出（刚启动、窗口还在初始化）
rem   3 = 只有没窗口的残留   → 结束它，继续构建/启动
rem   1 = 没在运行         → 继续
powershell -NoProfile -Command "$p=@(Get-Process mediary -ErrorAction SilentlyContinue); if($p.Count -eq 0){exit 1}; $w=@($p | Where-Object { $_.MainWindowHandle -ne 0 }); if($w.Count -gt 0){exit 0}; for($i=0;$i -lt 20;$i++){ Start-Sleep -Milliseconds 400; $w=@(Get-Process mediary -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 }); if($w.Count -gt 0){exit 2} }; exit 3"
set "RUNSTATE=%ERRORLEVEL%"
if "%RUNSTATE%"=="0" goto already_running
if "%RUNSTATE%"=="2" goto already_running
if "%RUNSTATE%"=="3" (
  echo [!] 发现没有窗口的残留 Mediary 进程，先结束它再继续。
  powershell -NoProfile -Command "Get-Process mediary -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; for($i=0;$i -lt 25;$i++){ if(-not (Get-Process mediary -ErrorAction SilentlyContinue)){break}; Start-Sleep -Milliseconds 200 }"
)
goto running_checked

:already_running
echo [i] Mediary 已经在运行，本次不再启动第二个实例。
echo     要先换成本次构建，请关掉现有窗口后再双击本图标。
exit /b 0

:running_checked

rem --- 1) 需要构建吗：退出码 0=要构建，1=已是最新 ---
powershell -NoProfile -Command "$so=(Get-Item -LiteralPath '%SO%' -ErrorAction SilentlyContinue).LastWriteTime; if(-not $so){exit 0}; $st=(Get-Item -LiteralPath '%STAMP%' -ErrorAction SilentlyContinue).LastWriteTime; if(-not $st){exit 0}; $src=@(); $src+=(Get-ChildItem -LiteralPath '%~dp0app\lib' -Recurse -File | Where-Object { $_.FullName -notmatch '\\ephemeral\\' }).LastWriteTime; $src+=(Get-ChildItem -LiteralPath '%~dp0app\windows' -Recurse -File | Where-Object { $_.FullName -notmatch '\\ephemeral\\' }).LastWriteTime; $src+=(Get-Item -LiteralPath '%~dp0app\pubspec.yaml').LastWriteTime; $newest=($src | Sort-Object -Descending | Select-Object -First 1); if($newest -gt $st){exit 0}else{exit 1}"
if errorlevel 1 (
  echo [i] 已是最新构建，直接启动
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

set "STAMPVAL="
if exist "%STAMP%" set /p STAMPVAL=<"%STAMP%"
if defined STAMPVAL echo [i] 构建印记：%STAMPVAL%
echo [i] 启动 Mediary 原生窗口
rem 交给隐藏窗口的看护脚本：正常关窗就结束，崩了（0xC0000005 这类）自动重开，
rem 最多三次。bat 本身立刻退出，不占一个黑框。
start "" /min powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0service\run_ui.ps1" -Exe "%EXE%" -WorkDir "%~dp0."
exit /b 0

rem ============================================================
rem 子过程：构建 Release 并写构建印记。失败就停在这里，不启动窗口。
rem ============================================================
:build
echo [i] 源码比构建印记新，先构建（构建完自动开窗口）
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
powershell -NoProfile -Command "$src=@(); $src+=(Get-ChildItem -LiteralPath '%~dp0app\lib' -Recurse -File | Where-Object { $_.FullName -notmatch '\\ephemeral\\' }).LastWriteTime; $src+=(Get-ChildItem -LiteralPath '%~dp0app\windows' -Recurse -File | Where-Object { $_.FullName -notmatch '\\ephemeral\\' }).LastWriteTime; $src+=(Get-Item -LiteralPath '%~dp0app\pubspec.yaml').LastWriteTime; $newest=($src | Sort-Object -Descending | Select-Object -First 1); Set-Content -LiteralPath '%STAMP%' -Value $newest.ToString('yyyy-MM-dd HH:mm:ss') -Encoding ascii"
exit /b 0