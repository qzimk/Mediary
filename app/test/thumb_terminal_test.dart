import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/perf/tasks.dart';
import 'package:mediary/src/thumbs.dart';

void main() {
  test('缩略图请求必须有终态：不存在的文件不悬空', () async {
    final engine = ThumbEngine();
    final item = MediaItem(
      sourceId: 'test',
      rel: 'missing.jpg',
      name: 'missing.jpg',
      dir: '',
      kind: MediaKind.image,
      size: 12345,
      modified: DateTime(2026),
      absPath: '/nonexistent-dir-xyz/missing.jpg',
    );
    final result =
        await engine.request(item).timeout(const Duration(seconds: 20));
    // 出图或明确失败，二选一；不许 deferred 无限等。
    expect(result.deferred, isFalse);
    expect(result.bytes != null || result.failed, isTrue);
    // 第二次请求同样有终态（pending 没被第一次吞掉）。
    final again =
        await engine.request(item).timeout(const Duration(seconds: 20));
    expect(again.deferred, isFalse);
  });

  test('焦点期：网格面 deferred，胶片栏面真取图有终态', () async {
    // 胶片栏就在影幕里、用户正看着：焦点延后会让它重试耗尽后
    // 骨架无限（2026-12-31 实测根源），strip 面必须豁免。
    final focus = TaskScheduler.instance.beginFocus('preview');
    addTearDown(focus.end);
    final item = MediaItem(
      sourceId: 's',
      rel: 'nope.png',
      name: 'nope.png',
      dir: '',
      kind: MediaKind.image,
      size: 1024,
      modified: DateTime(2026),
      absPath: '/nonexistent/nope.png',
    );
    final engine = ThumbEngine();
    final grid = await engine.request(item);
    expect(grid.deferred, isTrue, reason: '焦点期网格卡应延后');
    final strip = await engine
        .request(item, surface: ThumbEngine.thumbSurfaceStrip)
        .timeout(const Duration(seconds: 20));
    expect(strip.deferred, isFalse, reason: '胶片栏被焦点延后会骨架无限，必须真取并落终态');
  });

  test('焦点期：检视面板相似区 inspector 面真取图不延后', () async {
    final focus = TaskScheduler.instance.beginFocus('preview');
    addTearDown(focus.end);
    final item = MediaItem(
      sourceId: 's',
      rel: 'sim.png',
      name: 'sim.png',
      dir: '',
      kind: MediaKind.image,
      size: 1024,
      modified: DateTime(2026),
      demoBytes: Uint8List.fromList([1, 2, 3]),
    );
    final engine = ThumbEngine();
    final r = await engine
        .request(item, surface: ThumbEngine.thumbSurfaceInspector)
        .timeout(const Duration(seconds: 20));
    expect(r.deferred, isFalse,
        reason: '相似区就在右栏正看着，被焦点延后会迟迟不出/落图标');
  });

  test('必出格式清单与失败不进缓存：修好文件后重试真出图', () async {
    MediaItem mk(String name, MediaKind kind) => MediaItem(
          sourceId: 's',
          rel: name,
          name: name,
          dir: '',
          kind: kind,
          size: 1024,
          modified: DateTime(2026),
        );
    expect(mk('a.png', MediaKind.image).mustThumb, isTrue);
    expect(mk('a.mp4', MediaKind.video).mustThumb, isTrue);
    expect(mk('a.pdf', MediaKind.pdf).mustThumb, isTrue);
    expect(mk('a.docx', MediaKind.office).mustThumb, isTrue);
    expect(mk('a.mp3', MediaKind.audio).mustThumb, isFalse,
        reason: '音频波形走 ContentThumb 自有链');
    expect(mk('a.prproj', MediaKind.project).mustThumb, isFalse);

    final dir = await Directory.systemTemp.createTemp('mediary-thumb-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/x.png');
    final item = MediaItem(
      sourceId: 's',
      rel: 'x.png',
      name: 'x.png',
      dir: dir.path,
      kind: MediaKind.image,
      size: 1024,
      modified: DateTime(2026),
      absPath: file.path,
    );
    final engine = ThumbEngine();
    final bad = await engine
        .request(item, surface: ThumbEngine.thumbSurfaceInspector)
        .timeout(const Duration(seconds: 20));
    expect(bad.bytes, isNull);
    expect(bad.failed, isTrue);
    // 文件修好（真 PNG 落盘）：失败若进缓存，重试永远命中旧失败。
    await file.writeAsBytes(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAF0lEQVR4nGP4z8BAEiJN9aiGUQ1DSgMAkPn/Afnh+ngAAAAASUVORK5CYII='));
    final good = await engine
        .request(item, surface: ThumbEngine.thumbSurfaceInspector)
        .timeout(const Duration(seconds: 20));
    expect(good.bytes, isNotNull, reason: '失败进缓存会让必出重试空转');
    expect(good.failed, isFalse);
  });
}
