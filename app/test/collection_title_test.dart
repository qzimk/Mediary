import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/collections.dart';

void main() {
  testWidgets('集合内层标题栏固定，滚动封面墙时不跟着跑', (tester) async {
    tester.view.physicalSize = const Size(1000, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine())
      ..page = 'collections'
      ..collectionsTab = 'manual';
    addTearDown(lib.dispose);
    lib.manualCollections = [
      for (var i = 0; i < 30; i++)
        ManualCollection(id: 'm$i', name: '集合 $i'),
    ];
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      home: Scaffold(
        backgroundColor: Pal.bg,
        body: ListenableBuilder(
          listenable: lib,
          builder: (_, __) => CollectionsPage(
              lib: lib, thumbs: ThumbEngine(), onOpen: (_) {}),
        ),
      ),
    ));
    await tester.pump();
    // 集合后台构建：等真卡片出来再量，不拿计算中空态糊弄。
    for (var i = 0; i < 40 && find.text('集合 0').evaluate().isEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('集合 0'), findsOneWidget);
    final tab = find.textContaining('手动集合');
    expect(tab, findsWidgets);
    final before = tester.getRect(tab.first);
    // 上净距：标题行顶 4（工具栏底 8 合计 12）；行高 30。
    expect(before.top, lessThanOrEqualTo(16));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final after = tester.getRect(tab.first);
    expect(after, before, reason: '内层标题栏不可被滚动');
    expect(find.text('新建手动集合'), findsOneWidget);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/collection_title.png'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
  });
}
