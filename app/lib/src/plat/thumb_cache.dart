// MED-IARY CONTRACT
// 职责：缩略图磁盘缓存：**内容寻址**的键 + 平台实现的分发。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 缩略图磁盘缓存：**内容寻址**的键 + 平台实现的分发。
///
/// 键是内容决定的，路径不是身份：同一个路径下的文件被替换（重新导出、改图、
/// 同名覆盖）必须失效；反过来同一个文件挪到别的目录、内容没变，就该命中。
/// 所以身份 = 「绝对路径 + 大小 + mtime + 缓存格式版本 + 目标尺寸/质量」一起
/// 哈希，路径只是输入之一。
///
/// 平台分发沿用 `plat/thumbs.dart` 的写法：桌面走 `thumb_cache_io.dart`，
/// Web 侧没有文件系统，落到 `thumb_cache_stub.dart` 的空实现（读永远未命中、
/// 写是空操作），缩略图管线不用分支。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

export 'thumb_cache_io.dart'
    if (dart.library.js_interop) 'thumb_cache_stub.dart';

/// 缓存**格式**版本：文件布局（magic/头/元数据/载荷）或缩略图生成参数
/// （解码宽度、JPEG 质量、编码器选择）变了就 +1。老文件因此自动变成未命中，
/// 不需要另外写迁移逻辑——按内容寻址的缓存正是靠这个常量换代的。
const int kThumbCacheFormat = 1;

/// 容量上限（字节）：1.5GB。
///
/// 载入 20 万条目的库、一屏几十张卡片，缩略图总量到几百 MB 很正常；预取又
/// 会把视口前后几屏提前落盘，命中率越高、滚动时越少冷解码。成品是几十 KB
/// 的 JPEG，1.5GB 大致是 2–3 万张，够覆盖多个常用目录。它不是媒体库副本：
/// 淘汰按最后访问时间走，不常用的目录会被压回 80%。
const int kThumbCacheMaxBytes = 1536 * 1024 * 1024;

/// 淘汰低水位：超出 [kThumbCacheMaxBytes] 后一路淘汰到 80%。
///
/// 不留成 100%：贴着上限淘汰会变成「每写一张就淘汰一次」，把整理成本摊到
/// 每一次写盘上。留出 20% 的余量，整理是一次性的一批活。
const double kThumbCacheLowWater = 0.8;

/// 一条缓存条目：已经编码好的缩略图字节 + 画卡片需要的几个数。
///
/// 存的是**成品**（JPEG/PNG 缩略图），不是原图：命中时可以直接交给
/// `Image.memory`，不必再解原图、不必再重编码。
class CachedThumb {
  const CachedThumb({
    required this.bytes,
    required this.aspect,
    this.color,
    this.width,
    this.height,
  });

  /// 缩略图字节（JPEG 或 PNG）。
  final Uint8List bytes;

  /// 高 / 宽。命中时直接用它排卡片，不必再解一次图来量。
  final double aspect;

  /// 主色 `#rrggbb`（缩略图生成时算出来的，属于分类输入的一部分）。
  final String? color;

  /// 原图（源文件）的像素宽高，用于卡片上显示尺寸/信息。
  final int? width;
  final int? height;
}

/// 计算内容寻址的缓存键，返回 64 位十六进制字符串（SHA-256）。
///
/// 拼接顺序固定、用 `\0` 分隔（避免「路径尾部拼接」产生歧义），依次是：
/// 1. 源文件绝对路径（Windows 上先统一成小写反斜杠，大小写不同不算两个文件）
/// 2. 文件大小（字节）
/// 3. mtime（毫秒）——改了内容但大小不变的场景靠它
/// 4. `v<kThumbCacheFormat>` 缓存格式版本
/// 5. `w<targetWidth>` 目标解码宽度
/// 6. `c<crop>` 裁切模式（0 = 等比缩放，不裁）
/// 7. 编码参数串（例如 `jpeg85` / `png` / `<kind>/<ext>`）
String thumbCacheKey({
  required String path,
  required int size,
  required int mtimeMs,
  required int targetWidth,
  int crop = 0,
  String params = 'jpeg85',
}) {
  final material = '${_normalizePath(path)}\u0000'
      '$size\u0000'
      '$mtimeMs\u0000'
      'v$kThumbCacheFormat\u0000'
      'w$targetWidth\u0000'
      'c$crop\u0000'
      '$params';
  return sha256.convert(utf8.encode(material)).toString();
}

/// 路径规范化：大小写不敏感（Windows）+ 分隔符统一，保证同一文件只有一把键。
String _normalizePath(String path) {
  var p = path.replaceAll('/', '\\');
  // 盘符统一大写、其余小写：`c:\Users` 与 `C:\users` 是同一个目录。
  p = p.toLowerCase();
  if (p.length >= 2 && p[1] == ':') {
    p = p[0].toUpperCase() + p.substring(1);
  }
  return p;
}
