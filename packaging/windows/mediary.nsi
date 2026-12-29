; Mediary Windows 安装包（NSIS）
;
; 为什么 NSIS：静默更新口径已定 exe 安装包用 NSIS /S
; （service/lib/apply_update.dart、docs/设计系统.md 更新段）。
; 为什么装到用户目录：per-user 安装不用管理员权限，/S 静默更新
; 不会弹 UAC；装 Program Files 则每次更新都要提权，违背
; 「软件关闭 → 知道更新完成 → 软件重启」口径。
;
; 构建入口是同目录 build_installer.ps1（先 flutter build +
; 编服务二进制进 Release，再调 makensis 传版本号）。
; 手工调：makensis /DVERSION=0.3.3 /DBUILD=10 mediary.nsi

Unicode True
!include "MUI2.nsh"
!include "LogicLib.nsh"

!ifndef VERSION
  !define VERSION "0.3.3"
!endif
!ifndef BUILD
  !define BUILD "10"
!endif
; Release 产物目录（含 mediary.exe 与 mediary_service.exe），
; 相对本脚本：仓库根/app/build/windows/x64/runner/Release
!ifndef RELEASE_DIR
  !define RELEASE_DIR "..\..\app\build\windows\x64\runner\Release"
!endif

!define APP_NAME "Mediary"
!define APP_EXE "mediary.exe"
!define SERVICE_EXE "mediary_service.exe"
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Mediary"

Name "${APP_NAME} ${VERSION}"
OutFile "..\..\dist\Mediary-${VERSION}-build${BUILD}-windows-x64-setup.exe"
InstallDir "$LOCALAPPDATA\Programs\Mediary"
InstallDirRegKey HKCU "Software\Mediary" "InstallDir"
RequestExecutionLevel user
SetCompressor /SOLID lzma
BrandingText "Mediary — One Library. Every Format."

!define MUI_ICON "..\..\app\windows\runner\resources\app_icon.ico"
!define MUI_UNICON "..\..\app\windows\runner\resources\app_icon.ico"
!define MUI_ABORTWARNING
; 静默更新由 helper 拉起新版，安装器自己不自动启动（/S 时本就不跑）。
!define MUI_FINISHPAGE_RUN "$INSTDIR\${APP_EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "启动 Mediary"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"

VIProductVersion "${VERSION}.${BUILD}"
VIAddVersionKey "ProductName" "Mediary"
VIAddVersionKey "FileVersion" "${VERSION}.${BUILD}"
VIAddVersionKey "FileDescription" "Mediary 安装包"
VIAddVersionKey "LegalCopyright" "qzimk"

; 覆盖安装前停掉占文件的进程：应用本体（收进托盘也算在跑）
; 与索引服务。静默更新时 helper 已停服务，这里再兜一层。
Function StopRunning
  nsExec::ExecToLog 'taskkill /IM ${APP_EXE} /F'
  nsExec::ExecToLog 'taskkill /IM ${SERVICE_EXE} /F'
  Sleep 500
FunctionEnd

Section "Mediary" SecMain
  SectionIn RO
  Call StopRunning
  SetOutPath "$INSTDIR"
  ; Release 整包：mediary.exe、flutter/插件 DLL、data\、
  ; pdfium/exiftool、mediary_service.exe（服务与应用同目录，
  ; 应用按同目录找服务，见 app/lib/src/plat/perms_io.dart）。
  File /r "${RELEASE_DIR}\*.*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  WriteRegStr HKCU "Software\Mediary" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "Mediary"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}+${BUILD}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "qzimk"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\${APP_EXE}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "${UNINSTALL_KEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
  CreateShortcut "$DESKTOP\Mediary.lnk" "$INSTDIR\${APP_EXE}"
  CreateDirectory "$SMPROGRAMS\Mediary"
  CreateShortcut "$SMPROGRAMS\Mediary\Mediary.lnk" "$INSTDIR\${APP_EXE}"
  CreateShortcut "$SMPROGRAMS\Mediary\卸载 Mediary.lnk" "$INSTDIR\Uninstall.exe"
SectionEnd

Section "Uninstall"
  nsExec::ExecToLog 'taskkill /IM ${APP_EXE} /F'
  nsExec::ExecToLog 'taskkill /IM ${SERVICE_EXE} /F'
  Sleep 500
  RMDir /r "$INSTDIR"
  Delete "$DESKTOP\Mediary.lnk"
  RMDir /r "$SMPROGRAMS\Mediary"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  DeleteRegKey HKCU "Software\Mediary"
  ; 用户数据（%APPDATA%\Mediary 的 prefs、索引缓存）不删，
  ; 重装即恢复；要清干净用户自己删。
SectionEnd
