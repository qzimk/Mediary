// MED-IARY CONTRACT
// 职责：性能打点边界：单调时钟 + 把记录推给页面上的接收函数。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 性能打点边界：单调时钟 + 把记录推给页面上的接收函数。
///
/// 桌面端没有 `window.__mediaryPerfPush` 这种东西，打点退化成"什么都不做"，
/// 但计时本身仍然可用（`Stopwatch`），所以 `?perf=1` 之外的行为完全一致。
library;

export 'probe_io.dart' if (dart.library.js_interop) 'probe_web.dart';