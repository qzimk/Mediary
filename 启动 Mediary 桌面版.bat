@echo off
chcp 936 >nul
setlocal
cd /d "%~dp0"

rem ============================================================
rem Mediary 桌面版启动器（原生 Flutter Windows 窗口，不是浏览器壳）
rem   - 先确保本机索引服务在 8790 上跑着
rem   - 再拉起 Release 原生 exe
rem 注意：本文件必须存成 GBK（代码页 936）。
rem      之前存成 UTF-8 又写 chcp 65001，cmd 会按旧代码页逐行读文件，
rem      含中文的行被切碎当成命令执行，整个 bat 直接崩掉——服务根本没起来，
rem      应用就一直显示「全部文件 0 个文件」。
rem ============================================================

set "EXE=%~dp0app\build\windows\x64\runner\Release\mediary.exe"

if not exist "%EXE%" (
  echo [x] 找不到原生 exe：
  echo     %EXE%
  echo     先在 app 目录执行： flutter build windows --release
  pause
  exit /b 1
)

rem --- 索引服务：探一下 8790，别重复拉起；没起就拉起并等它就绪 ---
powershell -NoProfile -Command "try{ $r=Invoke-WebRequest -Uri 'http://127.0.0.1:8790/api/health' -TimeoutSec 2 -UseBasicParsing; if($r.StatusCode -eq 200){exit 0} }catch{}; exit 1"
if errorlevel 1 (
  echo [i] 索引服务没在跑，先启动 service\run_service.ps1
  start "" /min powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0service\run_service.ps1"
  powershell -NoProfile -Command "for($i=0;$i -lt 25;$i++){ try{ $r=Invoke-WebRequest -Uri 'http://127.0.0.1:8790/api/health' -TimeoutSec 2 -UseBasicParsing; if($r.StatusCode -eq 200){ exit 0 } }catch{}; Start-Sleep -Milliseconds 1000 }; exit 1"
  if errorlevel 1 echo [!] 索引服务 25 秒内没就绪，应用会自己重试连接
) else (
  echo [i] 索引服务已在 8790 运行
)

echo [i] 启动 Mediary 原生窗口
start "" "%EXE%"
exit /b 0