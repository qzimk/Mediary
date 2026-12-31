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
}
