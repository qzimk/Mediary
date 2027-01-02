// 批量元数据编辑页的行为验收。
//
// 拦的是最容易出现的「假动作」：不可写条目给个灰复选框、失败静默、进度假、
// 撤销承诺一个点了会失败的按钮。写入端复用 MetaEditController 的可替换 writer，
// 不碰真实磁盘、不起真实 exiftool。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/meta/edit.dart';
import 'package:mediary/src/meta/segments.dart';
import 'package:mediary/src/meta/suggest.dart';
import 'package:mediary/src/meta/spec.dart';
import 'package:mediary/src/meta/writer.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/perf/tasks.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/batch_meta.dart';
import 'package:mediary/src/ui/thumb_pace.dart';

class FakeWriter implements MetaWriter {
  FakeWriter({Map<MetaField, Object?>? values, this.failWhen})
      : values = values ?? {};

  Map<MetaField, Object?> values;
  /// 按写入请求挑失败的那一条；返回原因字符串即失败。
  final String? Function(MetaWrite w)? failWhen;
  final List<MetaWrite> writes = [];

  @override
  Future<bool> available() async => true;

  @override
  Future<String?> version() async => 'test';

  @override
  Future<WriteOutcome> write(MetaWrite w,
      {Duration timeout = const Duration(seconds: 45)}) async {
    writes.add(w);
    final fail = failWhen?.call(w);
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

MediaItem _item(
  String name, {
  String? absPath,
  String? rel,
  int size = 100,
  bool cloudPlaceholder = false,
}) =>
    MediaItem(
      sourceId: 'machine',
      rel: rel ?? 'a/$name',
      name: name,
      dir: 'a',
      kind: MediaKind.image,
      size: size,
      modified: DateTime(2023, 1, 1),
      absPath: absPath,
      cloudPlaceholder: cloudPlaceholder,
    );

Library _lib(List<MediaItem> items) {
  final lib = Library(ThumbEngine());
  lib.items = List<MediaItem>.from(items);
  lib.batchSelectionIds = [for (final i in items) i.id];
  return lib;
}

Widget _host(Library lib, MetaEditController ctl, {SuggestResolver? resolver}) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 1000,
          height: 900,
          child: BatchEditPage(
              lib: lib, thumbs: ThumbEngine(), controller: ctl, suggestResolver: resolver),
        ),
      ),
    );

/// 记下哪些 id 仍可撤销、拦掉真实 undo 的快照还原，只验证「撤销本批」挑的是谁。
class SpyCtl extends MetaEditController {
  SpyCtl({required Set<String> undoable, required FakeWriter writer})
      : _undoable = undoable,
          super(
            writer: writer,
            refreshIndex: (p) async => null,
            capture: (p, id) async => null,
            fileSize: (p) async => null,
          );

  final Set<String> _undoable;
  final List<String> undone = [];

  @override
  bool canUndo(String id) => _undoable.contains(id);

  @override
  Future<MetaEditResult> undo(MediaItem item) async {
    undone.add(item.id);
    return const MetaEditResult(ok: true, written: ['已还原']);
  }
}

Future<void> _pump(WidgetTester t, Library lib, MetaEditController ctl) async {
  TaskScheduler.instance.clearTasks();
  await t.binding.setSurfaceSize(const Size(1000, 900));
  await t.pumpWidget(_host(lib, ctl));
  await t.pump(const Duration(milliseconds: 50)); // ThumbPace 20ms 定时器走完
}

Future<void> _confirmCommit(WidgetTester t) async {
  await t.tap(find.text('提交 2 个文件'));
  await t.pump();
  await t.ensureVisible(find.text('确认写入'));
  await t.tap(find.text('确认写入'));
  await t.pumpAndSettle();
}

