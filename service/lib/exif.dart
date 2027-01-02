// MED-IARY CONTRACT
// 职责：EXIF/TIFF 头解析。
// 边界：只读文件头元数据；不写源文件。
// 红线：解析失败降级为空，不抛到扫描主线。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · EXIF 最小读取（拍摄时间与相机）
//
// 2027-01-01 爬坡拆分第三块：自 bin/mediary_service.dart 机械搬移，
// 注释原样跟随、行为不变，无改名（ExifInfo / readExif 本就是公开名，
// 私有辅助全部随块搬移、块外无引用）。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'dart:convert';
import 'dart:io';

/* ------------------------------------------------------------------ */
/* EXIF（只读拍摄时间与相机，够时间轴用）                                */
/* ------------------------------------------------------------------ */

/// EXIF 的最小读取：JPEG / TIFF 的 APP1 段，只取三个 tag。
///
/// 为什么自己写而不是引包：服务端目前零第三方依赖（`pubspec.yaml` 只有 SDK），
/// 为了三个 ASCII 字段引一个图像库，会把「一份源码跨三平台编译」这件事变复杂。
/// 这里只做**读头部**的活，不解析像素，不碰 ICC/缩略图。
class ExifInfo {
  const ExifInfo(this.shotMs, this.camera);
  final int? shotMs;
  final String? camera;
}

/// 只读前 96KB：EXIF 在 APP1 里，永远紧跟在 SOI 之后；
/// 把 20MB 的原图整读进内存既慢又会把扫描的内存峰值拉高。
const int _exifHeadBytes = 96 * 1024;

Future<ExifInfo?> readExif(String path) async {
  RandomAccessFile? f;
  try {
    f = await File(path).open();
    final head = await f.read(_exifHeadBytes);
    if (head.length < 32) return null;
    final tiffStart = _findTiffStart(head);
    if (tiffStart < 0 || tiffStart + 8 > head.length) return null;
    final r = _TiffReader(head, tiffStart);
    if (!r.valid) return null;

    String? make;
    String? model;
    int? dateTimeMs;
    int? exifIfd;

    final ifd0 = r.ifdOffset();
    final entries0 = r.entries(ifd0);
    for (final e in entries0) {
      switch (e.tag) {
        case 0x010F: // Make
          make = r.ascii(e);
        case 0x0110: // Model
          model = r.ascii(e);
        case 0x0132: // DateTime（修改时间，仅作兜底）
          dateTimeMs ??= _parseExifDate(r.ascii(e));
        case 0x8769: // ExifIFD 指针
          exifIfd = r.intValue(e);
      }
    }
    if (exifIfd != null) {
      for (final e in r.entries(exifIfd)) {
        if (e.tag == 0x9003) {
          // DateTimeOriginal 才是"拍下来的那一刻"
          final t = _parseExifDate(r.ascii(e));
          if (t != null) dateTimeMs = t;
        }
      }
    }
    final cameraText = [make, model]
        .where((s) => s != null && s.trim().isNotEmpty)
        .join(' ')
        .trim();
    if (dateTimeMs == null && cameraText.isEmpty) return null;
    return ExifInfo(dateTimeMs, cameraText.isEmpty ? null : cameraText);
  } catch (_) {
    return null;
  } finally {
    try {
      await f?.close();
    } catch (_) {}
  }
}

/// JPEG 的 APP1 段内是 "Exif\0\0" + TIFF header；TIFF 文件则直接以 TIFF header 开头；
/// PNG 的 EXIF 在 `eXIf` 块里，块数据就是一整段 TIFF（没有 "Exif\0\0" 前缀）。
int _findTiffStart(List<int> b) {
  if (b.length > 4 && b[0] == 0xFF && b[1] == 0xD8) {
    var i = 2;
    while (i + 4 < b.length) {
      if (b[i] != 0xFF) return -1;
      final marker = b[i + 1];
      final len = (b[i + 2] << 8) | b[i + 3];
      if (marker == 0xE1) {
        // "Exif\0\0" 之后就是 TIFF header
        final s = i + 4 + 6;
        if (s + 8 <= b.length && b[i + 4] == 0x45 && b[i + 5] == 0x78) return s;
      }
      if (marker == 0xDA) return -1; // 到图像数据了，不可能再有 EXIF
      i += 2 + len;
    }
    return -1;
  }
  if (_isPng(b)) return _pngExifStart(b);
  if (b.length > 8 &&
      ((b[0] == 0x49 && b[1] == 0x49) || (b[0] == 0x4D && b[1] == 0x4D)))
    return 0;
  return -1;
}

bool _isPng(List<int> b) =>
    b.length > 8 &&
    b[0] == 0x89 &&
    b[1] == 0x50 &&
    b[2] == 0x4E &&
    b[3] == 0x47 &&
    b[4] == 0x0D &&
    b[5] == 0x0A &&
    b[6] == 0x1A &&
    b[7] == 0x0A;

