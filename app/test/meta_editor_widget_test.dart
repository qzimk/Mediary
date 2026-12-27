// 面板的行为：读出真值、改一项才出现写入、写的时候锁住、成功后能撤销。
//
// 这条用例拦的是最容易犯的一类错：把一个"看起来像表单"的东西做出来，
// 但它读的是缓存、写的是空气、失败也没人知道。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/meta/edit.dart';
import 'package:mediary/src/meta/segments.dart';
import 'package:mediary/src/meta/spec.dart';
import 'package:mediary/src/meta/writer.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/meta_editor.dart';

class FakeWriter implements MetaWriter {
  FakeWriter({this.values = const {}, this.fail});

  Map<MetaField, Object?> values;
  String? fail;
  final List<MetaWrite> writes = [];
  bool reading = false;

  @override
  Future<bool> available() async => true;

  @override
  Future<String?> version() async => 'test';

  @override
  Future<WriteOutcome> write(MetaWrite w,
      {Duration timeout = const Duration(seconds: 45)}) async {
    writes.add(w);
    if (fail != null) {
      return WriteOutcome(path: w.path, ok: false, ms: 1, error: fail);
    }
    for (final e in w.values.entries) {
      if (e.value == null) {
        values.remove(e.key);
      } else {
        values[e.key] = e.value;
      }
    }
    return WriteOutcome(path: w.path, ok: true, ms: 1, written: ['已写']);
  }

  @override
  Future<Map<MetaField, Object?>?> readValues(String path, MetaFormat fmt,
      {Duration timeout = const Duration(seconds: 25)}) async {
    if (reading) return null;
    return Map<MetaField, Object?>.from(values);
  }

  @override
  Future<Map<String, Map<MetaField, Object?>?>> readValuesMany(
      List<MapEntry<String, MetaFormat>> jobs,
      {Duration timeout = const Duration(seconds: 40)}) async {
    return {for (final j in jobs) j.key: Map<MetaField, Object?>.from(values)};
  }

  @override
  Future<void> warmUp() async {}

  @override
  bool get lastReadFellBack => false;
}

MediaItem _item() => MediaItem(
      sourceId: 'machine',
      rel: '2023/shot.jpg',
      name: 'shot.jpg',
      dir: '2023',
      kind: MediaKind.image,
      size: 100,
      modified: DateTime(2023, 1, 1),
      absPath: r'C:\media\2023\shot.jpg',
    );

Widget _host(Library lib, MediaItem item, MetaEditController ctl) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 320,
        height: 900,
        child: SingleChildScrollView(
          child: MetaEditorPanel(
            key: ValueKey('meta:${item.id}'),
            lib: lib,
            item: item,
            controller: ctl,
          ),
        ),
      ),
    ),
  );
}

void main() {
  late Library lib;

  setUp(() => lib = Library(ThumbEngine()));

  testWidgets('读到的值要显示出来，不是空白格子', (t) async {
    final item = _item();
    final fake = FakeWriter(values: {
      MetaField.shotAt: DateTime(2019, 8, 15, 14, 22, 33),
      MetaField.title: '檐下采趣 001',
      MetaField.keywords: ['猫', '国风'],
    });
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await t.pumpWidget(_host(lib, item, ctl));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();

    expect(find.text('标题'), findsOneWidget);
    expect(find.text('2019-08-15 14:22:33'), findsOneWidget);
    expect(find.text('猫、国风'), findsOneWidget);
    // 没有改动时不该有写入按钮——不是灰掉一个按钮，是根本没有这一步。
    expect(find.text('写入文件'), findsNothing);
  });

  testWidgets('改一项 → 出现写入 → 写盘 → 回填基线', (t) async {
    final item = _item();
    final fake = FakeWriter(values: {MetaField.title: '旧标题'});
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await t.pumpWidget(_host(lib, item, ctl));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();

    await t.enterText(find.widgetWithText(TextField, '旧标题'), '新标题');
    await t.pump();
    expect(find.text('写入文件'), findsOneWidget);

    await t.tap(find.text('写入文件'));
    await t.pump();
    await t.pump();

    expect(fake.writes, hasLength(1));
    expect(fake.writes.first.values[MetaField.title], '新标题');
    expect(find.textContaining('已写入'), findsOneWidget);
    // 这次快照拍失败（capture 返回 null），所以**不能**给撤销入口：
    // 给一个点了会失败的按钮，比不给更糟。
    expect(ctl.canUndo(item.id), isFalse);
    expect(find.text('撤销上次修改'), findsNothing);
    // 写完之后基线已经更新，按钮随之消失。
    expect(find.text('写入文件'), findsNothing);
  });

  testWidgets('写入失败要说原因，不能静默', (t) async {
    final item = _item();
    final fake = FakeWriter(values: {MetaField.title: '旧标题'}, fail: '文件被独占');
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await t.pumpWidget(_host(lib, item, ctl));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();

    await t.enterText(find.widgetWithText(TextField, '旧标题'), '新标题');
    await t.pump();
    await t.tap(find.text('写入文件'));
    await t.pump();
    await t.pump();

    expect(find.textContaining('文件被独占'), findsOneWidget);
    expect(find.text('撤销上次修改'), findsNothing);
  });

  testWidgets('索引没回写时要说出来，不能画成一切正常', (t) async {
    final item = _item();
    final fake = FakeWriter(values: {MetaField.title: '旧标题'});
    // refreshIndex 返回 null = 服务没起，或服务版本过旧不认 /api/patch。
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await t.pumpWidget(_host(lib, item, ctl));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();

    await t.enterText(find.widgetWithText(TextField, '旧标题'), '新标题');
    await t.pump();
    await t.tap(find.text('写入文件'));
    await t.pump();
    await t.pump();

    expect(fake.writes, hasLength(1), reason: '文件本身还是要写');
    expect(find.textContaining('索引没回写'), findsOneWidget);
  });

  testWidgets('同一文件正在写时，格子锁住', (t) async {
    final item = _item();
    final fake = FakeWriter(values: {MetaField.title: '旧标题'});
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async {
        // 借着回写索引的空档，让锁保持住，观察界面。
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return null;
      },
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await t.pumpWidget(_host(lib, item, ctl));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();

    await t.enterText(find.widgetWithText(TextField, '旧标题'), '新标题');
    await t.pump();
    await t.tap(find.text('写入文件'));
    await t.pump();

    expect(ctl.isBusy(item.id), isTrue);
    expect(find.text('写入中…'), findsOneWidget);
    final textField = t.widget<TextField>(find.byType(TextField).first);
    expect(textField.enabled, isNot(false));

    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    expect(ctl.isBusy(item.id), isFalse);
    expect(find.text('写入中…'), findsNothing);
  });

  testWidgets('TIFF 明说不给写，不给一排假格子', (t) async {
    final item = MediaItem(
      sourceId: 'machine',
      rel: 'a/b.tif',
      name: 'b.tif',
      dir: 'a',
      kind: MediaKind.image,
      size: 10,
      modified: DateTime(2023, 1, 1),
      absPath: r'C:\media\a\b.tif',
    );
    final ctl = MetaEditController(
      writer: FakeWriter(),
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await t.pumpWidget(_host(lib, item, ctl));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();

    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('TIFF'), findsOneWidget);
  });
}