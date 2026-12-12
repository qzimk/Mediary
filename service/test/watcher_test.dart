// Mediary · watcher 测试（纯 Dart 脚本，不依赖 package:test）
//
// 跑法（在 service/ 目录下，不需要 dart pub get）：
//   dart test/watcher_test.dart
//
// 覆盖：
//  1. 纯函数：路径归一化、事件合并规则（不需要文件系统）。
//  2. 集成：对一个临时目录开 LiveIndexWatcher，新建 / 修改 / 删除 /
//     子目录新建 / 忽略文件（*.tmp）/ 停表前 flush，断言收到的批次。
//
// 注意：重命名（move）在 dart:io 里只有旧路径、没有新路径，本测试只
// 断言旧路径的 deleted 事件一定到达；新路径的 create 事件是否到达
// 取决于平台（Linux inotify 通常会到，Windows 不一定），只做
// 观察性记录，不做硬断言，改名后的完整行为靠手动验证。
import 'dart:async';
import 'dart:io';

import '../lib/watcher.dart';

void check(bool cond, String label) {
  if (!cond) throw StateError('FAIL: $label');
  stdout.writeln('ok - $label');
}

WatchEvent ev(WatchEventKind kind, String path, {bool dir = false}) =>
    WatchEvent(kind: kind, path: path, isDirectory: dir);

void testPure() {
  check(normalizeWatchPath(r'C:\Photos\a.jpg') == 'C:/Photos/a.jpg', 'normalize: backslash -> slash');
  check(normalizeWatchPath('/a/b/c.jpg') == '/a/b/c.jpg', 'normalize: slash unchanged');

  // created + modified -> created（一次新建带多次写入，只建一次索引）
  check(
    coalesceWatchEvent(ev(WatchEventKind.created, '/a.jpg'), ev(WatchEventKind.modified, '/a.jpg'))!.kind ==
        WatchEventKind.created,
    'coalesce: created + modified -> created',
  );
  // created + deleted -> 抵消
  check(
    coalesceWatchEvent(ev(WatchEventKind.created, '/a.jpg'), ev(WatchEventKind.deleted, '/a.jpg')) == null,
    'coalesce: created + deleted -> dropped',
  );
  // deleted + created -> modified（同名替换，旧条目必须失效重建）
  check(
    coalesceWatchEvent(ev(WatchEventKind.deleted, '/a.jpg'), ev(WatchEventKind.created, '/a.jpg'))!.kind ==
        WatchEventKind.modified,
    'coalesce: deleted + created -> modified',
  );
  // modified + deleted -> deleted
  check(
    coalesceWatchEvent(ev(WatchEventKind.modified, '/a.jpg'), ev(WatchEventKind.deleted, '/a.jpg'))!.kind ==
        WatchEventKind.deleted,
    'coalesce: modified + deleted -> deleted',
  );
  // 批量合并：不同路径互不影响，顺序保留；建完又删的路径直接消失
  final batch = coalesceWatchEvents([
    ev(WatchEventKind.created, '/a.jpg'),
    ev(WatchEventKind.created, '/b.jpg'),
    ev(WatchEventKind.modified, '/a.jpg'),
    ev(WatchEventKind.deleted, '/b.jpg'),
    ev(WatchEventKind.deleted, '/dir', dir: true),
  ]);
  check(batch.length == 2, 'coalesce batch: length 2');
  check(batch[0].path == '/a.jpg' && batch[0].kind == WatchEventKind.created, 'coalesce batch: /a.jpg created');
  check(batch[1].path == '/dir' && batch[1].isDirectory, 'coalesce batch: dir delete kept');
}

Future<void> testLive() async {
  final tmp = await Directory.systemTemp.createTemp('mediary-watcher-test-');
  try {
    final batches = <List<WatchEvent>>[];
    var batchCount = 0;
    final watcher = LiveIndexWatcher(
      roots: [tmp.path],
      shouldIgnore: (path, _) => path.endsWith('.tmp'),
      onBatch: (events) async {
        batches.add(events);
        batchCount++;
      },
      debounce: const Duration(milliseconds: 150),
    );
    await watcher.start();
    check(watcher.running, 'live: watcher running');

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 700));
    bool saw(WatchEventKind kind, String name) => batches
        .expand((b) => b)
        .any((e) => e.kind == kind && e.path.endsWith(name));

    // 新建
    final photo = File('${tmp.path}/photo.jpg');
    await photo.writeAsString('x');
    await settle();
    check(saw(WatchEventKind.created, 'photo.jpg'), 'live: create photo.jpg');

    // 修改
    await photo.writeAsString('xx');
    await settle();
    check(saw(WatchEventKind.modified, 'photo.jpg'), 'live: modify photo.jpg');

    // 忽略文件：*.tmp 不应产生任何新批次
    final before = batchCount;
    await File('${tmp.path}/note.tmp').writeAsString('x');
    await settle();
    check(batchCount == before, 'live: *.tmp ignored');

    // 子目录里的新建（递归监听）
    final sub = Directory('${tmp.path}/sub');
    await sub.create();
    await File('${sub.path}/inner.png').writeAsString('x');
    await settle();
    check(saw(WatchEventKind.created, 'inner.png'), 'live: create in subdir (recursive)');

    // 删除
    await photo.delete();
    await settle();
    check(saw(WatchEventKind.deleted, 'photo.jpg'), 'live: delete photo.jpg');

    // 重命名：只硬断言旧路径的 deleted 一定到达
    final old = File('${tmp.path}/old.jpg');
    await old.writeAsString('x');
    await settle();
    await old.rename('${tmp.path}/new.jpg');
    await settle();
    check(saw(WatchEventKind.deleted, 'old.jpg'), 'live: rename old.jpg -> deleted');
    stdout.writeln(
        'note - rename new.jpg create arrived: ${saw(WatchEventKind.created, 'new.jpg')} (platform-dependent, not asserted)');

    // 停表前 flush：新建后立刻 stop，事件不应丢失
    await File('${tmp.path}/last.jpg').writeAsString('x');
    await watcher.stop();
    check(saw(WatchEventKind.created, 'last.jpg'), 'live: stop() flushes pending create');
    check(!watcher.running, 'live: watcher stopped');
  } finally {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  }
}

Future<void> main() async {
  try {
    testPure();
    await testLive();
    stdout.writeln('PASS: watcher_test');
  } catch (e) {
    stderr.writeln('$e');
    stdout.writeln('FAIL: watcher_test');
    exitCode = 1;
  }
}
