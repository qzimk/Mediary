// 信息栏可用性行（0.4 状态可见第二步，设计文档 §4/§9）：
// 云端占位条目在「本机位置」卡状态行显示真实可用性（内容在远端、
// 打开时拉取 / 本次会话已取回），本地条目不误标、仍标缺数据。
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/file_panel.dart';

MediaItem _item({bool cloud = false, bool fetched = false}) {
  final it = MediaItem(
    sourceId: cloud ? 'webdav-1' : 'machine',
    rel: 'docs/记录.txt',
    name: '记录.txt',
    dir: 'docs',
    kind: MediaKind.text,
    size: 2048,
    modified: DateTime(2027),
    cloudPlaceholder: cloud,
    cloudEntryId: cloud ? 'docs/记录.txt' : null,
  );
  if (fetched) it.demoBytes = Uint8List.fromList([1, 2, 3]);
  return it;
}

Future<void> _pumpPanel(WidgetTester tester, MediaItem item) async {
  final lib = Library(ThumbEngine());
  addTearDown(lib.dispose);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: mediaryTheme(),
    home: Scaffold(
      backgroundColor: Pal.bg,
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 320,
          height: 900,
          child: FileInfoPanel(
            lib: lib,
            thumbs: ThumbEngine(),
            item: item,
            onRelatedTap: (_) {},
          ),
        ),
      ),
    ),
  ));
  await tester.pump(const Duration(seconds: 9));
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('云端占位未取回：可用性行明说内容在远端', (tester) async {
    await _pumpPanel(tester, _item(cloud: true));
    expect(find.text('云端占位 · 内容在远端，打开时拉取'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsWidgets);
    expect(find.text('需要 文件存在性检查 数据'), findsNothing);
  });

  testWidgets('云端占位已取回：可用性行明说只活本次会话', (tester) async {
    await _pumpPanel(tester, _item(cloud: true, fetched: true));
    expect(find.text('云端占位 · 本次会话已取回'), findsOneWidget);
    expect(find.text('云端占位 · 内容在远端，打开时拉取'), findsNothing);
  });

  testWidgets('本地条目不误标云端，仍标缺文件存在性检查数据', (tester) async {
    await _pumpPanel(tester, _item());
    expect(find.text('需要 文件存在性检查 数据'), findsOneWidget);
    expect(find.textContaining('云端占位'), findsNothing);
  });
}
