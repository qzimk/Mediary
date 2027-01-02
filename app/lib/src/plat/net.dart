// MED-IARY CONTRACT
// 职责：网络边界：只需要 GET/POST 一段文本或一段字节，外加一个 Range 头。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 网络边界：只需要 GET/POST 一段文本或一段字节，外加一个 Range 头。
///
/// 之所以不引 http 包：本机索引服务是 `127.0.0.1` 上的普通 HTTP 服务，
/// 浏览器侧本来就有 `fetch`，桌面侧 `HttpClient` 也够用，多一个依赖只是
/// 多一层要跟着 Flutter 升级的东西。
library;

export 'types.dart';
export 'net_io.dart' if (dart.library.js_interop) 'net_web.dart';