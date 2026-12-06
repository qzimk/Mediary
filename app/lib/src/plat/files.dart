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