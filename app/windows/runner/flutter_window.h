#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // 托盘。关窗只是收进托盘，真正退出走托盘菜单的「退出」。
  void CreateTrayIcon();
  void RemoveTrayIcon();
  void ShowTrayMenu();
  void ShowBalloonOnce();
  void BringToFront();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Dart ⇄ 原生：mediary/tray（暂停索引 / 恢复 / 隐藏 / 退出）。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> tray_channel_;

  bool tray_added_ = false;
  bool balloon_shown_ = false;
  bool index_paused_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
