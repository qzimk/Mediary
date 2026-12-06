/// 性能打点边界：单调时钟 + 把记录推给页面上的接收函数。
///
/// 桌面端没有 `window.__mediaryPerfPush` 这种东西，打点退化成"什么都不做"，
/// 但计时本身仍然可用（`Stopwatch`），所以 `?perf=1` 之外的行为完全一致。
library;

export 'probe_io.dart' if (dart.library.js_interop) 'probe_web.dart';