#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <string>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // 命令行参数先取出来：单实例判断里要用它转交「要打开的文件」。
  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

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
    // 第二实例是带着文件来的（用户在资源管理器里双击了另一个文件）：把路径
    // 交给已经开着的那个实例，让它直接落到这个文件的预览。不交的话，用户看到
    // 的只是窗口被叫到前台、内容还是原来那张，等于「打开方式」没生效。
    const std::string open_path = FirstFileArgument(command_line_arguments);
    if (existing != nullptr && !open_path.empty()) {
      std::wstring wide = Utf16FromUtf8(open_path);
      if (!wide.empty()) {
        COPYDATASTRUCT data{};
        data.dwData = static_cast<ULONG_PTR>(kOpenPathCopyData);
        // 末尾的 0 一起带上，接收侧按字符数截断后再去尾。
        data.cbData =
            static_cast<DWORD>((wide.size() + 1) * sizeof(wchar_t));
        data.lpData = wide.data();
        ::SendMessageW(existing, WM_COPYDATA, 0,
                       reinterpret_cast<LPARAM>(&data));
      }
    }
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
