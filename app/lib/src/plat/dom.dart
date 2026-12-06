/// DOM 边界：本地键值存储、剪贴板、嵌入式视图（图片/视频/PDF/HTML）、
/// 音频句柄、以及"用系统默认程序打开"。
///
/// 这是桌面端与浏览器差异最大的一层。每个函数在桌面侧都有一条明确的
/// 降级路线：返回 null 表示"这个平台没有内嵌视图"，调用方据此改画原生
/// 部件或给出提示，而不是崩掉或者转圈。
library;

export 'types.dart';
export 'dom_io.dart' if (dart.library.js_interop) 'dom_web.dart';