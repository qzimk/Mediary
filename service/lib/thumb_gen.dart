// MED-IARY CONTRACT
// 职责：缩略图生成。
// 边界：只做图片解码缩放；缓存策略留在调用方。
// 红线：坏文件返回空，不抛到扫描主线。
// 回归：dart analyze；dart test。
// END CONTRACT

import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// 服务端缩略图生成：读原图、烘焙 EXIF 方向、缩到目标宽、JPEG 编码。
///
/// 在 isolate 里跑（调用方负责），纯 Dart 解码比应用端 Skia 慢，所以
/// 这条路是「应用直读不到文件」时的兜底与多端共享缓存，不是桌面
/// 单机首选。image 包解不了的位图（qoi/hdr/pcx/xbm/jp2/dds 等）
/// 借本机 ffmpeg 解一帧（与波形/取帧同口径，不内置解码器）；
/// 都解不出/文件过大返回 null，调用方回 204，应用落回退图标。
Uint8List? makeThumbSync(String path, int targetWidth) {
  try {
    final file = File(path);
    final size = file.lengthSync();
    // 超大原图不进纯 Dart 解码：内存与耗时都不可控，退回应用端。
    if (size <= 0 || size > 64 * 1024 * 1024) return null;
    final bytes = file.readAsBytesSync();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return _ffmpegThumb(path, targetWidth);
    final oriented = img.bakeOrientation(decoded);
    final resized = oriented.width > targetWidth
        ? img.copyResize(oriented, width: targetWidth)
        : oriented;
    return img.encodeJpg(resized, quality: 85);
  } catch (_) {
    return null;
  }
}

/// ffmpeg 兜底：解一帧缩到目标宽出 JPEG。同步跑在调用方 isolate
/// 里、并发由 /api/thumb 的闸门限流；没装 ffmpeg 返回 null。
Uint8List? _ffmpegThumb(String path, int targetWidth) {
  for (final exe in [
    'ffmpeg',
    if (Platform.isWindows) ...[
      r'C:\ffmpeg\bin\ffmpeg.exe',
      r'C:\Program Files\ffmpeg\bin\ffmpeg.exe',
    ],
    if (Platform.isMacOS) ...['/opt/homebrew/bin/ffmpeg', '/usr/local/bin/ffmpeg'],
    if (Platform.isLinux) '/usr/bin/ffmpeg',
  ]) {
    try {
      final r = Process.runSync(exe, [
        '-v', 'error', '-timelimit', '20', '-threads', '2', '-i', path,
        '-frames:v', '1',
        '-vf', 'scale=min($targetWidth\,iw):-2',
        '-f', 'image2pipe', '-vcodec', 'mjpeg', '-q:v', '4', '-',
      ], stdoutEncoding: null, stderrEncoding: null);
      final out = r.stdout;
      if (r.exitCode == 0 && out is List<int> && out.length > 64) {
        return Uint8List.fromList(out);
      }
    } catch (_) {
      // 没装/超时/解不了：试下一个位置，都不行回 null。
    }
  }
  return null;
}
