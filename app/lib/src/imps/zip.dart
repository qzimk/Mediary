// MED-IARY CONTRACT
// 职责：Minimal ZIP central-directory reader, just enough to pull an embedded
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Minimal ZIP central-directory reader, just enough to pull an embedded
/// preview image out of an OOXML/ODF package. Pure Dart and testable; raw
/// deflate decoding is done by the platform layer.
library;

import 'dart:convert';
import 'dart:typed_data';

class ZipEntry {
  ZipEntry({
    required this.name,
    required this.method,
    required this.data,
    required this.uncompressedSize,
  });

  final String name;

  /// 0 = stored, 8 = deflate. Anything else is unsupported here.
  final int method;
  final Uint8List data;
  final int uncompressedSize;

  bool get isStored => method == 0;
  bool get isDeflated => method == 8;
}

/// Locate an entry by case-insensitive name. Returns null when absent.
///
/// Only the matched entry's payload is copied out of the package; scanning a
/// 90 MB deck must not memcpy every media file inside it (that alone used to
/// stall the UI thread long enough to feel like a freeze).
ZipEntry? zipFind(Uint8List bytes, List<String> candidates) {
  final records = _zipScan(bytes);
  if (records.isEmpty) return null;
  final wanted = candidates.map((e) => e.toLowerCase()).toList();
  for (final w in wanted) {
    for (final r in records) {
      if (r.name.toLowerCase() == w) {
        return ZipEntry(
          name: r.name,
          method: r.method,
          data: _zipPayload(bytes, r),
          uncompressedSize: r.uncompSize,
        );
      }
    }
  }
  return null;
}

/// One central-directory record. Payload is not materialised.
class _ZipRecord {
  _ZipRecord(this.name, this.method, this.compSize, this.uncompSize, this.localOffset);

  final String name;
  final int method;
  final int compSize;
  final int uncompSize;
  final int localOffset;
}

/// Parse the central directory. Cheaper and safer than walking local headers,
/// which may omit sizes when a data descriptor is used.
List<ZipEntry> zipDirectory(Uint8List bytes) {
  final records = _zipScan(bytes);
  return [
    for (final r in records)
      ZipEntry(
        name: r.name,
        method: r.method,
        data: _zipPayload(bytes, r),
        uncompressedSize: r.uncompSize,
      ),
  ];
}

/// Read one entry's compressed payload via its local header, whose extra field
/// may differ from the central directory's.
Uint8List _zipPayload(Uint8List bytes, _ZipRecord r) {
  if (bytes.length < 22) return Uint8List(0);
  final bd = ByteData.sublistView(bytes);
  final localOffset = r.localOffset;
  if (localOffset + 30 <= bytes.length &&
      bd.getUint32(localOffset, Endian.little) == 0x04034b50) {
    final lName = bd.getUint16(localOffset + 26, Endian.little);
    final lExtra = bd.getUint16(localOffset + 28, Endian.little);
    final start = localOffset + 30 + lName + lExtra;
    if (start + r.compSize <= bytes.length) {
      return bytes.sublist(start, start + r.compSize);
    }
  }
  return Uint8List(0);
}

List<_ZipRecord> _zipScan(Uint8List bytes) {
  if (bytes.length < 22) return const [];
  final bd = ByteData.sublistView(bytes);

  // Find End Of Central Directory (signature 0x06054b50), scanning backwards
  // past an optional comment.
  var eocd = -1;
  final limit = bytes.length - 22;
  final floor = limit - 65535 < 0 ? 0 : limit - 65535;
  for (var i = limit; i >= floor; i--) {
    if (bd.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) return const [];

  final count = bd.getUint16(eocd + 10, Endian.little);
  var p = bd.getUint32(eocd + 16, Endian.little);
  final out = <_ZipRecord>[];

  for (var i = 0; i < count; i++) {
    if (p + 46 > bytes.length) break;
    if (bd.getUint32(p, Endian.little) != 0x02014b50) break;
    final method = bd.getUint16(p + 10, Endian.little);
    final compSize = bd.getUint32(p + 20, Endian.little);
    final uncompSize = bd.getUint32(p + 24, Endian.little);
    final nameLen = bd.getUint16(p + 28, Endian.little);
    final extraLen = bd.getUint16(p + 30, Endian.little);
    final commentLen = bd.getUint16(p + 32, Endian.little);
    final localOffset = bd.getUint32(p + 42, Endian.little);
    if (p + 46 + nameLen > bytes.length) break;
    final name = utf8.decode(bytes.sublist(p + 46, p + 46 + nameLen), allowMalformed: true);

    out.add(_ZipRecord(name, method, compSize, uncompSize, localOffset));
    p += 46 + nameLen + extraLen + commentLen;
  }
  return out;
}

/// Where different authoring tools keep an embedded preview.
const List<String> kOfficePreviewNames = [
  'docProps/thumbnail.jpeg',
  'docProps/thumbnail.jpg',
  'docProps/thumbnail.png',
  'Thumbnails/thumbnail.png',
  'preview.jpg',
  'QuickLook/Thumbnail.jpg',
  'QuickLook/Preview.pdf',
];

/// True when the bytes are a raster image a browser can decode. EMF/WMF
/// previews are common in Office files but are not decodable here.
bool isDecodableImage(Uint8List b) {
  if (b.length < 12) return false;
  // JPEG
  if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true;
  // PNG
  if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return true;
  // GIF
  if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return true;
  // WEBP (RIFF....WEBP)
  if (b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
      b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) {
    return true;
  }
  // BMP
  if (b[0] == 0x42 && b[1] == 0x4D) return true;
  return false;
}