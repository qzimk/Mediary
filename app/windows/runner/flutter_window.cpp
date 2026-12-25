#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>
#include <windows.h>
#include <windowsx.h>

#include <cstdio>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"
#include "utils.h"

namespace {

// 托盘回调消息：`Shell_NotifyIcon` 把鼠标事件回投到主窗口。
constexpr UINT kTrayCallbackMessage = WM_APP + 1;
constexpr UINT kTrayIconId = 1;
constexpr UINT kMenuItemShow = 1001;
constexpr UINT kMenuItemPause = 1002;
constexpr UINT kMenuItemQuit = 1003;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Dart ⇄ 原生：托盘这一层的唯一约定。
  tray_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "mediary/tray",
          &flutter::StandardMethodCodec::GetInstance());
  tray_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "setPaused") {
          const auto* paused = std::get_if<bool>(call.arguments());
          index_paused_ = paused != nullptr && *paused;
          CreateTrayIcon();
          result->Success();
          return;
        }
        if (method == "takePendingPath") {
          // Dart 来取「它还没挂上处理器时收到的路径」。取完即清，只交付一次。
          dart_ready_ = true;
          std::string path = pending_open_path_;
          pending_open_path_.clear();
          if (path.empty()) {
            result->Success();
          } else {
            result->Success(flutter::EncodableValue(path));
          }
          return;
        }
        if (method == "hide") {
          LogExit("tray-hide-method");
          ShowWindow(GetHandle(), SW_HIDE);
          result->Success();
          return;
        }
        if (method == "quit") {
          LogExit("tray-quit-method");
          SetQuitOnClose(true);
          Destroy();
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  // Dart ⇄ 原生：系统「打开方式」面板（和资源管理器右键「打开方式」同一个框）。
  //
  // 走 `SHOpenWithDialog` 而不是 `Process.start('rundll32', …)`：后者拉起的
  // 进程没有 owner 窗口，选择框会排在应用后面（甚至被 Windows 换成一句
  // 「请到设置里改默认应用」的气泡）。这里把本窗口当 owner，框就压在应用上。
  shell_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "mediary/shell",
          &flutter::StandardMethodCodec::GetInstance());
  shell_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "openWith") {
          result->NotImplemented();
          return;
        }
        const auto* path = std::get_if<std::string>(call.arguments());
        if (path == nullptr || path->empty()) {
          result->Error("bad-args", "openWith needs a file path");
          return;
        }
        const std::wstring wide = Utf16FromUtf8(*path);
        if (wide.empty()) {
          result->Error("bad-args", "path is not valid UTF-8");
          return;
        }
        OPENASINFO info = {};
        info.pcszFile = wide.c_str();
        info.pcszClass = nullptr;
        // 和资源管理器右键「打开方式」一致：带「始终使用这个应用」那个勾，选完
        // 就把文件交给选中的应用。取消（ERROR_CANCELLED）不算失败——那只是
        // 用户关掉了面板，不该弹一句「打开方式失败」。
        info.oaifInFlags = OAIF_ALLOW_REGISTRATION | OAIF_EXEC;
        const HRESULT hr = SHOpenWithDialog(GetHandle(), &info);
        const bool ok = SUCCEEDED(hr) || hr == HRESULT_FROM_WIN32(ERROR_CANCELLED);
        result->Success(flutter::EncodableValue(ok));
      });

  CreateTrayIcon();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // 自动化姿态（门禁/压测）：窗口要参与合成才出帧，但整窗挪出可见区域，
    // 屏幕上不出现、也不抢前台。
    if (AutomationNoActivate()) {
      ShowNoActivate();
      return;
    }
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  LogExit("on-destroy");
  RemoveTrayIcon();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  Win32Window::OnDestroy();
}

void FlutterWindow::ForwardOpenPath(const std::wstring& path) {
  if (path.empty()) {
    return;
  }
  const std::string utf8 = Utf8FromUtf16(path.c_str());
  if (utf8.empty()) {
    return;
  }
  // Dart 那边「能收」的证据只有一次 `takePendingPath`（它在挂好方法处理器之后
  // 才发这条）。在那之前到的路径必须先存着，否则这次「打开方式」就丢了。
  if (tray_channel_ != nullptr && dart_ready_) {
    tray_channel_->InvokeMethod(
        "openPath", std::make_unique<flutter::EncodableValue>(utf8));
    return;
  }
  pending_open_path_ = utf8;
}

