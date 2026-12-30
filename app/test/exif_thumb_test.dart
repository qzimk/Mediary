import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/exif.dart';

/// 构造带 EXIF 内嵌缩略图的最小 JPEG（小端 TIFF）。
Uint8List _jpegWithThumb(List<int> thumb, {int orientation = 1}) {
  final b = BytesBuilder();

  // TIFF: header(8) + IFD0(2+12+4) + IFD1(2+24+4) + thumb
  const ifd0Off = 8;
  const ifd1Off = ifd0Off + 2 + 12 + 4;
  final thumbOff = ifd1Off + 2 + 24 + 4;
  final tiff = BytesBuilder();
  void t16(int v) => tiff.add([v & 0xFF, (v >> 8) & 0xFF]);
  void t32(int v) => tiff
      .add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
  tiff.add([0x49, 0x49]); // II
  t16(42);
  t32(ifd0Off);
  // IFD0: orientation
  t16(1);
  t16(0x0112);
  t16(3); // SHORT
  t32(1);
  t16(orientation);
  t16(0);
  t32(ifd1Off);
  // IFD1: thumb offset + length
  t16(2);
  t16(0x0201);
  t16(4); // LONG
  t32(1);
  t32(thumbOff);
  t16(0x0202);
  t16(4);
  t32(1);
  t32(thumb.length);
  t32(0);
  tiff.add(thumb);
  final tiffBytes = tiff.takeBytes();

  b.add([0xFF, 0xD8]); // SOI
  b.add([0xFF, 0xE1]); // APP1
  final segLen = 2 + 6 + tiffBytes.length;
  b.add([(segLen >> 8) & 0xFF, segLen & 0xFF]);
  b.add('Exif'.codeUnits);
  b.add([0, 0]);
  b.add(tiffBytes);
  b.add([0xFF, 0xD9]);
  return b.takeBytes();
}

void main() {
  final thumb = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 0xFF, 0xD9];

  test('提取内嵌缩略图字节', () {
    final got = jpegEmbeddedThumb(_jpegWithThumb(thumb));
    expect(got, isNotNull);
    expect(got!.toList(), thumb);
  });

  test('方向可读', () {
    expect(jpegOrientation(_jpegWithThumb(thumb, orientation: 6)), 6);
    expect(jpegOrientation(_jpegWithThumb(thumb)), 1);
  });

  test('非 JPEG / 截断返回 null', () {
    expect(jpegEmbeddedThumb(Uint8List.fromList([1, 2, 3])), isNull);
    final full = _jpegWithThumb(thumb);
    expect(jpegEmbeddedThumb(Uint8List.sublistView(full, 0, 20)), isNull);
  });
}
