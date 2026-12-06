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