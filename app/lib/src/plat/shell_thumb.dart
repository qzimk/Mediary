/// Windows Shell 系统缩略图缓存（thumbcache）只读查询。
///
/// Explorer/Photos/文件对话框浏览过的文件夹，系统已经攒了分档缩略图；
/// 这里只查缓存、未命中立即返回 null 走自有管线，绝不触发系统提取
/// （提取是串行慢活，见 docs/设计系统.md 缩略图压测条）。
library;

export 'shell_thumb_io.dart'
    if (dart.library.js_interop) 'shell_thumb_web.dart';
