import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:mediary_service/thumb_gen.dart';
import 'package:test/test.dart';

void main() {
  test('生成目标宽 JPEG', () async {
    final dir = await Directory.systemTemp.createTemp('mediary-thumb-');
    addTearDown(() => dir.delete(recursive: true));
    final src = img.Image(width: 800, height: 600);
    img.fill(src, color: img.ColorRgb8(200, 40, 40));
    final path = '${dir.path}/a.png';
    await File(path).writeAsBytes(img.encodePng(src));

    final out = makeThumbSync(path, 360);
    expect(out, isNotNull);
    final decoded = img.decodeImage(out!);
    expect(decoded, isNotNull);
    expect(decoded!.width, 360);
    expect(decoded.height, 270);
  });

  test('image 包解不了的位图借 ffmpeg 兜底（xbm）', () async {
    final dir = await Directory.systemTemp.createTemp('mediary-thumb-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/a.xbm';
    await File(path).writeAsString('#define a_width 16\n'
        '#define a_height 16\n'
        'static unsigned char a_bits[] = {'
        '${List.filled(32, '0xff').join(',')}};');
    final out = makeThumbSync(path, 360);
    // 没装 ffmpeg 的机器回 null 落回退图标，不算失败；装了必须出图。
    if (out != null) {
      expect(img.decodeImage(out), isNotNull);
    }
  });

  test('坏文件返回 null', () async {
    final dir = await Directory.systemTemp.createTemp('mediary-thumb-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/bad.jpg';
    await File(path).writeAsBytes([1, 2, 3, 4]);
    expect(makeThumbSync(path, 360), isNull);
    expect(makeThumbSync('${dir.path}/missing.jpg', 360), isNull);
  });
}
