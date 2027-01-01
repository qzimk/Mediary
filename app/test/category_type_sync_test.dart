import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';

import 'test_fonts.dart';

MediaItem _item(String name, {MediaKind kind = MediaKind.other}) => MediaItem(
      sourceId: 'test',
      rel: name,
      name: name,
      dir: r'D:\Media',
      kind: kind,
      size: 1024,
      modified: DateTime(2026, 1, 1),
    );

void main() {
  setUpAll(loadTestFonts);

  test('分类-类型相关性：无关禁用、跨中心两边留', () {
    // 视觉：图片/视频/PDF/模型/文档/网页相关，音频/文本/设计稿无关。
    expect(kindRelevantToCenter(MediaKind.image, MediaCenter.visual), isTrue);
    expect(kindRelevantToCenter(MediaKind.video, MediaCenter.visual), isTrue);
    expect(kindRelevantToCenter(MediaKind.audio, MediaCenter.visual), isFalse);
    expect(kindRelevantToCenter(MediaKind.text, MediaCenter.visual), isFalse);
    expect(
        kindRelevantToCenter(MediaKind.design, MediaCenter.visual), isFalse);
    // 听觉：音频 + 双归属视频，其余无关。
    expect(kindRelevantToCenter(MediaKind.audio, MediaCenter.audio), isTrue);
    expect(kindRelevantToCenter(MediaKind.video, MediaCenter.audio), isTrue);
    expect(kindRelevantToCenter(MediaKind.image, MediaCenter.audio), isFalse);
    // 其它：文本/设计稿/工程 + 文档/网页（跨中心），图片/音频无关。
    expect(kindRelevantToCenter(MediaKind.text, MediaCenter.other), isTrue);
    expect(kindRelevantToCenter(MediaKind.office, MediaCenter.other), isTrue);
    expect(kindRelevantToCenter(MediaKind.office, MediaCenter.visual), isTrue);
    expect(kindRelevantToCenter(MediaKind.html, MediaCenter.other), isTrue);
    expect(kindRelevantToCenter(MediaKind.image, MediaCenter.other), isFalse);
    expect(kindRelevantToCenter(MediaKind.audio, MediaCenter.other), isFalse);
    // 格式层更细：文档按扩展名精确分，视频/网页两边都算。
    expect(extRelevantToCenter('pptx', MediaCenter.visual), isTrue);
    expect(extRelevantToCenter('pptx', MediaCenter.other), isFalse);
    expect(extRelevantToCenter('xlsx', MediaCenter.other), isTrue);
    expect(extRelevantToCenter('xlsx', MediaCenter.visual), isFalse);
    expect(extRelevantToCenter('mp4', MediaCenter.audio), isTrue);
    expect(extRelevantToCenter('html', MediaCenter.visual), isTrue);
    expect(extRelevantToCenter('html', MediaCenter.other), isTrue);
    expect(extRelevantToCenter('mp3', MediaCenter.visual), isFalse);
  });

  testWidgets('切分类清无关格式勾选，相关保留；分类内不许新勾无关', (tester) async {
    final lib = Library(ThumbEngine())..page = 'all';
    addTearDown(lib.dispose);
    lib.toggleFilterExt('jpg');
    lib.toggleFilterExt('mp3');
    lib.toggleFilterExt('mp4');
    lib.toggleFilterExt('pptx');
    expect(lib.filterExts, {'jpg', 'mp3', 'mp4', 'pptx'});

    // 进视觉：mp3 无关清掉，其余相关保留。
    lib.setPage('center:visual');
    expect(lib.filterExts, {'jpg', 'mp4', 'pptx'});
    // 分类内新勾无关格式被守住，撤勾相关放行。
    lib.toggleFilterExt('flac');
    expect(lib.filterExts, {'jpg', 'mp4', 'pptx'});
    lib.toggleFilterExt('jpg');
    expect(lib.filterExts, {'mp4', 'pptx'});

    // 切听觉：pptx 清掉，双归属 mp4 保留。
    lib.setPage('center:audio');
    expect(lib.filterExts, {'mp4'});
    // 无关类型开关守住，相关可开关。
    lib.toggleKindInView(MediaKind.image);
    expect(lib.viewHiddenKindCount, 0);
    lib.toggleKindInView(MediaKind.audio);
    expect(lib.viewHiddenKindCount, 1);
    // 离开分类去普通页不清勾选。
    lib.setPage('all');
    expect(lib.filterExts, {'mp4'});
    await tester.pump(const Duration(seconds: 1));
  });

  test('WMV/FLV 旧 kind 重分类：移出其它进视频', () {
    // 旧索引/旧会话结论 kind=other，构造时按当前分类表归一。
    final wmv = _item('old.wmv');
    final flv = _item('old.flv');
    expect(wmv.kind, MediaKind.video);
    expect(flv.kind, MediaKind.video);
    expect(centerOf(wmv), MediaCenter.visual);
    expect(groupOf(wmv), MediaGroup.video);

    // 已在内存的旧条目（热重载没重建）：合并时 reclassify 移出其它。
    final stale = _item('stale.wmv')..kind = MediaKind.other;
    expect(centerOf(stale), MediaCenter.other);
    expect(groupOf(stale), MediaGroup.misc);
    final rev = stale.revision;
    expect(stale.reclassify(), isTrue);
    expect(stale.kind, MediaKind.video);
    expect(centerOf(stale), MediaCenter.visual);
    expect(groupOf(stale), MediaGroup.video);
    expect(stale.revision, greaterThan(rev), reason: '缩略图按视频帧重取');
    expect(stale.reclassify(), isFalse, reason: '已是新结论不重复动');
  });

  testWidgets('类型菜单在视觉分类：无关行禁用点不动，相关可勾', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine())..page = 'center:visual';
    addTearDown(lib.dispose);
    lib.items = [
      _item('a.jpg'),
      _item('b.mp3'),
      _item('c.mp4'),
      _item('d.wmv'),
    ];
    final ctrl = TextEditingController();
    final focus = FocusNode();
    addTearDown(ctrl.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: lib,
          builder: (context, _) => Toolbar(
            lib: lib,
            searchCtrl: ctrl,
            searchFocus: focus,
            showInspector: false,
            onToggleInspector: () {},
            onSearchChanged: (_) {},
            onBack: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.text('类型'));
    await tester.pumpAndSettle();
    expect(find.text('只勾「视觉」内的类型'), findsOneWidget);
    expect(find.text('不在视觉'), findsWidgets);
    // 点无关的音频：状态纹丝不动。
    await tester.tap(find.text('音频'));
    await tester.pumpAndSettle();
    expect(lib.viewHiddenKindCount, 0);
    expect(lib.isKindShownHere(MediaKind.audio), isTrue);
    // 点相关的图片：真开关。
    await tester.tap(find.text('图片'));
    await tester.pumpAndSettle();
    expect(lib.viewHiddenKindCount, 1);
    expect(lib.isKindShownHere(MediaKind.image), isFalse);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/category_type_sync.png'));
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
  });
}
