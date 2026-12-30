library;

import 'dart:typed_data';

/// Shell 缓存命中结果：已编码字节（JPEG/PNG）与位图宽高。
class ShellThumb {
  ShellThumb(this.bytes, this.width, this.height);
  final Uint8List bytes;
  final int width;
  final int height;
}

/// Web 无系统缩略图缓存，恒未命中。
Future<ShellThumb?> shellCachedThumb(String path, int targetLongEdge) async =>
    null;
