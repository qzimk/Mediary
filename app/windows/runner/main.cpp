#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // 单实例锁：两个实例会开两条索引链路抢同一个索引服务，还会各挂一个托盘
  // 图标。第二个实例直接把已有窗口叫到前台，然后自己退出。
  //
  // `Local\` 前缀：只在当前登录会话里唯一，不需要管理员，也不会因为换用户
  // 登录而互相挡。句柄故意不关——它活到进程结束，锁也活到进程结束。
  HANDLE instance_mutex =
      ::CreateMutexW(nullptr, TRUE, L"Local\\Mediary.Desktop.SingleInstance");
  if (instance_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    // 退出取证：第二实例在这里退让，一行写进 `_exit.log`。
    LogExit("second-instance");
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr);
    // 自动化拉起时连这条也跳过：它会 SW_RESTORE + 抢前台，而门禁里的第二次
    // 拉起只是脚本失误，不该把用户的前台窗口顶掉。
    if (existing != nullptr && !AutomationNoActivate()) {
      ::ShowWindow(existing, SW_RESTORE);
      ::SetForegroundWindow(existing);
    }
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"mediary", origin, size)) {
    return EXIT_FAILURE;
  }
  // 常驻：关窗只隐藏（WM_CLOSE 在 FlutterWindow 里被拦下），真正退出由
  // 托盘菜单的「退出」把这一位置回 true 再 Destroy。
  window.SetQuitOnClose(false);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
