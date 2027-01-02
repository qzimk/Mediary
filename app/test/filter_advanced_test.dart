import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/core/filter_rules.dart';
import 'package:mediary/src/imps/local_service.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/common.dart';

MediaItem _item(
  String name, {
  MediaKind kind = MediaKind.image,
  String dir = r'D:\Photos',
  int size = 5 * 1024 * 1024,
  DateTime? modified,
  String? camera,
  int? pixelWidth,
  int? pixelHeight,
  AudioInfo? audio,
  bool cloudPlaceholder = false,
}) =>
    MediaItem(
      sourceId: 'test',
      rel: name,
      name: name,
      dir: dir,
      kind: kind,
      size: size,
      modified: modified ?? DateTime(2025, 6, 1),
      camera: camera,
      pixelWidth: pixelWidth,
      pixelHeight: pixelHeight,
      audio: audio,
      cloudPlaceholder: cloudPlaceholder,
    );

void main() {
  test('文件类型筛选全上下文去掉，旧入口强选被忽略', () {
    final lib = Library(ThumbEngine());
    for (final page in ['all', 'center:visual', 'favorites']) {
      lib.page = page;
      lib.toggleFilter('category', 'photo');
      expect(lib.activeFilterCount, 0, reason: '$page 不接受类型筛选');
    }
    lib.dispose();
  });

  test('格式精细筛选多选与板块计数', () {
    final lib = Library(ThumbEngine())..page = 'center:visual';
    lib.items = [
      _item('a.jpg'),
      _item('b.jpg'),
      _item('c.png'),
      _item('d.pdf', kind: MediaKind.pdf),
      _item('e.mp3', kind: MediaKind.audio),
    ];
    final facets = lib.formatFacets;
    expect(facets['jpg'], 2);
    expect(facets['png'], 1);
    expect(facets.containsKey('mp3'), isFalse, reason: '听觉格式不进视觉板块候选');
    lib.toggleFilterExt('jpg');
    lib.toggleFilterExt('png');
    expect(lib.filterExts, {'jpg', 'png'});
    expect(lib.activeFilterCount, 1);
    lib.toggleFilterExt('jpg');
    expect(lib.filterExts, {'png'});
    lib.clearFilters();
    expect(lib.filterExts, isEmpty);
    lib.dispose();
  });

  test('高级条件组合：与/或、范围、包含排除、元数据缺失', () {
    final photo = _item('IMG_1.jpg',
        camera: 'Apple iPhone 15', pixelWidth: 4032, pixelHeight: 3024);
    final song = _item('song.flac',
        kind: MediaKind.audio,
        dir: r'E:\Music',
        audio: const AudioInfo(
            durationMs: 900000, artist: '周杰伦', album: '叶惠美',
            bitrateKbps: 900, sampleRate: 44100));
    bool m(MediaItem i, List<AdvCond> cs, String mode) => matchAdvConds(
        i, cs, mode,
        ownTags: const ['旅行'], attentionScore: () => 80);

    expect(m(photo, [AdvCond('camera', 'contains', 'iphone')], 'all'), isTrue);
    expect(m(song, [AdvCond('camera', 'contains', 'iphone')], 'all'), isFalse);
    expect(m(song, [AdvCond('camera', 'notContains', 'iphone')], 'all'), isTrue,
        reason: '无相机信息确实不包含该相机');
    expect(m(photo, [AdvCond('width', 'gte', '3000')], 'all'), isTrue);
    expect(m(song, [AdvCond('width', 'gte', '3000')], 'all'), isFalse,
        reason: '数值缺失不命中');
    expect(m(song, [AdvCond('artist', 'contains', '周杰')], 'all'), isTrue);
    expect(m(song, [AdvCond('durationMin', 'gte', '10')], 'all'), isTrue);
    expect(m(photo, [AdvCond('tag', 'is', '旅行')], 'all'), isTrue);
    expect(m(photo, [AdvCond('tag', 'isNot', '旅行')], 'all'), isFalse);
    expect(m(photo, [AdvCond('drive', 'is', 'D')], 'all'), isTrue);
    expect(m(song, [AdvCond('drive', 'is', 'D')], 'all'), isFalse);
    expect(m(photo, [AdvCond('attention', 'gte', '50')], 'all'), isTrue);
    expect(m(photo, [AdvCond('year', 'eq', '2025')], 'all'), isTrue);
    // 与：两条都要满足；或：一条即可。
    final both = [
      AdvCond('camera', 'contains', 'iphone'),
      AdvCond('width', 'gte', '8000'),
    ];
    expect(m(photo, both, 'all'), isFalse);
    expect(m(photo, both, 'any'), isTrue);
    // 值打错不整页变空：无效条件不参与判定。
    expect(m(photo, [AdvCond('width', 'gte', 'abc')], 'all'), isTrue);
    expect(m(photo, [AdvCond('name', 'contains', '')], 'all'), isTrue);
  });

  test('快捷筛选真判定', () {
    final tall = _item('t.jpg', pixelWidth: 1000, pixelHeight: 3000);
    expect(matchQuick(tall, 'portrait', ownTags: const []), isTrue);
    expect(matchQuick(tall, 'hires', ownTags: const []), isTrue);
    expect(matchQuick(tall, 'untagged', ownTags: const []), isTrue);
    expect(matchQuick(tall, 'untagged', ownTags: const ['x']), isFalse);
    final flac = _item('a.flac', kind: MediaKind.audio);
    expect(matchQuick(flac, 'lossless', ownTags: const []), isTrue);
    final gif = _item('a.gif');
    expect(matchQuick(gif, 'animated', ownTags: const []), isTrue);
  });

  // 可用性维度（0.4 设计 §筛选/批量，2027-01-01 功能坡）：
  // 只看本地 / 只看云端占位，判定认 cloudPlaceholder 身份；
  // 已取回（demoBytes 已填）仍算占位；两项切换互斥不筛空。
  test('可用性筛选：本地/占位判定与互斥切换', () {
    final local = _item('a.jpg');
    final placeholder = _item('b.jpg', cloudPlaceholder: true);
    expect(matchQuick(local, 'localOnly', ownTags: const []), isTrue);
    expect(matchQuick(local, 'placeholderOnly', ownTags: const []), isFalse);
    expect(matchQuick(placeholder, 'localOnly', ownTags: const []), isFalse);
    expect(
        matchQuick(placeholder, 'placeholderOnly', ownTags: const []), isTrue);
    // 本次会话已取回字节，身份仍是占位，不改判本地。
    placeholder.demoBytes = Uint8List.fromList([1, 2, 3]);
    expect(matchQuick(placeholder, 'localOnly', ownTags: const []), isFalse);
    expect(
        matchQuick(placeholder, 'placeholderOnly', ownTags: const []), isTrue);

    final lib = Library(ThumbEngine());
    addTearDown(lib.dispose);
    lib.toggleQuickFilter('localOnly');
    expect(lib.filterQuick, {'localOnly'});
    lib.toggleQuickFilter('placeholderOnly');
    expect(lib.filterQuick, {'placeholderOnly'},
        reason: '新勾占位自动撤本地，不许同勾筛空');
    lib.toggleQuickFilter('placeholderOnly');
    expect(lib.filterQuick, isEmpty, reason: '撤勾不牵连对方');
    lib.toggleQuickFilter('hires');
    lib.toggleQuickFilter('localOnly');
    expect(lib.filterQuick, {'hires', 'localOnly'},
        reason: '互斥只管可用性两项，不误伤其它快捷');
  });

  testWidgets('筛选面板无文件类型/格式组，有快捷/高级条件', (tester) async {
    tester.view.physicalSize = const Size(430, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine())..page = 'center:visual';
    addTearDown(lib.dispose);
    lib.items = [
      _item('a.jpg'),
      _item('b.jpg'),
      _item('c.png'),
      _item('d.pdf', kind: MediaKind.pdf),
      _item('e.mp4', kind: MediaKind.video),
    ];
    lib.toggleFilterExt('jpg');
    lib.toggleQuickFilter('hires');
    lib.advConds.add(AdvCond('camera', 'contains', 'iPhone'));
    lib.advConds.add(AdvCond('width', 'gte', '3000'));
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(body: FilterPanel(lib: lib)),
    ));
    await tester.pump();
    expect(find.text('文件类型'), findsNothing);
    // 格式并进左边类型按钮二级菜单，筛选面板不再有格式组。
    expect(find.text('格式（当前板块内）'), findsNothing);
    expect(find.text('.jpg 2'), findsNothing);
    expect(find.text('快捷'), findsOneWidget);
    expect(find.text('无标签'), findsOneWidget);
    expect(find.text('高级条件'), findsOneWidget);
    expect(find.text('全部满足'), findsOneWidget);
    await expectLater(find.byType(Scaffold),
        matchesGoldenFile('goldens/filter_advanced.png'));
  });

  test('本视图全部显示真生效：覆盖本视图，不毁全局隐藏', () {
    final lib = Library(ThumbEngine())..page = 'all';
    addTearDown(lib.dispose);
    lib.items = [_item('a.jpg'), _item('b.md', kind: MediaKind.markdown)];
    lib.toggleKindInView(MediaKind.image);
    lib.toggleFilterExt('jpg');
    expect(lib.hiddenTypes, isNotEmpty);
    expect(lib.isExtShownHere('jpg'), isFalse);
    expect(lib.isExtShownHere('md'), isFalse);
    expect(lib.activeFilterCount, greaterThan(0));
    lib.showAllKindsInView();
    expect(lib.viewHiddenKindCount, 0);
    expect(lib.filterExts, isEmpty);
    expect(lib.viewShowAllHere, isTrue);
    expect(lib.hiddenTypes, isNotEmpty, reason: '全部显示只覆盖本视图，不毁全局');
    expect(lib.isExtShownHere('jpg'), isTrue);
    expect(lib.isExtShownHere('md'), isTrue, reason: '全局隐藏的 md 在本视图也显示');
    expect(lib.activeFilterCount, 0, reason: 'chips/计数同步归零');
    // 已全部显示时再点不崩、状态不变。
    lib.showAllKindsInView();
    expect(lib.viewShowAllHere, isTrue);
  });

  testWidgets('高级条件一行四件等高 32 且上下对齐', (tester) async {
    tester.view.physicalSize = const Size(430, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine())..page = 'center:visual';
    addTearDown(lib.dispose);
    lib.items = [_item('a.jpg')];
    lib.advConds.add(AdvCond('width', 'gte', '3000'));
    lib.advConds.add(AdvCond('camera', 'contains', 'iPhone'));
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(body: FilterPanel(lib: lib)),
    ));
    await tester.pump();
    for (var row = 0; row < 2; row++) {
      final rects = [
        for (final part in ['field', 'op', 'value', 'delete'])
          tester.getRect(find.byKey(ValueKey('adv-$part-$row'))),
      ];
      for (final r in rects) {
        expect(r.height, 32, reason: '行$row 控件必须统一 32 高');
        expect(r.top, rects.first.top, reason: '行$row 上缘对齐');
        expect(r.bottom, rects.first.bottom, reason: '行$row 下缘对齐');
      }
    }
    // 字体垂直居中，校正量按控件逐个量、不许一刀切
    // （2026-12-31 业主两度截图纠正）：值框走 FieldInput
    // 1.2em 行盒，墨迹贴下，行盒中心 = 控件中心 +
    // kFieldInkShift 上移后墨迹居中；下拉是纯 Text +
    // body2 1.5 行高，比例行距已补偿墨迹，标签中心就该
    // 落在控件中心，不许再套上移（套了整行偏上）。
    // 三控件墨迹中心同一水平线 = 控件中心线。
    for (var row = 0; row < 2; row++) {
      final box = tester.getRect(find.byKey(ValueKey('adv-value-$row')));
      final text = tester.getRect(find.descendant(
          of: find.byKey(ValueKey('adv-value-$row')),
          matching: find.byType(EditableText)));
      expect(text.center.dy, closeTo(box.center.dy + kFieldInkShift, 0.6),
          reason: '行$row 值框行盒中心须上移墨迹校正量（贴下修法）');
      for (final part in ['field', 'op']) {
        final dropBox =
            tester.getRect(find.byKey(ValueKey('adv-$part-$row')));
        final label = tester.getRect(find.descendant(
            of: find.byKey(ValueKey('adv-$part-$row')),
            matching: find.byType(Text)));
        expect(label.center.dy, closeTo(dropBox.center.dy, 0.6),
            reason: '行$row $part 下拉标签中心落在控件中心，不套墨迹上移');
        expect(label.center.dy,
            closeTo(text.center.dy - kFieldInkShift, 0.6),
            reason: '行$row 下拉与值框墨迹中心同一水平线');
      }
    }
    // 清除筛选小占位靠右防误触，添加条件与条件行同高 32。
    final clear = tester.getRect(find.byKey(const ValueKey('clear-filters')));
    expect(clear.height, 24);
    expect(clear.width, lessThan(96), reason: '清除筛选不整行大块');
    expect(tester.getRect(find.byKey(const ValueKey('adv-add'))).height, 32);
    await expectLater(find.byType(Scaffold),
        matchesGoldenFile('goldens/filter_row_align.png'));
  });
}