void main() {
  tearDown(() => ThumbPace.reset());
  testWidgets('不可写格式与不在索引内的条目不能勾，原因就地写明', (t) async {
    final a = _item('a.jpg', absPath: r'C:\media\a.jpg');
    final b = _item('b.gif', absPath: r'C:\media\b.gif');
    final c = _item('c.tif', absPath: r'C:\media\c.tif');
    final d = _item('d.jpg'); // absPath = null：不在本机索引里
    final lib = _lib([a, b, c, d]);
    final ctl = MetaEditController(
      writer: FakeWriter(),
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await _pump(t, lib, ctl);

    // 只有可写的 a 有一个可点复选框；其余三条连复选框都不出现，不是灰掉。
    expect(find.byType(Checkbox), findsOneWidget);
    expect(find.textContaining('不认识的格式'), findsAtLeastNWidgets(1));
    expect(find.textContaining('TIFF'), findsAtLeastNWidgets(1));
    expect(find.textContaining('本机索引'), findsAtLeastNWidgets(1));

    final box = t.widget<Checkbox>(find.byType(Checkbox));
    expect(box.value, isTrue);
    ThumbPace.reset(); // 缩略图节流定时器不带出测试
  });

  testWidgets('云端占位预检报数报下载量，确认卡明示不写入不下载', (t) async {
    final a = _item('a.jpg', absPath: r'C:\media\a.jpg');
    // 占位条目在索引里、内容在云端：absPath 为空不是「不在索引」。
    final p1 = _item('p1.jpg', size: 3 * 1024 * 1024, cloudPlaceholder: true);
    final p2 = _item('p2.jpg', size: 1 * 1024 * 1024, cloudPlaceholder: true);
    final lib = _lib([a, p1, p2]);
    final fake = FakeWriter(values: {});
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await _pump(t, lib, ctl);

    // 只有本地 a 可勾；占位不给复选框，原因就地写明且不误报不在索引。
    expect(find.byType(Checkbox), findsOneWidget);
    expect(find.textContaining('云端占位，内容不在本机'), findsAtLeastNWidgets(1));
    expect(find.textContaining('不在本机索引里'), findsNothing);
    // 预检报占位数与将触发的下载量（3 MB + 1 MB）。
    expect(find.textContaining('云端占位，跳过'), findsOneWidget);
    expect(find.textContaining('2 个 · 内容共 4 MB，写入需先下载'), findsOneWidget);

    await t.enterText(find.byKey(const ValueKey('batch:title')), '新标题');
    await t.pump();
    await t.tap(find.text('提交 1 个文件'));
    await t.pump();
    // 确认卡把占位账摊开：不写入、不触发下载。
    expect(find.textContaining('本批不写入、不触发下载'), findsOneWidget);

    await t.ensureVisible(find.text('确认写入'));
    await t.tap(find.text('确认写入'));
    await t.pumpAndSettle();
    // 只写本地那一个，占位零写入、零下载动作。
    expect(fake.writes, hasLength(1));
    expect(fake.writes.single.path, endsWith('a.jpg'));
    ThumbPace.reset();
  });

  testWidgets('提交只走 apply，一个文件写一次', (t) async {
    final a = _item('a.jpg', absPath: r'C:\media\a.jpg');
    final b = _item('b.jpg', absPath: r'C:\media\b.jpg');
    final lib = _lib([a, b]);
    final fake = FakeWriter(values: {});
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await _pump(t, lib, ctl);

    await t.enterText(find.byKey(const ValueKey('batch:title')), '新标题');
    await t.pump();

    await _confirmCommit(t);

    expect(fake.writes, hasLength(2), reason: '两个文件各一次写入，不多起进程');
    expect(fake.writes[0].values[MetaField.title], '新标题');
    expect(fake.writes[1].values[MetaField.title], '新标题');
    expect(fake.writes[0].path, isNot(fake.writes[1].path));
    expect(find.textContaining('已写入'), findsNWidgets(2));
  });

  testWidgets('单项失败原因就地显示，汇总列出失败项', (t) async {
    final a = _item('a.jpg', absPath: r'C:\media\a.jpg');
    final b = _item('b.jpg', absPath: r'C:\media\b.jpg');
    final lib = _lib([a, b]);
    final fake = FakeWriter(
      failWhen: (w) => w.path.endsWith('b.jpg') ? '文件被独占' : null,
    );
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await _pump(t, lib, ctl);

    await t.enterText(find.byKey(const ValueKey('batch:title')), '新标题');
    await t.pump();
    await _confirmCommit(t);

    expect(fake.writes, hasLength(2));
    expect(find.textContaining('文件被独占'), findsAtLeastNWidgets(1));
    expect(find.textContaining('成功 1 · 失败 1'), findsOneWidget);
  });

  testWidgets('写入中不能重复提交，第二张不会被二次起写', (t) async {
    final a = _item('a.jpg', absPath: r'C:\media\a.jpg');
    final b = _item('b.jpg', absPath: r'C:\media\b.jpg');
    final lib = _lib([a, b]);
    final fake = FakeWriter();
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return null;
      },
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await _pump(t, lib, ctl);

    await t.enterText(find.byKey(const ValueKey('batch:title')), '新标题');
    await t.pump();
    await t.tap(find.text('提交 2 个文件'));
    await t.pump();
    await t.ensureVisible(find.text('确认写入'));
    await t.tap(find.text('确认写入'));
    await t.pump(const Duration(milliseconds: 100));

    expect(ctl.isBusy(a.id), isTrue);
    expect(fake.writes, hasLength(1), reason: '第一张还在写，第二张不该起第二次写入');

    final commit = find.text('提交 2 个文件');
    if (t.any(commit)) await t.tap(commit);
    await t.pump(const Duration(milliseconds: 100));
    expect(fake.writes, hasLength(1), reason: '写入中再点提交不能追加写入');

    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    expect(fake.writes, hasLength(2));
  });

  testWidgets('撤销本批只对仍可撤销的项生效', (t) async {
    final a = _item('a.jpg', absPath: r'C:\media\a.jpg');
    final b = _item('b.jpg', absPath: r'C:\media\b.jpg');
    final lib = _lib([a, b]);
    final fake = FakeWriter();
    final ctl = SpyCtl(undoable: {a.id}, writer: fake);
    await _pump(t, lib, ctl);

    await t.enterText(find.byKey(const ValueKey('batch:title')), '新标题');
    await t.pump();
    await _confirmCommit(t);

    // 只有 a 仍可撤销：按钮上写清数量，b 不在撤销范围内。
    expect(find.text('撤销本批（1 项可撤销）'), findsOneWidget);
    await t.tap(find.text('撤销本批（1 项可撤销）'));
    await t.pump();
    await t.pump();

    expect(ctl.undone, hasLength(1));
    expect(ctl.undone, [a.id]);
  });

  testWidgets('采用建议只填输入框，不触发写入，并留未写盘标记', (t) async {
    final a = _item('IMG_20190815_142233.jpg', absPath: r'C:\media\a.jpg');
    final lib = _lib([a]);
    final fake = FakeWriter(values: {});
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await _pump(t, lib, ctl);

    // 展开这一行，建议才被计算。
    await t.tap(find.byIcon(Icons.expand_more));
    await t.pump();

    final adopt = find.byKey(const ValueKey('suggest-adopt-shotAt-0'));
    expect(adopt, findsOneWidget);
    await t.tap(adopt);
    await t.pump();

    expect(fake.writes, isEmpty, reason: '采用建议不触发任何写入');
    final field = t.widget<TextField>(find.byKey(const ValueKey('batch:shotAt')));
    expect(field.controller?.text, '2019-08-15 14:22:33');
    expect(find.textContaining('建议填入，尚未写盘'), findsOneWidget);
  });

  testWidgets('疑似错区块只给证据，没有一键采用控件', (t) async {
    final a = _item('IMG_20190815_142233.jpg', absPath: r'C:\media\a.jpg');
    final lib = _lib([a]);
    final fake = FakeWriter(values: {MetaField.shotAt: DateTime(2020, 3, 3)});
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await _pump(t, lib, ctl);

    await t.tap(find.byIcon(Icons.expand_more));
    await t.pump();

    // 疑似错这一块不出现任何可一键采用的控件。
    expect(find.byKey(const ValueKey('suggest-adopt-shotAt-0')), findsNothing);
    expect(find.textContaining('与文件名时间疑似不一致'), findsOneWidget);
    expect(find.textContaining('当前值：2020-03-03 00:00:00'), findsOneWidget);
  });

  testWidgets('建议与页面文案不含百分比或分数字样', (t) async {
    final a = _item('IMG_20190815_142233.jpg', absPath: r'C:\media\a.jpg');
    final lib = _lib([a]);
    final fake = FakeWriter(values: {});
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await _pump(t, lib, ctl);

    await t.tap(find.byIcon(Icons.expand_more));
    await t.pump();

    final texts = t.widgetList<Text>(find.byType(Text)).map((w) => w.data ?? '').toList();
    expect(texts.any((x) => x.contains('%') || x.contains('百分号')), isFalse);
  });

  testWidgets('折叠的行不计算建议，只展开的行被调用', (t) async {
    final a = _item('IMG_20190815_142233.jpg', absPath: r'C:\media\a.jpg');
    final b = _item('IMG_20190816_091200.jpg', absPath: r'C:\media\b.jpg');
    final c = _item('IMG_20190817_100500.jpg', absPath: r'C:\media\c.jpg');
    final lib = _lib([a, b, c]);
    final calls = <String, int>{};
    List<MetaSuggestion> resolver(
      MediaItem item, {
      List<SuggestSibling> siblings = const [],
      Map<MetaField, Object?> current = const {},
      List<String> systemLabels = const [],
    }) {
      calls[item.name] = (calls[item.name] ?? 0) + 1;
      return suggestMetadata(
        item,
        siblings: siblings,
        current: current,
        systemLabels: systemLabels,
      );
    }
    final fake = FakeWriter(values: {});
    final ctl = MetaEditController(
      writer: fake,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );
    await t.pumpWidget(_host(lib, ctl, resolver: resolver));
    await t.pump();

    // 只展开第一行；另外两行折叠着，建议内核一次都不该被调用。
    await t.tap(find.byIcon(Icons.expand_more).first);
    await t.pump();

    expect(calls[b.name] ?? 0, 0, reason: '折叠行不应计算建议');
    expect(calls[c.name] ?? 0, 0, reason: '折叠行不应计算建议');
    expect(calls[a.name] ?? 0, greaterThan(0));
    ThumbPace.reset();
  });
}
