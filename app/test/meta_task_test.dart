// 元数据写入接入调度器后的任务可观察性验证。
//
// 这里只盯一件事：每次 apply / undo 都在调度器里落成一条可观察任务，状态按
// 入队 → 执行 → 终态推进，失败带原文，同一文件不并发。不碰真实 exiftool
// 进程（写入用可控假引擎），撤销用临时文件 + 段快照。

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/meta/edit.dart';
import 'package:mediary/src/meta/segments.dart';
import 'package:mediary/src/meta/spec.dart';
import 'package:mediary/src/meta/task_source.dart';
import 'package:mediary/src/meta/writer.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/perf/tasks.dart';
import 'package:mediary/src/ui/settings.dart';

MediaItem _item({
  String name = 'a.jpg',
  String? absPath = r'C:\tmp\a.jpg',
  bool cloudPlaceholder = false,
}) {
  return MediaItem(
    sourceId: 'machine',
    rel: 'a/$name',
    name: name,
    dir: 'a',
    kind: MediaKind.image,
    size: 100,
    modified: DateTime(2020, 1, 1),
    absPath: absPath,
    cloudPlaceholder: cloudPlaceholder,
  );
}

/// 可控假引擎：写入卡在 [gate] 上，直到测试放行。不用 sleep 造并发——
/// 并发与否靠 gate 有没有开、write 被调了几次来断言。
class _GateWriter implements MetaWriter {
  _GateWriter({this.failError});

  final Completer<void> gate = Completer<void>();
  final List<MetaWrite> writes = [];
  final String? failError;
  bool writeStarted = false;

  @override
  Future<bool> available() async => true;

  @override
  Future<String?> version() async => 'test';

  @override
  Future<WriteOutcome> write(MetaWrite w,
      {Duration timeout = const Duration(seconds: 45)}) async {
    writes.add(w);
    writeStarted = true;
    await gate.future;
    if (failError != null) {
      return WriteOutcome(path: w.path, ok: false, ms: 1, error: failError);
    }
    return WriteOutcome(path: w.path, ok: true, ms: 1, written: ['已写']);
  }

  @override
  Future<Map<MetaField, Object?>?> readValues(String path, MetaFormat fmt,
          {Duration timeout = const Duration(seconds: 25)}) async =>
      <MetaField, Object?>{};

  @override
  Future<Map<String, Map<MetaField, Object?>?>> readValuesMany(
          List<MapEntry<String, MetaFormat>> jobs,
          {Duration timeout = const Duration(seconds: 40)}) async =>
      {for (final j in jobs) j.key: const <MetaField, Object?>{}};

  @override
  Future<void> warmUp() async {}

  @override
  bool get lastReadFellBack => false;
}

MetaEditController _ctl(MetaWriter writer, {String? snapshotRoot}) =>
    MetaEditController(
      writer: writer,
      snapshotRoot: snapshotRoot,
      refreshIndex: (p) async => null,
      capture: (p, id) async => null,
      fileSize: (p) async => null,
    );

/// 把事件循环推几轮，让调度器里的微任务跑到「已开始执行」那一态。
Future<void> _flush() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

TaskRecord _recordFor(String fileName) {
  final hits = TaskScheduler.instance.taskSnapshot
      .where((r) => r.fileName == fileName)
      .toList();
  expect(hits, isNotEmpty, reason: '应该已经为 $fileName 建了任务记录');
  return hits.last;
}

