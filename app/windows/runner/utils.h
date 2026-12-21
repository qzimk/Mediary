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

// 反向：UTF-8 → UTF-16。用于把命令行里的路径塞进 WM_COPYDATA。
std::wstring Utf16FromUtf8(const std::string& utf8_string);

// 命令行里第一个「不像开关」的参数（不以 '-' 开头）。系统「打开方式」只会
// 传一个文件路径，其余参数是 `flutter run` 之类带进来的开关，跳过。
std::string FirstFileArgument(const std::vector<std::string>& args);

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

// 第二实例把「要打开的文件」转交给已有实例用的 WM_COPYDATA 标识。
// 取一个本程序独有的值，别的程序发来的 COPYDATA 不会被当成打开请求。
constexpr unsigned long long kOpenPathCopyData = 0x4D444F50ULL;  // 'MDOP'

#endif  // RUNNER_UTILS_H_