void FlutterWindow::CreateTrayIcon() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  NOTIFYICONDATA data{};
  data.cbSize = sizeof(NOTIFYICONDATA);
  data.hWnd = hwnd;
  data.uID = kTrayIconId;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  if (data.hIcon == nullptr) {
    data.hIcon = LoadIcon(nullptr, IDI_APPLICATION);
  }
  std::wstring tip = L"Mediary · 本地媒体库";
  if (index_paused_) {
    tip += L"（索引已暂停）";
  }
  wcsncpy_s(data.szTip, tip.c_str(), _TRUNCATE);
  // 同一个 uID 重复 NIM_ADD 会失败，先删再加，保证文案（暂停/恢复）能刷新。
  if (tray_added_) {
    Shell_NotifyIcon(NIM_DELETE, &data);
  }
  tray_added_ = Shell_NotifyIcon(NIM_ADD, &data) != FALSE;
  if (tray_added_) {
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIcon(NIM_SETVERSION, &data);
  }
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_added_) {
    return;
  }
  NOTIFYICONDATA data{};
  data.cbSize = sizeof(NOTIFYICONDATA);
  data.hWnd = GetHandle();
  data.uID = kTrayIconId;
  Shell_NotifyIcon(NIM_DELETE, &data);
  tray_added_ = false;
}

void FlutterWindow::ShowBalloonOnce() {
  if (balloon_shown_ || !tray_added_) {
    return;
  }
  balloon_shown_ = true;
  NOTIFYICONDATA data{};
  data.cbSize = sizeof(NOTIFYICONDATA);
  data.hWnd = GetHandle();
  data.uID = kTrayIconId;
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_INFO;
  wcsncpy_s(data.szInfoTitle, L"Mediary 还在后台运行", _TRUNCATE);
  wcsncpy_s(data.szInfo,
            L"关窗只是收进托盘。点托盘图标可以打开，右键菜单里才有「退出」。",
            _TRUNCATE);
  Shell_NotifyIcon(NIM_MODIFY, &data);
}

void FlutterWindow::BringToFront() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  POINT cursor;
  GetCursorPos(&cursor);
  HMENU menu = CreatePopupMenu();
  AppendMenu(menu, MF_STRING, kMenuItemShow, L"打开 Mediary");
  AppendMenu(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenu(menu, MF_STRING, kMenuItemPause,
             index_paused_ ? L"恢复索引" : L"暂停索引");
  AppendMenu(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenu(menu, MF_STRING, kMenuItemQuit, L"退出");
  SetForegroundWindow(hwnd);
  UINT command = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, cursor.x,
      cursor.y, 0, hwnd, nullptr);
  DestroyMenu(menu);
  switch (command) {
    case kMenuItemShow:
      BringToFront();
      break;
    case kMenuItemPause:
      index_paused_ = !index_paused_;
      CreateTrayIcon();
      if (tray_channel_) {
        tray_channel_->InvokeMethod(
            index_paused_ ? "pauseIndex" : "resumeIndex",
            std::make_unique<flutter::EncodableValue>(index_paused_));
      }
      break;
    case kMenuItemQuit:
      SetQuitOnClose(true);
      Destroy();
      break;
    default:
      break;
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    // 关窗 ≠ 退出：收进托盘，并在第一次时给一次气泡说明。
    case WM_CLOSE:
      LogExit("wm-close");
      ShowBalloonOnce();
      ShowWindow(hwnd, SW_HIDE);
      return 0;
    case kTrayCallbackMessage:
      // 2026-12-19 用户定稿：左键和右键**完全一致**，都弹同一个菜单；
      // 只有菜单里的「打开 Mediary」才显示窗口。以前左键直接 BringToFront()
      // （SW_RESTORE + SetForegroundWindow），那是托盘图标最容易被误触的
      // 一个动作，一碰就把窗口连同前台一起顶上来，所以取消这条捷径。
      switch (LOWORD(lparam)) {
        case WM_LBUTTONUP:
        case WM_LBUTTONDBLCLK:
        case WM_RBUTTONUP:
        case WM_CONTEXTMENU:
          ShowTrayMenu();
          return 0;
        default:
          break;
      }
      break;
    case WM_ENDSESSION:
      LogExit("wm-endsession");
      SetQuitOnClose(true);
      break;
    case WM_COPYDATA: {
      // 第二实例带着文件来了（见 main.cpp）。路径只在这条消息处理期间有效，
      // 必须当场拷走。
      auto* data = reinterpret_cast<COPYDATASTRUCT*>(lparam);
      if (data == nullptr || data->dwData != kOpenPathCopyData ||
          data->lpData == nullptr || data->cbData < sizeof(wchar_t)) {
        return 0;
      }
      std::wstring path(static_cast<const wchar_t*>(data->lpData),
                        data->cbData / sizeof(wchar_t));
      while (!path.empty() && path.back() == L'\0') {
        path.pop_back();
      }
      ForwardOpenPath(path);
      // 用户是在资源管理器里双击的，期待看到窗口；自动化姿态下不抢前台。
      if (!AutomationNoActivate()) {
        BringToFront();
      }
      return TRUE;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
