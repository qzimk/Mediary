// 指针事件取证：临时诊断用，不参与业务逻辑。
//
// 背景：这台机器上 Release 窗口点不动，需要知道「点击到底有没有进到 Dart 层」。
// 如果日志里没有任何 pointerDown，说明输入在操作系统那侧就被别的窗口吃掉了；
// 如果有 pointerDown 但界面没反应，就是手势/命中测试的问题。
//
// 关掉取证：把调用点的 kTracePointer 改成 false 即可，不用删文件。
export 'trace_io.dart' if (dart.library.js_interop) 'trace_web.dart';