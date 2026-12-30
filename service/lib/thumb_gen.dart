import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// 服务端缩略图生成：读原图、烘焙 EXIF 方向、缩到目标宽、JPEG 编码。
///
/// 在 isolate 里跑（调用方负责），纯 Dart 解码比应用端 Skia 慢，所以
/// 这条路是「应用直读不到文件」时的兜底与多端共享缓存，不是桌面
/// 单机首选。解不出/文件过大返回 null，调用方回 204。
Uint8List? makeThumbSync(String path, int targetWidth) {
  try {
    final file = File(path);
    final size = file.lengthSync();
    // 超大原图不进纯 Dart 解码：内存与耗时都不可控，退回应用端。
    if (size <= 0 || size > 64 * 1024 * 1024) return null;
    final bytes = file.readAsBytesSync();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    final oriented = img.bakeOrientation(decoded);
    final resized = oriented.width > targetWidth
        ? img.copyResize(oriented, width: targetWidth)
        : oriented;
    return img.encodeJpg(resized, quality: 85);
  } catch (_) {
    return null;
  }
}
