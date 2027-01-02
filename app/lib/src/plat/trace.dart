// MED-IARY CONTRACT
// 职责：指针事件取证：临时诊断用，不参与业务逻辑。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

// 指针事件取证：临时诊断用，不参与业务逻辑。
//
// 背景：这台机器上 Release 窗口点不动，需要知道「点击到底有没有进到 Dart 层」。
// 如果日志里没有任何 pointerDown，说明输入在操作系统那侧就被别的窗口吃掉了；
// 如果有 pointerDown 但界面没反应，就是手势/命中测试的问题。
//
// 关掉取证：把调用点的 kTracePointer 改成 false 即可，不用删文件。
export 'trace_io.dart' if (dart.library.js_interop) 'trace_web.dart';