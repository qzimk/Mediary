import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';

final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAF0lEQVR4nGP4z8BAEiJN9aiGUQ1DSgMAkPn/Afnh+ngAAAAASUVORK5CYII=');

MediaItem _item(String name) => MediaItem(
      sourceId: 's',
      rel: name,
      name: name,
      dir: '',
      kind: MediaKind.image,
      size: _png.length,
      modified: DateTime(2026),
      demoBytes: _png,
    );

void main() {
  test('常驻分区：集合封面不被大网格挤掉，键稳定', () async {
    final thumbs = ThumbEngine();
    // 20 个集合 × 4 格封面 = 80 张常驻。
    final covers = [for (var i = 0; i < 80; i++) _item('cover$i.png')];
    thumbs.pinItems(covers);
    for (final it in covers) {
      final r =
          await thumbs.request(it, surface: ThumbEngine.thumbSurfaceCollection);
      expect(r.bytes, isNotNull);
    }
    expect(thumbs.pinnedCount, 80);
    // 大网格滚过 600 张新图（超 500 条总预算）：非 pin 区轮换，
    // 常驻封面一张不许丢。
    for (var i = 0; i < 600; i++) {
      await thumbs.request(_item('grid$i.png'));
    }
    expect(thumbs.cachedCount, lessThanOrEqualTo(500));
    for (final it in covers) {
      expect(thumbs.peekBytes(it, surface: ThumbEngine.thumbSurfaceCollection),
          isNotNull,
          reason: '集合封面被大网格挤掉即回归：${it.name}');
    }
    // 键稳定：同条目同面重复请求是内存命中，不重解。
    final hitsBefore = thumbs.cacheHits;
    await thumbs.request(covers.first,
        surface: ThumbEngine.thumbSurfaceCollection);
    expect(thumbs.cacheHits, hitsBefore + 1);
    // 文件变更 revision 变：旧成品失效、pin 解除，不串图。
    final changed = covers.first;
    changed.revision++;
    expect(
        thumbs.peekBytes(changed, surface: ThumbEngine.thumbSurfaceCollection),
        isNull);
  });

  test('常驻分区自有上限：pin 超量按区内 LRU 淘汰，不无限囤', () async {
    final thumbs = ThumbEngine();
    final many = [for (var i = 0; i < 400; i++) _item('pin$i.png')];
    thumbs.pinItems(many);
    for (final it in many) {
      await thumbs.request(it, surface: ThumbEngine.thumbSurfaceCollection);
    }
    expect(thumbs.pinnedCount, lessThanOrEqualTo(320));
    expect(thumbs.cachedCount, lessThanOrEqualTo(500));
    // 最近看的还在，最久没看的被淘汰。
    expect(
        thumbs.peekBytes(many.last,
            surface: ThumbEngine.thumbSurfaceCollection),
        isNotNull);
    expect(
        thumbs.peekBytes(many.first,
            surface: ThumbEngine.thumbSurfaceCollection),
        isNull);
  });

  test('压测：集合封面进出冷/热计时，热进 <300ms', () async {
    final thumbs = ThumbEngine();
    final covers = [for (var i = 0; i < 80; i++) _item('wall$i.png')];
    thumbs.pinItems(covers);
    // 冷进：80 张封面首次取图。
    var sw = Stopwatch()..start();
    for (final it in covers) {
      await thumbs.request(it, surface: ThumbEngine.thumbSurfaceCollection);
    }
    sw.stop();
    final coldMs = sw.elapsedMilliseconds;
    // 中间去大网格滚 600 张，再回集合页（热进）：全内存命中。
    for (var i = 0; i < 600; i++) {
      await thumbs.request(_item('away$i.png'));
    }
    sw = Stopwatch()..start();
    var hits = 0;
    for (final it in covers) {
      if (thumbs.peekBytes(it, surface: ThumbEngine.thumbSurfaceCollection) !=
          null) {
        hits++;
      }
    }
    sw.stop();
    // ignore: avoid_print
    print('THUMBMEM cold=${coldMs}ms hot=${sw.elapsedMilliseconds}ms '
        'hits=$hits/80 pinned=${thumbs.pinnedCount} '
        'pinnedKB=${thumbs.pinnedBytes ~/ 1024}');
    expect(hits, 80, reason: '热进集合封面必须全命中');
    expect(sw.elapsedMilliseconds, lessThan(300), reason: '热进一屏封面 <300ms 口径');
  });
}
