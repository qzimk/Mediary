#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <cstdint>
#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

namespace {

// AXTree 孤儿更新的关源（2026-12-29，Flutter #182444 / #190357）：
// Tooltip / MenuAnchor / Slider 的浮层语义节点嫁接在锚点下，锚点在
// 滚动区悬停切换或被盖住时框架漏发移除更新，Windows 无障碍桥收到
// 指向已消失节点的更新后报 `Failed to update ui::AXTree, error: N
// will not be in the tree and is not the new root`，且 pending 更新
// 不清、语义树整棵冻结到进程结束（热重载清不掉，同一编号反复报）。
// Dart 侧排除 Tooltip 文字、入场不从 opacity 0 起只能减少触发，
// MenuAnchor/Slider 的 OverlayPortal 子节点仍在，治不干净。
// 上游修好前关源。第一版只在 FLUTTERVIEW 子窗口拦
// OBJID_CLIENT / UiaRootObjectId 两个对象号，重启后仍报新编号
// （2887），说明语义启用还有别的入口：顶层窗口的 WM_GETOBJECT、
// 其它对象号、或子类化装上之前已被无障碍客户端问过。现在三处
// 一起关：子窗口拦全部 WM_GETOBJECT（不挑对象号）、顶层窗口在
// MessageHandler 里先拦、子类化在控制器建好后第一时间装上
// （插件注册和挂子窗口之前）。Dart 侧另有 Windows 整树
// ExcludeSemantics 兜底（a11y_guard.dart），与触发入口无关。
// 代价：Windows 读屏暂时拿不到界面树；上游修复合入后删掉这
// 些拦截即可恢复。输入法等不走这条消息。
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

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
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
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
