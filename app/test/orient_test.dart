import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/orient.dart';

/// 4 宽 × 2 高的源图：上排纯红，下排纯蓝。
/// 方向 6（顺时针 90°）之后应当是 2 宽 × 4 高，左列蓝、右列红。
///
/// 这是「预览正、卡片歪」那条链的地基：方向一旦算反，缩略图和预览会一起反，
/// 而且肉眼看小图很容易漏，所以钉成断言。
Future<ui.Image> _src() {
  final px = Uint8List(4 * 2 * 4);
  for (var y = 0; y < 2; y++) {
    for (var x = 0; x < 4; x++) {
      final o = (y * 4 + x) * 4;
      px[o] = y == 0 ? 255 : 0; // R
      px[o + 1] = 0; // G
      px[o + 2] = y == 0 ? 0 : 255; // B
      px[o + 3] = 255;
    }
  }
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(px, 4, 2, ui.PixelFormat.rgba8888, done.complete);
  return done.future;
}

Future<List<int>> _rgba(ui.Image img, int x, int y) async {
  final raw = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final b = raw!.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
  final o = (y * img.width + x) * 4;
  return [b[o], b[o + 1], b[o + 2]];
}

void main() {
  test('方向 1 原样返回', () async {
    final img = await _src();
    final out = await orientImage(img, 1);
    expect(out.width, 4);
    expect(out.height, 2);
    expect(await _rgba(out, 0, 0), [255, 0, 0]);
    expect(await _rgba(out, 0, 1), [0, 0, 255]);
  });

  test('方向 6 是顺时针 90°，宽高互换且上下关系变成左右', () async {
    final img = await _src();
    final out = await orientImage(img, 6);
    expect(out.width, 2);
    expect(out.height, 4);
    // 源图下排（蓝）转到左列，上排（红）转到右列。
    expect(await _rgba(out, 0, 0), [0, 0, 255]);
    expect(await _rgba(out, 1, 0), [255, 0, 0]);
  });

  test('方向 3 是 180°，尺寸不变、上下左右都翻', () async {
    final img = await _src();
    final out = await orientImage(img, 3);
    expect(out.width, 4);
    expect(out.height, 2);
    expect(await _rgba(out, 0, 0), [0, 0, 255]);
    expect(await _rgba(out, 0, 1), [255, 0, 0]);
  });
}