void main() {
  test('apply 产生任务：queued → running → ok，完成后仍能读到', () async {
    final w1 = _GateWriter();
    final c1 = _ctl(w1);
    final i1 = _item(name: 'one.jpg', absPath: r'C:\tmp\one.jpg');
    final pending1 = c1.apply(i1, {MetaField.title: '一号'});
    await _flush();

    final r1 = _recordFor('one.jpg');
    expect(r1.state, TaskState.running, reason: 'gate 还没开，第一条正在执行');
    expect(r1.startedAt, isNotNull);
    expect(r1.finishedAt, isNull);
    expect(r1.error, isNull);

    // 第二条（另一个文件）排在 bulk 单飞名额后面，先停在 queued。
    final w2 = _GateWriter();
    final c2 = _ctl(w2);
    final i2 = _item(name: 'two.jpg', absPath: r'C:\tmp\two.jpg');
    final pending2 = c2.apply(i2, {MetaField.title: '二号'});
    await _flush();
    final r2 = _recordFor('two.jpg');
    expect(r2.state, TaskState.queued, reason: 'bulk 单飞，第一条在跑时第二条只能排队');

    // 放行第一条：终态成功，记录不摘除。
    w1.gate.complete();
    final res1 = await pending1;
    expect(res1.ok, isTrue, reason: res1.error);
    expect(r1.state, TaskState.ok);
    expect(r1.finishedAt, isNotNull);

    final source = MetaTaskSource();
    final snap = source.snapshots.where((s) => s.fileName == 'one.jpg').toList();
    expect(snap, hasLength(1), reason: '完成后记录不能一结束就消失');
    expect(snap.first.state, TaskState.ok);
    expect(snap.first.elapsedNow(), isNotNull);

    // 再放行第二条，走完 queued → running → ok。
    w2.gate.complete();
    final res2 = await pending2;
    expect(res2.ok, isTrue, reason: res2.error);
    expect(r2.state, TaskState.ok);
  });

  test('失败时任务带 error 原文，而不是空字符串', () async {
    const reason = '文件被独占占用（errno 32）';
    final w = _GateWriter(failError: reason);
    w.gate.complete(); // 失败判定在放行之后，直接放行
    final c = _ctl(w);
    final item = _item(name: 'fail.jpg', absPath: r'C:\tmp\fail.jpg');

    final res = await c.apply(item, {MetaField.title: '改不动'});
    expect(res.ok, isFalse);
    expect(res.error, reason);

    final r = _recordFor('fail.jpg');
    expect(r.state, TaskState.failed);
    expect(r.error, isNotNull);
    expect(r.error, isNotEmpty);
    expect(r.error, reason, reason: '必须是失败原因原文，不许归一化');
    expect(r.finishedAt, isNotNull);
  });

  test('同一文件重复提交串行，不并发（可控 Completer，不用 sleep）', () async {
    final w = _GateWriter();
    final c = _ctl(w);
    final item = _item(name: 'lock.jpg', absPath: r'C:\tmp\lock.jpg');
    try {
      final first = c.apply(item, {MetaField.title: 'A'});
      // 等 bulk 档位的节流间隔定时器（40ms）放行；这里的等待只为让调度器轮到它，
      // 并发与否仍靠 gate 与 write 次数断言，不用 sleep 造并发。
      await Future.delayed(const Duration(milliseconds: 60));
      expect(w.writeStarted, isTrue);
      expect(w.writes, hasLength(1));

      // 第一条还卡在 gate 上：第二条被锁挡回，不进调度器、不开第二个写盘。
      final second = await c.apply(item, {MetaField.title: 'B'});
      expect(second.ok, isFalse);
      expect(second.error, contains('正在写入'));
      expect(w.writes, hasLength(1), reason: '同一文件不允许并发写');

      w.gate.complete();
      final res1 = await first;
      expect(res1.ok, isTrue, reason: res1.error);
      expect(w.writes, hasLength(1));

      // 锁释放后再提交，才轮到第二次写入。
      final third = await c.apply(item, {MetaField.title: 'C'});
      expect(third.ok, isTrue, reason: third.error);
      expect(w.writes, hasLength(2));
    } finally {
      // 断言失败也不能留孤儿任务占住 bulk 名额，否则后续用例会排队挂死。
      if (!w.gate.isCompleted) w.gate.complete();
    }
  });

  test('undo 同样产生一条任务', () async {
    final dir = await Directory.systemTemp.createTemp('mediary_task_undo_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final file = File('${dir.path}${Platform.pathSeparator}undo.jpg');
    await file.writeAsBytes(_tinyJpeg());

    final writer = _GateWriter()..gate.complete();
    final ctl = MetaEditController(
      writer: writer,
      snapshotRoot: '${dir.path}${Platform.pathSeparator}snap',
      refreshIndex: (p) async => null,
      fileSize: (p) async => null,
      // 用真实段快照：撤销要能回到字节级原样。
    );
    final item = _item(name: 'undo.jpg', absPath: file.path);

    final applied = await ctl.apply(item, {MetaField.title: '改过'});
    expect(applied.ok, isTrue, reason: applied.error);
    expect(ctl.canUndo(item.id), isTrue);

    final undone = await ctl.undo(item);
    expect(undone.ok, isTrue, reason: undone.error);

    final recs = TaskScheduler.instance.taskSnapshot
        .where((r) => r.fileName == 'undo.jpg')
        .toList();
    expect(recs, hasLength(2), reason: 'apply 与 undo 各一条任务');
    final undoRec = recs.last;
    expect(undoRec.label, '撤销上次修改');
    expect(undoRec.isTerminal, isTrue);
    expect(undoRec.state, TaskState.ok);
    expect(undoRec.finishedAt, isNotNull);
  });

  test('快照里只有确定状态，没有伪进度字段', () {
    final source = MetaTaskSource();
    for (final s in source.snapshots) {
      expect(() => s.stepText, returnsNormally);
      expect(s.state, isA<TaskState>());
    }
  });

  test('超时 → 重试中可见 → 用尽后失败，保留原文与重试次数', () async {
    TaskScheduler.instance.clearTasks();
    final w = _TimeoutWriter();
    final c = _ctl(w);
    final item = _item(name: 'retry.jpg', absPath: r'C:\tmp\retry.jpg');
    final pending = c.apply(item, {MetaField.title: '重试'});
    await Future.delayed(const Duration(milliseconds: 80));

    final r = _recordFor('retry.jpg');
    expect(r.state, TaskState.retrying, reason: '第一次超时后应进入重试段');
    expect(r.attempt, 2);
    expect(r.maxAttempts, 2);

    w.secondGate.complete();
    final res = await pending;
    expect(res.ok, isFalse);
    expect(r.state, TaskState.failed);
    expect(w.writes, hasLength(2), reason: '超时类失败应重写一次');
    expect(r.error, contains('写入超时'));
    expect(r.error, contains('已重试 1 次'));
  });

  test('非超时失败不重试，只写一次', () async {
    TaskScheduler.instance.clearTasks();
    const reason = '文件被独占（errno 32）';
    final w = _GateWriter(failError: reason)..gate.complete();
    final c = _ctl(w);
    final item = _item(name: 'locked.jpg', absPath: r'C:\tmp\locked.jpg');
    final res = await c.apply(item, {MetaField.title: '独占'});
    expect(res.ok, isFalse);
    expect(w.writes, hasLength(1), reason: '确定失败不重写');
    final r = _recordFor('locked.jpg');
    expect(r.state, TaskState.failed);
    expect(r.error, reason);
    expect(r.error, isNot(contains('已重试')));
  });

  test('父子任务：部分失败时父任务是部分失败，不能显示成功', () async {
    TaskScheduler.instance.clearTasks();
    final w = _BatchWriter({r'C:\tmp\b2.jpg'});
    final c = _ctl(w);
    final i1 = _item(name: 'b1.jpg', absPath: r'C:\tmp\b1.jpg');
    final i2 = _item(name: 'b2.jpg', absPath: r'C:\tmp\b2.jpg');
    final outcome = await c.runBatch(
      label: '写入：标题',
      items: [i1, i2],
      changes: {MetaField.title: 'x'},
    );
    expect(outcome.ok, 1);
    expect(outcome.failed, 1);
    expect(outcome.skipped, 0);

    final parent = TaskScheduler.instance.taskSnapshot
        .where((r) => r.fileName == '批量写入')
        .last;
    expect(parent.children, hasLength(2));
    expect(parent.okCount, 1);
    expect(parent.failedCount, 1);
    expect(parent.state, TaskState.partial);
    expect(parent.state, isNot(TaskState.ok));
  });

  test('父子任务：跳过子项计入跳过计数，不算失败', () async {
    TaskScheduler.instance.clearTasks();
    final w = _BatchWriter(const {});
    final c = _ctl(w);
    final i1 = _item(name: 's1.jpg', absPath: r'C:\tmp\s1.jpg');
    final i2 = _item(name: 's2.jpg', absPath: r'C:\tmp\s2.jpg');
    final outcome = await c.runBatch(
      label: '写入：标题',
      items: [i1],
      changes: {MetaField.title: 'x'},
      skipped: [MetaSkip(id: i2.id, name: 's2.jpg', reason: '格式不支持')],
    );
    expect(outcome.ok, 1);
    expect(outcome.failed, 0);
    expect(outcome.skipped, 1);

    final parent = TaskScheduler.instance.taskSnapshot
        .where((r) => r.fileName == '批量写入')
        .last;
    expect(parent.skippedCount, 1);
    expect(parent.children.where((c) => c.state == TaskState.skipped), hasLength(1));
    expect(parent.state, TaskState.ok, reason: '跳过不拖累成功态');
  });

  // 云端占位进批量写队列（2027-01-02 功能坡，表格批量栏核查）：计跳过
  // 不计失败，原因报占位本身，不误报「不在本机索引里」，且绝不触发写入
  // （不下载）。单条 apply 同口径在控制器层兜底，不只靠界面先问。
  test('云端占位批量写入计跳过不计失败，单条 apply 同口径拦截', () async {
    TaskScheduler.instance.clearTasks();
    final w = _BatchWriter(const {});
    final c = _ctl(w);
    final local = _item(name: 'local.jpg', absPath: r'C:\tmp\local.jpg');
    final cloud = _item(
        name: 'cloud.jpg', absPath: null, cloudPlaceholder: true);
    final outcome = await c.runBatch(
      label: '写入：标题',
      items: [local, cloud],
      changes: {MetaField.title: 'x'},
    );
    expect(outcome.ok, 1);
    expect(outcome.failed, 0, reason: '占位不写入是既定口径，不是失败');
    expect(outcome.skipped, 1);
    expect(w.writes, hasLength(1), reason: '占位不触发写入/下载');
    final parent = TaskScheduler.instance.taskSnapshot
        .where((r) => r.fileName == '批量写入')
        .last;
    final skippedChild =
        parent.children.where((c) => c.state == TaskState.skipped).single;
    expect(skippedChild.fileName, 'cloud.jpg');
    expect(skippedChild.skipReason, contains('云端占位'));
    expect(skippedChild.skipReason, isNot(contains('不在本机索引')));

    final single = await c.apply(cloud, {MetaField.title: 'y'});
    expect(single.ok, isFalse);
    expect(single.error, contains('云端占位'));
    expect(w.writes, hasLength(1), reason: '单条占位同样不触发写入');
  });

  test('批量子项在飞期间持有同一把按 id 的锁，结束后释放', () async {
    TaskScheduler.instance.clearTasks();
    final w = _GateWriter();
    final c = _ctl(w);
    final i1 = _item(name: 'lock1.jpg', absPath: r'C:\tmp\lock1.jpg');
    final i2 = _item(name: 'lock2.jpg', absPath: r'C:\tmp\lock2.jpg');
    final pending = c.runBatch(
      label: '写入：标题',
      items: [i1, i2],
      changes: {MetaField.title: 'x'},
    );
    await Future.delayed(const Duration(milliseconds: 80));

    expect(c.isBusy(i1.id), isTrue, reason: '批量第一个子项在飞期间应持锁');
    expect(w.writes, hasLength(1), reason: '第二张还没起写');

    w.gate.complete();
    final outcome = await pending;
    expect(outcome.ok, 2);
    expect(c.isBusy(i1.id), isFalse, reason: '终态后锁必须释放');
    expect(c.isBusy(i2.id), isFalse, reason: '终态后锁必须释放');
  });

  test('门面 runMetaBatch 委托注入控制器，不硬编码 instance', () async {
    TaskScheduler.instance.clearTasks();
    final w = _BatchWriter(const {});
    final c = _ctl(w);
    final i1 = _item(name: 'facade.jpg', absPath: r'C:\tmp\facade.jpg');
    final outcome = await runMetaBatch(
      label: '写入：标题',
      items: [i1],
      changes: {MetaField.title: 'x'},
      controller: c,
    );
    expect(outcome.ok, 1);
    expect(w.writes, hasLength(1), reason: '写入必须落到注入控制器的 writer 上');
  });

  test('记录淘汰：已结束超出 50 条按最旧淘汰', () async {
    TaskScheduler.instance.clearTasks();
    for (var i = 0; i < TaskScheduler.terminalRecordLimit + 1; i++) {
      TaskScheduler.instance.registerSkipped(
        label: '旧$i',
        fileName: 'old$i.jpg',
        itemKey: 'old$i',
        reason: '格式不支持',
      );
    }
    final snap = TaskScheduler.instance.taskSnapshot;
    expect(snap, hasLength(TaskScheduler.terminalRecordLimit));
    expect(snap.any((r) => r.fileName == 'old0.jpg'), isFalse,
        reason: '最旧的 old0 应被淘汰');
    expect(snap.any((r) => r.fileName == 'old50.jpg'), isTrue,
        reason: '最新的 old50 应保留');
  });

  test('记录淘汰：进行中的记录永不淘汰，即使超过上限', () async {
    TaskScheduler.instance.clearTasks();
    final w = _GateWriter();
    final c = _ctl(w);
    final pending = <Future<dynamic>>[];
    for (var i = 0; i < TaskScheduler.terminalRecordLimit + 1; i++) {
      final item = _item(name: 'inflight$i.jpg', absPath: r'C:\tmp\if$i.jpg');
      pending.add(c.apply(item, {MetaField.title: 'x'}));
    }
    await Future.delayed(const Duration(milliseconds: 120));
    final snap = TaskScheduler.instance.taskSnapshot;
    expect(snap, hasLength(TaskScheduler.terminalRecordLimit + 1),
        reason: '在飞记录全部保留');
    expect(snap.every((r) => r.inFlight), isTrue);

    w.gate.complete();
    await Future.wait(pending);
  });

  test('记录淘汰：父任务淘汰时其子项一起走，不留孤儿子项', () async {
    TaskScheduler.instance.clearTasks();
    final parent = TaskScheduler.instance.registerParent(
      label: '批量写入',
      fileName: '批量写入',
      itemKey: 'parent',
    );
    for (var i = 0; i < 2; i++) {
      TaskScheduler.instance.registerSkipped(
        label: '子$i',
        fileName: 'child$i.jpg',
        parentId: parent.id,
        itemKey: 'child$i',
        reason: '格式不支持',
      );
    }
    // 50 条更新的叶子已结束记录，把最旧的父组挤出去。
    for (var i = 0; i < TaskScheduler.terminalRecordLimit; i++) {
      TaskScheduler.instance.registerSkipped(
        label: '叶$i',
        fileName: 'leaf$i.jpg',
        itemKey: 'leaf$i',
        reason: '格式不支持',
      );
    }
    final snap = TaskScheduler.instance.taskSnapshot;
    expect(snap.any((r) => r.id == parent.id), isFalse, reason: '父任务应被淘汰');
    expect(snap.where((r) => r.parentId == parent.id), isEmpty,
        reason: '子项一并走，不留下孤儿子项');
    expect(snap, hasLength(TaskScheduler.terminalRecordLimit));
  });

  testWidgets('数值框：越界/非数字不落库且输入保留，改回合法值后生效', (t) async {
    MetaWriteConfig.setTimeoutSeconds(MetaWriteConfig.defaultTimeoutSeconds);
    MetaWriteConfig.setRetries(MetaWriteConfig.defaultRetries);

    await t.pumpWidget(const MaterialApp(home: Scaffold(body: MetaWriteGroup())));
    // 首渲染不得触发保存：偏好仍是默认值。
    expect(MetaWriteConfig.timeoutSeconds(), MetaWriteConfig.defaultTimeoutSeconds);
    expect(MetaWriteConfig.retries(), MetaWriteConfig.defaultRetries);

    final timeoutField = find.byType(TextField).first;

    // 越界值 1，回车提交。
    await t.enterText(timeoutField, '1');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(MetaWriteConfig.timeoutSeconds(), MetaWriteConfig.defaultTimeoutSeconds,
        reason: '越界值不落库');
    expect(find.textContaining('可用范围 3–120 秒'), findsOneWidget);
    expect(t.widget<TextField>(timeoutField).controller!.text, '1',
        reason: '输入内容保留，不回退不夹紧');

    // 非数字 abc，回车提交。
    await t.enterText(timeoutField, 'abc');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(MetaWriteConfig.timeoutSeconds(), MetaWriteConfig.defaultTimeoutSeconds,
        reason: '非数字不落库');
    expect(t.widget<TextField>(timeoutField).controller!.text, 'abc');

    // 改成合法值 30，回车提交后落库并显示「已生效」。
    await t.enterText(timeoutField, '30');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(MetaWriteConfig.timeoutSeconds(), 30);
    expect(find.text('已生效'), findsOneWidget);

    // 排空偏好落盘的防抖定时器，并复位默认值，不污染本机偏好。
    MetaWriteConfig.setTimeoutSeconds(MetaWriteConfig.defaultTimeoutSeconds);
    MetaWriteConfig.setRetries(MetaWriteConfig.defaultRetries);
    await t.pump(const Duration(milliseconds: 300));
  });

  testWidgets('数值框：失焦与回车走同一保存入口，越界都不落库', (t) async {
    MetaWriteConfig.setTimeoutSeconds(MetaWriteConfig.defaultTimeoutSeconds);
    MetaWriteConfig.setRetries(MetaWriteConfig.defaultRetries);

    await t.pumpWidget(const MaterialApp(home: Scaffold(body: MetaWriteGroup())));
    final fields = find.byType(TextField);

    // 重试次数：回车路径提交越界 9。
    await t.tap(fields.at(1));
    await t.enterText(fields.at(1), '9');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(MetaWriteConfig.retries(), MetaWriteConfig.defaultRetries,
        reason: '越界 9 不落库');
    expect(find.textContaining('可用范围 0–5 次'), findsOneWidget);

    // 超时阈值：不点回车，切到另一个输入框让焦点落下（失焦路径）提交越界 999。
    await t.tap(fields.at(0));
    await t.enterText(fields.at(0), '999');
    await t.tap(fields.at(1));
    await t.pump();
    expect(MetaWriteConfig.timeoutSeconds(), MetaWriteConfig.defaultTimeoutSeconds,
        reason: '失焦提交同样不落库');
    expect(find.textContaining('可用范围 3–120 秒'), findsOneWidget);

    // 排空偏好落盘的防抖定时器，并复位默认值，不污染本机偏好。
    MetaWriteConfig.setTimeoutSeconds(MetaWriteConfig.defaultTimeoutSeconds);
    MetaWriteConfig.setRetries(MetaWriteConfig.defaultRetries);
    await t.pump(const Duration(milliseconds: 300));
  });
}

/// 超时假引擎：第一次立即返回超时；第二次卡在 [secondGate] 上，
/// 供测试观察「重试中」这一中间态，放行后再返回超时。
class _TimeoutWriter implements MetaWriter {
  _TimeoutWriter();

  final List<MetaWrite> writes = [];
  final Completer<void> secondGate = Completer<void>();
  bool _first = true;

  @override
  Future<bool> available() async => true;

  @override
  Future<String?> version() async => 'test';

  @override
  Future<WriteOutcome> write(MetaWrite w,
      {Duration timeout = const Duration(seconds: 45)}) async {
    writes.add(w);
    if (_first) {
      _first = false;
      return WriteOutcome(
        path: w.path,
        ok: false,
        ms: 1,
        error: '写入超时（${timeout.inSeconds}s 没回来）',
      );
    }
    await secondGate.future;
    return WriteOutcome(
      path: w.path,
      ok: false,
      ms: 1,
      error: '写入超时（${timeout.inSeconds}s 没回来）',
    );
  }

  @override
  Future<Map<MetaField, Object?>?> readValues(String path, MetaFormat fmt,
          {Duration timeout = const Duration(seconds: 25)}) async =>
      <MetaField, Object?>{};

  @override
  Future<Map<String, Map<MetaField, Object?>?>> readValuesMany(
          List<MapEntry<String, MetaFormat>> jobs,
          {Duration timeout = const Duration(seconds: 40)}) async =>
      {for (final j in jobs) j.key: const <MetaField, Object?>{}};

  @override
  Future<void> warmUp() async {}

  @override
  bool get lastReadFellBack => false;
}

/// 批量假引擎：命中 [failPaths] 的路径返回非超时失败，其余成功。
class _BatchWriter implements MetaWriter {
  _BatchWriter(this.failPaths);

  final Set<String> failPaths;
  final List<MetaWrite> writes = [];

  @override
  Future<bool> available() async => true;

  @override
  Future<String?> version() async => 'test';

  @override
  Future<WriteOutcome> write(MetaWrite w,
      {Duration timeout = const Duration(seconds: 45)}) async {
    writes.add(w);
    await Future<void>.delayed(Duration.zero);
    final fail = failPaths.contains(w.path);
    return WriteOutcome(
      path: w.path,
      ok: !fail,
      ms: 1,
      error: fail ? '文件被独占（errno 32）' : null,
      written: fail ? const [] : const ['已写'],
    );
  }

  @override
  Future<Map<MetaField, Object?>?> readValues(String path, MetaFormat fmt,
          {Duration timeout = const Duration(seconds: 25)}) async =>
      <MetaField, Object?>{};

  @override
  Future<Map<String, Map<MetaField, Object?>?>> readValuesMany(
          List<MapEntry<String, MetaFormat>> jobs,
          {Duration timeout = const Duration(seconds: 40)}) async =>
      {for (final j in jobs) j.key: const <MetaField, Object?>{}};

  @override
  Future<void> warmUp() async {}

  @override
  bool get lastReadFellBack => false;
}

/// 一张 16×16 的干净 JPEG，没有 EXIF。
List<int> _tinyJpeg() => const [
      0xFF, 0xD8, 0xFF, 0xDB, 0x00, 0x43, 0x00,
      0x08, 0x06, 0x06, 0x07, 0x06, 0x05, 0x08, 0x07, 0x07, 0x07, 0x09, 0x09,
      0x08, 0x0A, 0x0C, 0x14, 0x0D, 0x0C, 0x0B, 0x0B, 0x0C, 0x19, 0x12, 0x13,
      0x0F, 0x14, 0x1D, 0x1A, 0x1F, 0x1E, 0x1D, 0x1A, 0x1C, 0x1C, 0x20, 0x24,
      0x2E, 0x27, 0x20, 0x22, 0x2C, 0x23, 0x1C, 0x1C, 0x28, 0x37, 0x29, 0x2C,
      0x30, 0x31, 0x34, 0x34, 0x34, 0x1F, 0x27, 0x39, 0x3D, 0x38, 0x32, 0x3C,
      0x2E, 0x33, 0x34, 0x32,
      0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x10, 0x00, 0x10, 0x01, 0x01, 0x11,
      0x00,
      0xFF, 0xC4, 0x00, 0x1F, 0x00, 0x00, 0x01, 0x05, 0x01, 0x01, 0x01, 0x01,
      0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02,
      0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B,
      0xFF, 0xC4, 0x00, 0xB5, 0x10, 0x00, 0x02, 0x01, 0x03, 0x03, 0x02, 0x04,
      0x03, 0x05, 0x05, 0x04, 0x04, 0x00, 0x00, 0x01, 0x7D, 0x01, 0x02, 0x03,
      0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61,
      0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1,
      0xC1, 0x15, 0x52, 0xD1, 0xF0, 0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A,
      0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x34,
      0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
      0x49, 0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64,
      0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78,
      0x79, 0x7A, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x92, 0x93,
      0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6,
      0xA7, 0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9,
      0xBA, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3,
      0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1, 0xE2, 0xE3, 0xE4, 0xE5,
      0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7,
      0xF8, 0xF9, 0xFA,
      0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00,
      0xFB, 0xD5, 0xFF, 0xD9,
    ];
