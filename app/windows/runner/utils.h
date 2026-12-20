#ifndef RUNNER_UTILS_H_
#define RUNNER_UTILS_H_

#include <string>
#include <vector>

// Creates a console for the process, and redirects stdout and stderr to
// it for both the runner and the Flutter library.
void CreateAndAttachConsole();

// Takes a null-terminated wchar_t* encoded in UTF-16 and returns a std::string
// encoded in UTF-8. Returns an empty std::string on failure.
std::string Utf8FromUtf16(const wchar_t* utf16_string);

// Gets the command line arguments passed in as a std::vector<std::string>,
// encoded in UTF-8. Returns an empty std::vector<std::string> on failure.
std::vector<std::string> GetCommandLineArguments();

// 自动化姿态：门禁/压测拉起实例时置 `MEDIARY_NOACTIVATE=1`。
//
// 一旦为真，窗口照常被系统合成（出帧泵依赖它），但**不打扰用户**：整窗挪到
// 虚拟桌面之外（见 Win32Window::ShowNoActivate），并带 WS_EX_NOACTIVATE 创建，
// 永远不成为前台；单实例锁那条「把已有窗口叫到前台」也一并跳过。用户双击
// 启动时不设这个变量，窗口位置、激活、托盘行为与过去完全一致。
bool AutomationNoActivate();

// 退出取证：把「谁先动手」追加进 exe 同目录的 `_exit.log`（一行 `<pid> <time> <who>`）。
// 只记不拦，用于定位「进程 21–29s 静默消失、无 dump、读不到退出码」。
void LogExit(const char* who);

#endif  // RUNNER_UTILS_H_
