import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/embedded_preview.dart';

Uint8List _psdWithThumbnail() {
  final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 0xFF, 0xD9]);
  final thumbData = BytesBuilder()
    ..add((ByteData(28)
          ..setUint32(0, 160, Endian.big)
          ..setUint32(4, 120, Endian.big))
        .buffer
        .asUint8List())
    ..add(jpeg);
  final res = BytesBuilder()
    ..add('8BIM'.codeUnits)
    ..add([0x04, 0x0C]) // thumbnail resource
    ..add([0, 0]) // 空 Pascal 名 + 对齐
    ..add((ByteData(4)..setUint32(0, thumbData.length, Endian.big))
        .buffer
        .asUint8List())
    ..add(thumbData.toBytes());
  if (thumbData.length.isOdd) res.add([0]);
  final out = BytesBuilder()
    ..add('8BPS'.codeUnits)
    ..add([0, 1]) // version
    ..add(Uint8List(20)) // reserved + channels + dims + depth + mode
    ..add([0, 0, 0, 0]) // color mode data len
    ..add((ByteData(4)..setUint32(0, res.length, Endian.big))
        .buffer
        .asUint8List())
    ..add(res.toBytes());
  return out.toBytes();
}

Uint8List _blendWithRend() {
  final headerLen = 4 + 4 + 8 + 4 + 4;
  final px = Uint8List(2 * 2 * 4);
  for (var i = 0; i < 4; i++) {
    px.setRange(i * 4, i * 4 + 4, [255, 0, 0, 255]);
  }
  final data = BytesBuilder()
    ..add((ByteData(8)
          ..setInt32(0, 2, Endian.little)
          ..setInt32(4, 2, Endian.little))
        .buffer
        .asUint8List())
    ..add(px);
  final out = BytesBuilder()
    ..add('BLENDER-v402'.codeUnits)
    ..add('REND'.codeUnits)
    ..add((ByteData(4)..setUint32(0, data.length, Endian.little))
        .buffer
        .asUint8List())
    ..add(Uint8List(headerLen - 8))
    ..add(data.toBytes());
  return out.toBytes();
}

void main() {
  test('PSD 内嵌 JPEG 合成图可提取', () {
    final found = extractEmbeddedPreview('psd', _psdWithThumbnail());
    expect(found, isNotNull);
    expect(found!.width, 160);
    expect(found.height, 120);
    expect(found.bytes[0], 0xFF);
    expect(found.bytes[1], 0xD8);
  });

  test('非 PSD 字节不误报', () {
    expect(extractEmbeddedPreview('psd', Uint8List(64)), isNull);
  });

  test('Blender REND 缩略图转 BMP', () {
    final found = extractEmbeddedPreview('blend', _blendWithRend());
    expect(found, isNotNull);
    expect(found!.width, 2);
    expect(found.bytes[0], 0x42); // B
    expect(found.bytes[1], 0x4D); // M
  });

  test('zip 容器候选路径按格式选', () {
    expect(isZipPreviewExt('sketch'), isTrue);
    expect(isZipPreviewExt('psd'), isFalse);
    expect(kEmbeddedPreviewExts.contains('docx'), isTrue);
  });
}
