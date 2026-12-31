import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';

void main() {
  MediaItem img(String name, String dir, {String? dhash, String? camera}) =>
      MediaItem(
        sourceId: 'test',
        rel: '$dir/$name',
        name: name,
        dir: dir,
        kind: MediaKind.image,
        size: 1,
        modified: DateTime(2026, 1, 1),
        dhash: dhash,
        camera: camera,
      );

  Library seeded() {
    final lib = Library(ThumbEngine());
    lib.items = [
      img('a.jpg', 'd1', dhash: '0000000000000000', camera: 'CamX'),
      img('b.jpg', 'd1'),
      img('c.jpg', 'd2', dhash: '0000000000000001'),
      img('e.jpg', 'd3', camera: 'CamX'),
      img('f.jpg', 'd4'),
    ];
    return lib;
  }

  test('相似文件：指纹/设备强信号在前，通用兜底在后', () {
    final lib = seeded();
    final sim = lib.similarFor(lib.items.first);
    final names = [for (final e in sim) e.$1.name];
    expect(names, contains('c.jpg'), reason: '指纹距离 1 应推荐');
    expect(names, contains('e.jpg'), reason: '同拍摄设备应推荐');
    // f 无强信号，靠同格式兜底进榜且排最后（全格式都有出口）。
    expect(names.last, 'f.jpg');
    expect(names, isNot(contains('a.jpg')), reason: '不推荐自己');
    lib.dispose();
  });

  test('相似文件推广到所有格式：文档/设计稿/工程/电子书/文本都有出口', () {
    MediaItem it(String name, MediaKind kind, String dir,
            {int size = 1000, DateTime? when}) =>
        MediaItem(
          sourceId: 'test',
          rel: '$dir/$name',
          name: name,
          dir: dir,
          kind: kind,
          size: size,
          modified: when ?? DateTime(2026, 1, 1),
        );
    final lib = Library(ThumbEngine());
    lib.items = [
      it('项目方案终稿.docx', MediaKind.office, 'docs'),
      it('项目方案初稿.docx', MediaKind.office, 'docs'),
      it('海报.psd', MediaKind.design, 'art'),
      it('海报2.psd', MediaKind.design, 'art2'),
      it('工程.prproj', MediaKind.project, 'proj'),
      it('工程备份.prproj', MediaKind.project, 'bak'),
      it('小说.epub', MediaKind.office, 'books'),
      it('散文.epub', MediaKind.office, 'books2'),
      it('笔记.txt', MediaKind.text, 'notes'),
      it('日记.txt', MediaKind.text, 'notes2'),
      it('孤本.xyz', MediaKind.binary, 'misc'),
    ];
    for (final item in lib.items) {
      final sim = lib.similarFor(item);
      if (item.name == '孤本.xyz') {
        expect(sim, isEmpty, reason: '全库独一份无候选，空态文案兜底');
      } else {
        expect(sim, isNotEmpty, reason: '${item.name} 应有相似出口');
        expect(sim.first.$1.id, isNot(item.id));
      }
    }
    // 文件名相近排同格式兜底前。
    final doc = lib.similarFor(lib.items.first);
    expect(doc.first.$1.name, '项目方案初稿.docx');
    expect(doc.first.$2, '文件名相近');
    lib.dispose();
  });

  test('同目录/相似跳转逐级回退到最开始，返回键整合', () {
    final lib = seeded();
    final a = lib.items[0], b = lib.items[1], c = lib.items[2];
    lib.select(a, list: lib.items);
    lib.inspectorJumpTo(b);
    lib.inspectorJumpTo(c);
    expect(lib.selectedItem?.id, c.id);
    expect(lib.canGoBack, isTrue);
    expect(lib.goBack(), isTrue);
    expect(lib.selectedItem?.id, b.id);
    expect(lib.goBack(), isTrue);
    expect(lib.selectedItem?.id, a.id, reason: '应回到最开始的文件');
    expect(lib.inspectorBack, isEmpty);
    lib.dispose();
  });

  test('跳回栈内文件截断不叠深；已删文件跳过', () {
    final lib = seeded();
    final a = lib.items[0], b = lib.items[1], c = lib.items[2];
    lib.select(a, list: lib.items);
    lib.inspectorJumpTo(b);
    lib.inspectorJumpTo(c);
    lib.inspectorJumpTo(a); // 回到起点，栈截断
    expect(lib.inspectorBack, isEmpty);
    lib.inspectorJumpTo(b);
    lib.items = lib.items.where((e) => e.id != a.id).toList();
    expect(lib.inspectorBackPop(), isFalse, reason: '起点已删应清栈不硬造');
    lib.dispose();
  });

  testWidgets('胶片格 58px：应用图标与左上文字不重合', (tester) async {
    final item = MediaItem(
      sourceId: 'test',
      rel: 'd/x.pptx',
      name: 'x.pptx',
      dir: 'd',
      kind: MediaKind.office,
      size: 1,
      modified: DateTime(2026, 1, 1),
    );
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              width: 58 * 3 + 16,
              height: 58,
              child: Row(children: [
                SizedBox(width: 58, height: 58, child: BundledAppIcon(item: item)),
                const SizedBox(width: 8),
                SizedBox(
                  width: 58,
                  height: 58,
                  child: AppIconFace(
                    ext: 'pptx',
                    icon: Container(color: Colors.orange),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 58,
                  height: 58,
                  child: AppIconFace(
                    ext: 'docx',
                    icon: Container(color: Colors.blue),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    final cellRect = tester.getRect(find.byType(BundledAppIcon));
    final textRect = tester.getRect(find.text('PPTX').first).shift(-cellRect.topLeft);
    // 分界版式：文字独占顶部 16px 条带，图标在分界线以下，文字底边
    // 必须在条带内（细则见 placeholder_test 多尺寸零重合）。
    expect(textRect.bottom, lessThan(58 * 0.32),
        reason: '左上文字底边压进图标区: $textRect');
    expect(textRect.left, lessThan(58 * 0.32));

    await expectLater(
        find.byKey(key), matchesGoldenFile('goldens/smallcard-icon.png'));
  });
}
