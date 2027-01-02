// MED-IARY CONTRACT
// 职责：维护 exif.dart 已声明的公开接口及其现有单一职责。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:typed_data';

/// 读 JPEG 的 EXIF 方向（tag 0x0112），返回 1–8，读不到返回 1。
///
/// 为什么必须自己读：Flutter 的解码链（Skia `SkCodec`）**不应用** EXIF 方向。
/// 手机竖着拍的照片方向是 6，直接解出来是横躺的；以前预览里那些「歪掉的照片」
/// 就是这个原因，缩略图那边同理。把方向读出来、在解码后一次性烘进像素，
/// 后面所有尺寸/缩放逻辑都回到正常坐标系。
///
/// 只扫 APP1 段，不做完整的 EXIF 解析——方向字段永远在 IFD0 的第一个块里，
/// 没必要为一个字节去解析缩略图、GPS、MakerNote。
int jpegOrientation(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return 1; // 不是 JPEG
  var i = 2;
  while (i + 4 <= b.length) {
    if (b[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = b[i + 1];
    if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (marker == 0xDA || marker == 0xD9) break; // 进入图像数据了，不再有 APP 段
    if (i + 4 > b.length) break;
    final len = (b[i + 2] << 8) | b[i + 3];
    if (len < 2) break;
    if (marker == 0xE1) {
      final o = _tiffOrientation(b, i + 4, len - 2);
      if (o != null) return o;
    }
    i += 2 + len;
  }
  return 1;
}

/// 在 APP1 负载里定位 TIFF 头，返回方向值。
int? _tiffOrientation(Uint8List b, int start, int len) {
  const sig = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00]; // "Exif\0\0"
  if (len < 14) return null;
  for (var k = 0; k < 6; k++) {
    if (b[start + k] != sig[k]) return null;
  }
  final t = start + 6; // TIFF header
  final int endian;
  if (b[t] == 0x49 && b[t + 1] == 0x49) {
    endian = 0; // little
  } else if (b[t] == 0x4D && b[t + 1] == 0x4D) {
    endian = 1; // big
  } else {
    return null;
  }
  int u16(int p) => endian == 0 ? b[p] | (b[p + 1] << 8) : (b[p] << 8) | b[p + 1];
  int u32(int p) => endian == 0
      ? b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24)
      : (b[p] << 24) | (b[p + 1] << 16) | (b[p + 2] << 8) | b[p + 3];

  final ifd = t + u32(t + 4);
  if (ifd + 2 > b.length) return null;
  final count = u16(ifd);
  for (var e = 0; e < count; e++) {
    final p = ifd + 2 + e * 12;
    if (p + 12 > b.length) return null;
    if (u16(p) == 0x0112) {
      final v = u16(p + 8);
      return (v >= 1 && v <= 8) ? v : null;
    }
  }
  return null;
}

/// 提取 JPEG EXIF 内嵌缩略图（IFD1 的 JPEGInterchangeFormat），没有返回 null。
///
/// 手机/相机照片常在 APP1 里带一张现成小图（160–320px）。缩略图冷解码
/// 先读文件前缀拿到它，就能跳过整文件读取与原图解码。只认结构完整、
/// 边界落在 APP1 段内的缩略图，任何对不上都返回 null 走正常冷解码。
Uint8List? jpegEmbeddedThumb(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  var i = 2;
  while (i + 4 <= b.length) {
    if (b[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = b[i + 1];
    if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (marker == 0xDA || marker == 0xD9) break;
    final len = (b[i + 2] << 8) | b[i + 3];
    if (len < 2 || i + 2 + len > b.length) break;
    if (marker == 0xE1) {
      final thumb = _tiffThumb(b, i + 4, len - 2);
      if (thumb != null) return thumb;
    }
    i += 2 + len;
  }
  return null;
}

Uint8List? _tiffThumb(Uint8List b, int start, int len) {
  const sig = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00]; // "Exif\0\0"
  if (len < 14) return null;
  for (var k = 0; k < 6; k++) {
    if (b[start + k] != sig[k]) return null;
  }
  final t = start + 6;
  final segEnd = start + len;
  final int endian;
  if (b[t] == 0x49 && b[t + 1] == 0x49) {
    endian = 0;
  } else if (b[t] == 0x4D && b[t + 1] == 0x4D) {
    endian = 1;
  } else {
    return null;
  }
  int u16(int p) => endian == 0 ? b[p] | (b[p + 1] << 8) : (b[p] << 8) | b[p + 1];
  int u32(int p) => endian == 0
      ? b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24)
      : (b[p] << 24) | (b[p + 1] << 16) | (b[p + 2] << 8) | b[p + 3];

  // IFD0 之后是 IFD1（缩略图目录）；没有下一级就没有内嵌缩略图。
  final ifd0 = t + u32(t + 4);
  if (ifd0 + 2 > segEnd) return null;
  final count0 = u16(ifd0);
  final nextAt = ifd0 + 2 + count0 * 12;
  if (nextAt + 4 > segEnd) return null;
  final ifd1Off = u32(nextAt);
  if (ifd1Off == 0) return null;
  final ifd1 = t + ifd1Off;
  if (ifd1 + 2 > segEnd) return null;
  final count1 = u16(ifd1);
  int? thumbOff;
  int? thumbLen;
  for (var e = 0; e < count1; e++) {
    final p = ifd1 + 2 + e * 12;
    if (p + 12 > segEnd) return null;
    final tag = u16(p);
    if (tag == 0x0201) thumbOff = u32(p + 8);
    if (tag == 0x0202) thumbLen = u32(p + 8);
  }
  if (thumbOff == null || thumbLen == null || thumbLen <= 0) return null;
  final from = t + thumbOff;
  final to = from + thumbLen;
  if (from < t || to > segEnd) return null;
  // 必须是完整 JPEG：SOI 开头、EOI 结尾。
  if (b[from] != 0xFF || b[from + 1] != 0xD8) return null;
  if (b[to - 2] != 0xFF || b[to - 1] != 0xD9) return null;
  return Uint8List.sublistView(b, from, to);
}