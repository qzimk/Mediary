// MED-IARY CONTRACT
// 职责：DOM 边界：本地键值存储、剪贴板、嵌入式视图（图片/视频/PDF/HTML）、
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// DOM 边界：本地键值存储、剪贴板、嵌入式视图（图片/视频/PDF/HTML）、
/// 音频句柄、以及"用系统默认程序打开"。
///
/// 这是桌面端与浏览器差异最大的一层。每个函数在桌面侧都有一条明确的
/// 降级路线：返回 null 表示"这个平台没有内嵌视图"，调用方据此改画原生
/// 部件或给出提示，而不是崩掉或者转圈。
library;

export 'types.dart';
export 'dom_io.dart' if (dart.library.js_interop) 'dom_web.dart';