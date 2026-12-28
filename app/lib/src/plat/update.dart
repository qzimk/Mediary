/// 软件更新的平台边界：下载安装包到临时目录、重启应用应用更新。
library;

export 'update_io.dart' if (dart.library.js_interop) 'update_web.dart';
