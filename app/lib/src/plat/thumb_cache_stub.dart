// MED-IARY CONTRACT
// 职责：Web 侧：没有文件系统，磁盘缓存退化为空实现。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Web 侧：没有文件系统，磁盘缓存退化为空实现。
///
/// 读永远未命中、写是空操作，缩略图管线因此不用写 `kIsWeb` 分支。
library;

import 'thumb_cache.dart';

class ThumbCache {
  ThumbCache._();

  static final ThumbCache instance = ThumbCache._();

  Future<CachedThumb?> read(String key) async => null;

  Future<void> write(String key, CachedThumb data) async {}

  Future<void> maintain() async {}
}
