#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>
#include <windows.h>
#include <windowsx.h>

#include <cstdint>
#include <cstdio>

#include <optional>
#include <string>
#include <variant>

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

// AXTree 孤儿更新的关源（2026-12-29，Flutter #182444 / #190357）：
// Tooltip / MenuAnchor / Slider 的浮层语义节点嫁接在锚点下，框架漏发
// 移除更新后 Windows 无障碍桥报 `Failed to update ui::AXTree` 且语义树
// 冻结到进程结束（热重载清不掉）。上游修好前关源。第一版只在
// FLUTTERVIEW 子窗口拦 OBJID_CLIENT / UiaRootObjectId 两个对象号，
// 重启后仍报新编号（2887），说明语义启用还有别的入口：顶层窗口的
// WM_GETOBJECT、其它对象号、或子类化装上之前已被无障碍客户端问过。
// 现在三处一起关：子窗口拦全部 WM_GETOBJECT（不挑对象号）、顶层
// 窗口在 MessageHandler 里先拦、子类化在控制器建好后第一时间装上
// （插件注册和挂子窗口之前）。Dart 侧另有 Windows 整树
// ExcludeSemantics 兜底（a11y_guard.dart），与触发入口无关。
// 代价：Windows 读屏暂时拿不到界面树；上游修复合入后删掉这些
// 拦截即可恢复。输入法等不走这条消息。
WNDPROC g_original_view_proc = nullptr;

LRESULT CALLBACK ViewProc(HWND hwnd, UINT message, WPARAM wparam,
                          LPARAM lparam) {
  if (message == WM_GETOBJECT) {
    return 0;
  }
  return CallWindowProc(g_original_view_proc, hwnd, message, wparam, lparam);
}

#include "title_menu.inc"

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
  // 子类化第一时间装上：插件注册、挂子窗口之前，不给无障碍
  // 客户端抢先问到 WM_GETOBJECT 的窗口期。
  HWND view_hwnd = flutter_controller_->view()->GetNativeWindow();
  g_original_view_proc = reinterpret_cast<WNDPROC>(SetWindowLongPtr(
      view_hwnd, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(ViewProc)));
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(view_hwnd);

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

  // Dart ⇄ 原生：标题栏原生菜单（跨出窗口，见 ShowTitleMenu）。
  title_menu_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "mediary/title_menu",
          &flutter::StandardMethodCodec::GetInstance());
  title_menu_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "windowAction") {
          // 最小化/最大化直调（2027-01-01 维修）：window_manager 走
          // PostMessage(WM_SYSCOMMAND)，被吞时无感知。这里先补齐
          // WS_MINIMIZEBOX/WS_MAXIMIZEBOX/WS_SYSMENU 样式位（hidden
          // 标题栏下样式位若被清，SC_MINIMIZE/SC_MAXIMIZE 会被系统
          // 直接忽略），再 ShowWindow 直调并回动作后状态给 Dart 记日志。
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          std::string action;
          if (args != nullptr) {
            auto it = args->find(flutter::EncodableValue("action"));
            if (it != args->end()) {
              if (const auto* v = std::get_if<std::string>(&it->second)) {
                action = *v;
              }
            }
          }
          HWND hwnd = GetHandle();
          LONG_PTR style = GetWindowLongPtr(hwnd, GWL_STYLE);
          const LONG_PTR need =
              WS_MINIMIZEBOX | WS_MAXIMIZEBOX | WS_SYSMENU;
          if ((style & need) != need) {
            SetWindowLongPtr(hwnd, GWL_STYLE, style | need);
            SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                         SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                             SWP_FRAMECHANGED);
          }
          if (action == "minimize") {
            ShowWindow(hwnd, SW_MINIMIZE);
          } else if (action == "toggleMaximize") {
            ShowWindow(hwnd, IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
          } else {
            result->Error("bad-action", "unknown window action");
            return;
          }
          const char* state = IsIconic(hwnd)    ? "minimized"
                              : IsZoomed(hwnd)  ? "maximized"
                                                : "normal";
          OutputDebugStringA("mediary titlebar windowAction done\n");
          result->Success(flutter::EncodableValue(std::string(state)));
          return;
        }
        if (call.method_name() != "show") {
          result->NotImplemented();
          return;
        }
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (args == nullptr) {
          result->Error("bad-args", "show needs a map");
          return;
        }
        auto num = [args](const char* key) -> double {
          auto it = args->find(flutter::EncodableValue(key));
          if (it == args->end()) return 0;
          if (const auto* d = std::get_if<double>(&it->second)) return *d;
          if (const auto* i = std::get_if<int64_t>(&it->second))
            return static_cast<double>(*i);
          if (const auto* i = std::get_if<int32_t>(&it->second))
            return static_cast<double>(*i);
          return 0;
        };
        auto color = [&num](const char* key, COLORREF& out) {
          const double v = num(key);
          if (v != 0) out = ColorFromArgb(static_cast<int64_t>(v));
        };
        color("bg", g_title_menu.bg);
        color("hover", g_title_menu.hover);
        color("chip", g_title_menu.chip);
        color("dangerChip", g_title_menu.danger_chip);
        color("text", g_title_menu.text);
        color("hint", g_title_menu.hint);
        color("danger", g_title_menu.danger);
        color("line", g_title_menu.line);
        color("icon", g_title_menu.icon);
        bool maximized = false;
        auto it = args->find(flutter::EncodableValue("maximized"));
        if (it != args->end()) {
          if (const auto* b = std::get_if<bool>(&it->second)) maximized = *b;
        }
        int pinned_mask = static_cast<int>(num("pinnedMask"));
        const std::string action = ShowTitleMenu(
            GetHandle(), static_cast<int>(num("x") + (num("x") >= 0 ? 0.5 : -0.5)),
            static_cast<int>(num("y") + (num("y") >= 0 ? 0.5 : -0.5)),
            maximized, pinned_mask);
        if (action.empty()) {
          result->Success();
        } else {
          result->Success(flutter::EncodableValue(action));
        }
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
  // 顶层窗口的无障碍根对象请求也关源（见 ViewProc 注释）：
  // 无障碍客户端先问顶层窗口，只拦子窗口关不干净。
  if (message == WM_GETOBJECT) {
    return 0;
  }
  if (message == WM_MEASUREITEM) {
    if (MeasureTitleMenuItem(reinterpret_cast<MEASUREITEMSTRUCT*>(lparam))) {
      return TRUE;
    }
  }
  if (message == WM_DRAWITEM) {
    if (DrawTitleMenuItem(reinterpret_cast<DRAWITEMSTRUCT*>(lparam))) {
      return TRUE;
    }
  }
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
