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
!define MUI_CUSTOMFUNCTION_GUIINIT DarkParent
!define MUI_CUSTOMFUNCTION_UNGUIINIT un.DarkParent

; ---- 安装窗口 UI：与应用同一套 neutral-dark token ----
; 在外的东西也要遵循 UI 体系（设计系统 §7）：深色底、品牌图、
; 白进度条。颜色取 palette.dart：canvas 090909 / surface1 111111 /
; surface3 212121 / text1 F4F4F4。品牌图由 make_brand_assets.py
; 生成（assets\wizard.bmp 164x314、header.bmp 150x57），改 token
; 后重跑脚本。NSIS 原生按钮/输入框仍是系统样式，深色化到此为止，
; 再往下要换安装器框架，不值得。
!define MUI_BGCOLOR 111111
!define MUI_TEXTCOLOR F4F4F4
!define MUI_WELCOMEFINISHPAGE_BITMAP "assets\wizard.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "assets\wizard.bmp"
!define MUI_HEADERIMAGE
!define MUI_HEADERIMAGE_BITMAP "assets\header.bmp"
!define MUI_HEADERIMAGE_RIGHT
!define MUI_HEADERIMAGE_UNBITMAP "assets\header.bmp"
; 进度：平滑白条压 surface3 槽，日志区同深色。
!define MUI_INSTFILESPAGE_PROGRESSBAR "smooth colored"
!define MUI_INSTFILESPAGE_COLORS "F4F4F4 212121"
!define MUI_UNINSTFILESPAGE_PROGRESSBAR "smooth colored"
!define MUI_UNINSTFILESPAGE_COLORS "F4F4F4 212121"

; ---- 自定义页面文案 ----
!define MUI_WELCOMEPAGE_TITLE "Mediary ${VERSION}"
!define MUI_WELCOMEPAGE_TEXT "本地优先的智能媒体库：一个大索引，吸纳来自各存储源的文件，每种格式都有缩略图、波形或回退图标。$\r$\n$\r$\n安装到当前用户目录，不需要管理员权限；已有旧版会原地覆盖，用户数据与索引保留。$\r$\n$\r$\n点击「下一步」继续。"
!define MUI_DIRECTORYPAGE_TEXT_TOP "Mediary 将安装到下面这个文件夹。默认在当前用户目录，静默更新不弹权限提示；改到需要管理员权限的位置会破坏自动更新，建议保持默认。"
!define MUI_INSTFILESPAGE_FINISHHEADER_TEXT "安装完成"
!define MUI_INSTFILESPAGE_FINISHHEADER_SUBTEXT "Mediary 已就绪。"
!define MUI_FINISHPAGE_TITLE "Mediary 已安装"
!define MUI_FINISHPAGE_TEXT "One Library. Every Format.$\r$\n$\r$\n首次打开会自动启动本地索引服务，在设置里添加存储源即可开始索引。"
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

; 父窗口与底部品牌条同深色，避免白边（MUI 占了 .onGUIInit，
; 走它的自定义钩子；卸载器同理）。
Function DarkParent
  SetCtlColors $HWNDPARENT F4F4F4 111111
FunctionEnd
Function un.DarkParent
  SetCtlColors $HWNDPARENT F4F4F4 111111
FunctionEnd

Section "Mediary" SecMain
  SectionIn RO
  DetailPrint "正在准备安装…"
  Call StopRunning
  DetailPrint "正在写入 Mediary 与本地索引服务…"
  SetOutPath "$INSTDIR"
  ; Release 整包：mediary.exe、flutter/插件 DLL、data\、
  ; pdfium/exiftool、mediary_service.exe（服务与应用同目录，
  ; 应用按同目录找服务，见 app/lib/src/plat/perms_io.dart）。
  ; 排除本地跑出来的运行期文件：_exit.log（退出取证）、_trace.on（trace 开关）、
  ; .build_stamp（本地构建时间戳）——这些只属于我这台机器，不该进别人的安装目录。
  File /r /x _exit.log /x _trace.on /x .build_stamp "${RELEASE_DIR}\*.*"
  DetailPrint "正在创建快捷方式与卸载入口…"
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
