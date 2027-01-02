// MED-IARY CONTRACT
// 职责：文件边界：挑目录 / 读字节 / objectURL / raw deflate。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 文件边界：挑目录 / 读字节 / objectURL / raw deflate。
///
/// Web 走 `webkitdirectory` + `FileReader` + `DecompressionStream`；
/// 桌面走 `dart:io` 的目录枚举和 `ZLibDecoder(raw: true)`。
///
/// 这个 barrel 只做导出，不放签名——顶层的无体声明在 Dart 里不合法，
/// 而两份实现必须是同一套符号，所以签名与文档都写在两边各自的实现文件里。
library;

export 'types.dart';
export 'files_io.dart' if (dart.library.js_interop) 'files_web.dart';