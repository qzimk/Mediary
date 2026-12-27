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