/// 在 PNG 块链里找 `eXIf`，返回它块数据的起点。
///
/// 为什么要加这一段：v1 的元数据写入是覆盖 PNG 的，exiftool 把 EXIF 写进
/// `eXIf` 块。索引侧如果只认 JPEG 的 APP1，用户改完拍摄时间、时间轴不动，
/// 看起来就是「写了没生效」——那是最糟的一种失败。
int _pngExifStart(List<int> b) {
  var i = 8;
  while (i + 8 <= b.length) {
    final len = (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
    if (len < 0 || i + 8 + len > b.length) return -1;
    final isExif = b[i + 4] == 0x65 && // e
        b[i + 5] == 0x58 && // X
        b[i + 6] == 0x49 && // I
        b[i + 7] == 0x66; // f
    if (isExif) return len >= 8 ? i + 8 : -1;
    if (b[i + 4] == 0x49 &&
        b[i + 5] == 0x44 &&
        b[i + 6] == 0x41 &&
        b[i + 7] == 0x54) {
      return -1; // IDAT 之后不会再有 eXIf
    }
    i += 8 + len + 4; // 数据 + CRC
  }
  return -1;
}

class _IfdEntry {
  const _IfdEntry(this.tag, this.type, this.count, this.rawOffset);
  final int tag;
  final int type;
  final int count;
  final int rawOffset; // 值在文件里的偏移（已是绝对下标）
}

class _TiffReader {
  _TiffReader(this.b, this.base) {
    big = b[base] == 0x4D;
    final magic = _u16(base + 2);
    valid = magic == 42;
  }

  final List<int> b;
  final int base;
  late final bool big;
  bool valid = false;

  int _u16(int at) => big ? (b[at] << 8) | b[at + 1] : b[at] | (b[at + 1] << 8);

  int _u32(int at) => big
      ? (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3]
      : b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24);

  int ifdOffset() => _u32(base + 4);

  List<_IfdEntry> entries(int ifd) {
    final at = base + ifd;
    if (at + 2 > b.length) return const [];
    final n = _u16(at);
    final out = <_IfdEntry>[];
    for (var i = 0; i < n; i++) {
      final e = at + 2 + i * 12;
      if (e + 12 > b.length) break;
      final tag = _u16(e);
      final type = _u16(e + 2);
      final count = _u32(e + 4);
      final size = _typeSize(type) * count;
      // 值 ≤ 4 字节时内联在条目里，否则在 e+8 指向的位置
      final valueAt = size <= 4 ? e + 8 : base + _u32(e + 8);
      out.add(_IfdEntry(tag, type, count, valueAt));
    }
    return out;
  }

  int _typeSize(int type) => switch (type) {
        1 || 2 || 6 || 7 => 1, // BYTE / ASCII / SBYTE / UNDEFINED
        3 || 8 => 2, // SHORT / SSHORT
        4 || 9 || 11 => 4, // LONG / SLONG / FLOAT
        5 || 10 || 12 => 8, // RATIONAL / SRATIONAL / DOUBLE
        _ => 1,
      };

  int? intValue(_IfdEntry e) {
    if (e.rawOffset + 4 > b.length) return null;
    if (e.type == 3) return _u16(e.rawOffset);
    return _u32(e.rawOffset);
  }

  String? ascii(_IfdEntry e) {
    if (e.type != 2) return null;
    final end = (e.rawOffset + e.count).clamp(0, b.length);
    if (e.rawOffset >= end) return null;
    final bytes = b.sublist(e.rawOffset, end);
    final zero = bytes.indexOf(0);
    final cut = zero < 0 ? bytes : bytes.sublist(0, zero);
    if (cut.isEmpty) return null;
    // EXIF 里的 ASCII 按字节看是 ASCII/Latin-1；中文机型名极少见，直接按 UTF-8 容错解码。
    return utf8.decode(cut, allowMalformed: true).trim();
  }
}

/// "2023:07:14 18:22:05" → 毫秒时间戳（按本地时间理解，和 mtime 同口径）。
int? _parseExifDate(String? s) {
  if (s == null || s.length < 19) return null;
  final y = int.tryParse(s.substring(0, 4));
  final mo = int.tryParse(s.substring(5, 7));
  final d = int.tryParse(s.substring(8, 10));
  final h = int.tryParse(s.substring(11, 13));
  final mi = int.tryParse(s.substring(14, 16));
  final se = int.tryParse(s.substring(17, 19));
  if (y == null ||
      mo == null ||
      d == null ||
      h == null ||
      mi == null ||
      se == null) return null;
  if (y < 1900 || mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  return DateTime(y, mo, d, h, mi, se).millisecondsSinceEpoch;
}
