@echo off
rem ============================================================
rem 2026-12-06 修正：默认入口改回原生桌面程序。
rem 之前这里调 serve.ps1，用 Edge 打开 app\build\web 的静态页面——
rem 那是网页版：没有整机文件、没有内嵌视频、音频倍速跟浏览器走。
rem 网页版仍保留，需要时显式运行： powershell -File serve.ps1 -Web
rem ============================================================
title Mediary
cd /d "%~dp0"
call "%~dp0启动 Mediary 桌面版.bat"
exit /b %errorlevel%