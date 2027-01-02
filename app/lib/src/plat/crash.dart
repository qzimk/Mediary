// MED-IARY CONTRACT
// 职责：崩溃取证：把 Dart 侧异常和内存曲线落到盘上，应用再崩也能事后看。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

// 崩溃取证：把 Dart 侧异常和内存曲线落到盘上，应用再崩也能事后看。
//
// 闪退（进程直接没了）通常不留任何东西：没有红屏、没有控制台、事件查看器里
// 也只有一个 0xc0000005/0xc0000409。所以这里做两件事：
//   1. 拦截能被 Dart 看见的异常（帧构建、未捕获的异步错误）；
//   2. 每 20 秒写一行内存读数。进程被 OOM/引擎带走时，最后一行就是案发现场。
export 'crash_io.dart' if (dart.library.js_interop) 'crash_web.dart';