import 'dart:io';
import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/library.dart' show isSystemPath;
import 'package:image/image.dart' as img;
import 'package:mediary/src/perf/tasks.dart';
import 'package:mediary/src/thumbs.dart';

/// 主线程预算：分类/分组等热路径单次调用不得长时间阻塞。
/// 重活（重复计算/扫描合并/索引解析）必须在 isolate，见 service 侧测试。
void main() {
  test('20万条目分类分组耗时预算', () {
    final items = List.generate(200000, (i) => MediaItem(sourceId: 's', rel: 'f$i.mp4', name: 'f$i.mp4', dir: 'd', kind: MediaKind.video, size: 1, modified: DateTime(2026), createdAt: DateTime(2026), absPath: '/f$i.mp4'));
    final sw = Stopwatch()..start();
    var audio = 0;
    for (final it in items) { if (inCenter(it, MediaCenter.audio)) audio++; groupOfIn(it, MediaCenter.visual); }
    sw.stop();
    expect(audio, 0, reason: '无音轨视频不进听觉');
    expect(sw.elapsedMilliseconds, lessThan(2000), reason: '20万分类应<2s，实际${sw.elapsedMilliseconds}ms');
  });

  test('重复分组计算在 isolate，主 isolate 不被长时间阻塞', () async {
    // 与服务端 _duplicateCompute 等价的 O(n²) 汉明聚类（app test 测不到 service/bin，
    // 这里验证同一算法放 isolate 时主 isolate 心跳不断、总耗时有上限）。
    const n = 20000;
    final hashes = List.generate(n, (i) => (i * 2654435761) & 0xFFFFFFFFFFFFFFFF);
    var maxGapMs = 0;
    var last = DateTime.now();
    final heartbeat = Timer.periodic(const Duration(milliseconds: 16), (_) {
      final now = DateTime.now();
      final gap = now.difference(last).inMilliseconds;
      if (gap > maxGapMs) maxGapMs = gap;
      last = now;
    });
    final sw = Stopwatch()..start();
    final groups = await Isolate.run(() {
      final parent = List<int>.generate(n, (i) => i);
      int find(int x) { while (parent[x] != x) { parent[x] = parent[parent[x]]; x = parent[x]; } return x; }
      int hamming(int a, int b) { var v = a ^ b, c = 0; while (v != 0) { c += v & 1; v = v >>> 1; } return c; }
      for (var i = 0; i < n; i++) {
        for (var j = i + 1; j < n; j++) {
          if (hamming(hashes[i], hashes[j]) <= 6) { final ra = find(i), rb = find(j); if (ra != rb) parent[rb] = ra; }
        }
      }
      final buckets = <int, int>{};
      for (var i = 0; i < n; i++) { buckets[find(i)] = (buckets[find(i)] ?? 0) + 1; }
      return buckets.values.where((c) => c > 1).length;
    });
    sw.stop();
    heartbeat.cancel();
    expect(groups, greaterThanOrEqualTo(0));
    expect(maxGapMs, lessThan(500), reason: '主 isolate 心跳最大间隔应<500ms，实际${maxGapMs}ms');
    expect(sw.elapsedMilliseconds, lessThan(30000), reason: '2万条重复计算总耗时应<30s，实际${sw.elapsedMilliseconds}ms');
  });

  test('全卷索引后系统路径过滤 20万条不卡主线程', () {
    // 旧实现逐条 17 次 contains 同步 2.1s（全卷索引后几秒卡顿根源）。
    final paths = List.generate(200000,
        (i) => 'C:/Users/x/Pictures/folder${i % 5000}/img_$i.jpg');
    final sw = Stopwatch()..start();
    var kept = 0;
    for (final path in paths) {
      if (!isSystemPath(path)) kept++;
    }
    sw.stop();
    expect(kept, 200000);
    expect(isSystemPath('C:/x/node_modules/a/b.jpg'), isTrue);
    expect(isSystemPath('C:/x/cache/thumb.jpg'), isTrue);
    expect(isSystemPath('C:/x/Pictures/cachet.jpg'), isFalse);
    expect(sw.elapsedMilliseconds, lessThan(600),
        reason: '20万过滤应<600ms，实际${sw.elapsedMilliseconds}ms');
  });

  test('视口缩略图冷解码并发不退回单路', () {
    final limits = TaskScheduler.instance.limits;
    expect(limits[TaskTier.visible], greaterThanOrEqualTo(3),
        reason: 'visible 单路时一屏冷图串行十几秒');
    expect(limits[TaskTier.prefetch], greaterThanOrEqualTo(2));
  });

  // 压测线（2026-12-30 业主定）：热缓存一屏 <300ms、冷 JPEG 一屏
  // <4s fail。合成图自动判；真照片/HEIC/RAW/视频在实机按
  // docs/设计系统.md「缩略图性能与压测线」手动口径测，单独设线。
  test('一屏缩略图冷 <4s、热 <300ms（合成 JPEG 40 张）', () async {
    final dir = await Directory.systemTemp.createTemp('mediary_thumb_perf');
    addTearDown(() => dir.delete(recursive: true));
    final items = <MediaItem>[];
    for (var i = 0; i < 40; i++) {
      final image = img.Image(width: 1200, height: 900);
      for (var y = 0; y < 900; y += 4) {
        for (var x = 0; x < 1200; x += 4) {
          image.setPixelRgb(x, y, (x + i * 37) % 256, (y + i * 91) % 256,
              (x * y + i) % 256);
        }
      }
      final file = File('${dir.path}/img_$i.jpg');
      await file.writeAsBytes(img.encodeJpg(image, quality: 85));
      items.add(MediaItem(
        sourceId: 'perf',
        rel: 'img_$i.jpg',
        name: 'img_$i.jpg',
        dir: dir.path,
        kind: MediaKind.image,
        size: await file.length(),
        modified: DateTime(2026),
        absPath: file.path,
      ));
    }
    final engine = ThumbEngine();
    final cold = Stopwatch()..start();
    final results = await Future.wait(items.map(engine.request));
    cold.stop();
    expect(results.where((r) => r.bytes != null).length, 40,
        reason: '冷一屏应全部出图');
    expect(cold.elapsedMilliseconds, lessThan(4000),
        reason: '冷 JPEG 一屏应 <4s，实际 ${cold.elapsedMilliseconds}ms');

    final hot = Stopwatch()..start();
    final cached = await Future.wait(items.map(engine.request));
    hot.stop();
    expect(cached.where((r) => r.bytes != null).length, 40);
    expect(hot.elapsedMilliseconds, lessThan(300),
        reason: '热缓存一屏应 <300ms，实际 ${hot.elapsedMilliseconds}ms');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('业务代码无写死色值（浅色 token 覆盖）', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.contains('palette.dart') || f.path.endsWith('theme.dart')) continue;
      // 只扫 UI 的 Color(；dart:ui 内容画布（幻灯片白底/深字）是内容色，
      // 不随主题走，不在此列。
      if (RegExp(r'(?<![\w.])Color\(0x[0-9A-Fa-f]{8}\)')
          .hasMatch(f.readAsStringSync())) bad.add(f.path);
    }
    expect(bad, isEmpty, reason: '写死色值文件: $bad');
  });
}
