#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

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

  // 第二实例把「要打开的文件」递过来（WM_COPYDATA）。通道就绪就直接推给
  // Dart，否则先存着等 Dart 来取（`takePendingPath`）。
  void ForwardOpenPath(const std::wstring& path);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Dart ⇄ 原生：mediary/tray（暂停索引 / 恢复 / 隐藏 / 退出 / 打开文件）。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> tray_channel_;

  // Dart ⇄ 原生：mediary/shell（系统「打开方式」面板）。
  //
  // 这件事必须在本进程、按本窗口当 owner 做：从 Dart 另外起 rundll32 拉起来
  // 的那个选择框没有 owner，Windows 会把它排在应用后面，用户看到的就是
  // 「点了没反应」，或者只弹一个「请到设置里改默认应用」的气泡。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> shell_channel_;

  // Dart ⇄ 原生：mediary/title_menu（标题栏原生菜单，跨出窗口）。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      title_menu_channel_;

  bool tray_added_ = false;
  bool balloon_shown_ = false;
  bool index_paused_ = false;

  // 还没交给 Dart 的那个文件路径（UTF-8）。空串表示没有。
  std::string pending_open_path_;

  // Dart 已经挂好方法处理器（它发过一次 `takePendingPath`）。
  bool dart_ready_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
