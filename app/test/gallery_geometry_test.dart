import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/ui/gallery/geometry_engine.dart';
import 'package:mediary/src/ui/gallery/time_ticks.dart';

Map<String, Object> fixture(
  int count,
  int mode, {
  int sectionSize = 0,
  bool withTime = true,
}) {
  final rowAspects = Float64List(count);
  final colAspects = Float64List(count);
  final audioWidths = Float64List(count);
  final audioFlags = Uint8List(count);
  final yearMonths = Int32List(count);
  for (var i = 0; i < count; i++) {
    final aspect = switch (i % 5) {
      0 => 0.55,
      1 => 0.8,
      2 => 1.0,
      3 => 1.4,
      _ => 1.9,
    };
    rowAspects[i] = aspect;
    colAspects[i] = aspect;
    audioWidths[i] = 180;
    yearMonths[i] = 202600 - (i ~/ 700);
  }
  final sectionCount =
      sectionSize <= 0 ? 1 : (count + sectionSize - 1) ~/ sectionSize;
  final starts = Int32List(sectionCount);
  final lengths = Int32List(sectionCount);
  final headers = Float64List(sectionCount);
  for (var s = 0; s < sectionCount; s++) {
    starts[s] = s * sectionSize;
    lengths[s] =
        sectionSize <= 0 ? count : (count - starts[s]).clamp(0, sectionSize);
    headers[s] = sectionSize <= 0 ? 0 : 58;
  }
  return <String, Object>{
    'rowAspects': rowAspects,
    'colAspects': colAspects,
    'audioWidths': audioWidths,
    'audioFlags': audioFlags,
    'sectionStarts': starts,
    'sectionLengths': lengths,
    'headerHeights': headers,
    'yearMonths': yearMonths,
    'withTime': withTime,
    'width': 1200,
    'density': 1,
    'audioRowHeight': 84,
    'mode': mode,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('192961 项整齐网格：任意深度只取有界的可见卡片', () {
    final stopwatch = Stopwatch()..start();
    final geometry = GalleryGeometry.fromMap(
        galleryLayoutWorker(fixture(192961, galleryLayoutSquare)));
    stopwatch.stop();
    // 记录真实耗时，门禁报告可回溯；不在不同机器上写死毫秒阈值。
    // ignore: avoid_print
    print('square 192961 plan: ${stopwatch.elapsedMilliseconds}ms, '
        'height=${geometry.contentHeight.toStringAsFixed(0)}');
    expect(geometry.itemCount, 192961);
    expect(geometry.contentHeight, greaterThan(1000000));

    final initialHeight = geometry.contentHeight;
    for (final fraction in <double>[0, 0.17, 0.5, 0.83, 0.99]) {
      final minY = initialHeight * fraction;
      final visible = geometry.visibleIndices(minY, minY + 900).toList();
      expect(visible, isNotEmpty);
      expect(visible.length, lessThan(100));
      for (final index in visible) {
        expect(geometry.top[index] + geometry.height[index],
            greaterThanOrEqualTo(minY));
        expect(geometry.top[index], lessThanOrEqualTo(minY + 900));
        expect(geometry.width[index], greaterThan(4));
        expect(geometry.height[index], greaterThan(4));
      }
    }
    expect(geometry.contentHeight, initialHeight);
  });

  test('列式瀑布流：纵坐标有序，深跳不创建中间卡片', () {
    final geometry = GalleryGeometry.fromMap(
        galleryLayoutWorker(fixture(50000, galleryLayoutCols)));
    for (var i = 1; i < geometry.order.length; i++) {
      expect(geometry.top[geometry.order[i]],
          greaterThanOrEqualTo(geometry.top[geometry.order[i - 1]]));
    }
    final minY = geometry.contentHeight * 0.73;
    final visible = geometry.visibleIndices(minY, minY + 900).toList();
    expect(visible, isNotEmpty);
    expect(visible.length, lessThan(100));
    expect(geometry.itemAt(minY), isNotNull);
  });

  test('行式瀑布流：完整行铺满，末行也不产生非法尺寸', () {
    final geometry = GalleryGeometry.fromMap(
        galleryLayoutWorker(fixture(800, galleryLayoutRows)));
    final rows = <double, List<int>>{};
    for (var i = 0; i < geometry.itemCount; i++) {
      rows.putIfAbsent(geometry.top[i], () => <int>[]).add(i);
    }
    var checked = 0;
    for (final row in rows.values.take(rows.length - 1)) {
      var used = 8.0 * (row.length - 1);
      for (final index in row) {
        used += geometry.width[index];
        expect(geometry.width[index], greaterThan(0));
        expect(geometry.height[index], greaterThan(0));
      }
      expect(used, closeTo(1200, 0.01));
      checked++;
      if (checked == 20) break;
    }
    expect(checked, 20);
  });

  test('分组头与时间刻度共用几何计划', () {
    final geometry = GalleryGeometry.fromMap(galleryLayoutWorker(
        fixture(4000, galleryLayoutSquare, sectionSize: 500)));
    expect(geometry.headerTop.length, 8);
    expect(geometry.timeMonths, isNotEmpty);
    expect(geometry.headerTop.first, 0);
    expect(geometry.top.first, 58);
    for (var i = 1; i < geometry.timeTop.length; i++) {
      expect(
          geometry.timeTop[i], greaterThanOrEqualTo(geometry.timeTop[i - 1]));
    }
  });

  test('worker 可以通过真实 isolate 消息边界', () async {
    final result =
        await compute(galleryLayoutWorker, fixture(2000, galleryLayoutCols));
    final geometry = GalleryGeometry.fromMap(result);
    expect(geometry.itemCount, 2000);
    expect(geometry.visibleIndices(1000, 1800), isNotEmpty);
  });

  test('时间读数按偏移二分，悬停不需要创建卡片', () {
    galleryTimeContentExtent = 1000;
    galleryTimeTicks.value = const [
      ScrollTimeTick(0, '2026年3月', major: true),
      ScrollTimeTick(0.4, '2026年2月'),
      ScrollTimeTick(0.8, '2026年1月', major: true),
    ];
    expect(galleryTimeLabelAt(0), '2026年3月');
    expect(galleryTimeLabelAt(399), '2026年3月');
    expect(galleryTimeLabelAt(400), '2026年2月');
    expect(galleryTimeLabelAt(900), '2026年1月');
    galleryTimeTicks.value = const [];
    galleryTimeContentExtent = 0;
  });

  test('时间刻度单调包络：月份复现不乱序，升降序都成立', () {
    int ym(int y, int m) => y * 12 + m - 1;
    GalleryGeometry geo(List<int> months) {
      final input = fixture(months.length, galleryLayoutSquare);
      input['yearMonths'] = Int32List.fromList(months);
      return GalleryGeometry.fromMap(galleryLayoutWorker(input));
    }

    // 业主截图同型乱序：2026/2024/2025/2023/2018/2023 复现。
    final desc = geo([
      ym(2026, 1), ym(2024, 6), ym(2025, 1),
      ym(2023, 3), ym(2018, 5), ym(2023, 9),
    ]);
    expect(desc.timeMonths,
        orderedEquals([ym(2026, 1), ym(2024, 6), ym(2023, 3), ym(2018, 5)]));
    for (var i = 1; i < desc.timeMonths.length; i++) {
      expect(desc.timeMonths[i], lessThan(desc.timeMonths[i - 1]));
      expect(desc.timeTop[i], greaterThanOrEqualTo(desc.timeTop[i - 1]));
    }
    final asc = geo([
      ym(2018, 5), ym(2023, 3), ym(2020, 1), ym(2024, 6), ym(2026, 1),
    ]);
    expect(asc.timeMonths,
        orderedEquals([ym(2018, 5), ym(2023, 3), ym(2024, 6), ym(2026, 1)]));
    // 非时间排序（withTime=false）不发时间刻度。
    final off = GalleryGeometry.fromMap(
        galleryLayoutWorker(fixture(50, galleryLayoutSquare, withTime: false)));
    expect(off.timeMonths, isEmpty);
  });

  test('后台日期分组：新到旧排段，段内保持原顺序且条目守恒', () async {
    final input = fixture(7, galleryLayoutSquare);
    input['groupMode'] = galleryGroupingDay;
    input['dateKeys'] = Int32List.fromList([
      20260302,
      20260302,
      20260301,
      20260303,
      20260302,
      20260301,
      20260303,
    ]);
    input['folderKeys'] = const <String>[];
    final result = await compute(galleryLayoutWorker, input);
    expect(result['sourceOrder'], orderedEquals([3, 6, 0, 1, 4, 2, 5]));
    expect(result['sectionStarts'], orderedEquals([0, 2, 5]));
    expect(result['sectionLengths'], orderedEquals([2, 3, 2]));
    expect(result['sectionTypes'], orderedEquals([1, 1, 1]));
    expect(result['sectionLabels'], isA<List<String>>());
    final geometry = GalleryGeometry.fromMap(result);
    expect(geometry.itemCount, 7);
    expect(geometry.headerTop.length, 3);
  });

  test('后台文件夹分组：目录排序、源下标与分组头一一对应', () {
    final input = fixture(5, galleryLayoutRows);
    input['groupMode'] = galleryGroupingFolder;
    input['dateKeys'] = Int32List(5);
    input['folderKeys'] = const ['z', 'a', 'z', '根目录', 'a'];
    final result = galleryLayoutWorker(input);
    expect(result['sourceOrder'], orderedEquals([1, 4, 0, 2, 3]));
    expect(result['sectionStarts'], orderedEquals([0, 2, 4]));
    expect(result['sectionLengths'], orderedEquals([2, 2, 1]));
    expect(result['sectionLabels'], orderedEquals(['a', 'z', '根目录']));
    expect(result['sectionTypes'], orderedEquals([3, 3, 3]));
    expect(GalleryGeometry.fromMap(result).headerTop.length, 3);
  });
}
