// MED-IARY CONTRACT
// 职责：目录变更监听。
// 边界：只上报变更事件；增量合并留在 scanner。
// 红线：监听失败降级为轮询/全量比对，不丢索引。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 文件系统变更监听
//
// 2027-01-01 爬坡拆分第十块（watcher）：自 bin/mediary_service.dart
// 机械搬移，注释原样跟随、行为不变。_watchIsolateEntry 与 _u32At
// 只在块内自用、保持私有，DirWatcher 本就是公开名，无改名；
// 依赖 driveKeyOf（index_store）与 kWatchStats / WatchStats / log
// （stats）均已在 lib 内。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'index_store.dart';
import 'stats.dart';

/* ------------------------------------------------------------------ */
/* 文件系统变更监听（ReadDirectoryChangesW）                            */
/* ------------------------------------------------------------------ */

/// 递归监听一个盘。**只用 ReadDirectoryChangesW，不用 USN Journal**：
/// USN 要管理员权限，而这个应用的定位是「装上就能用」。
///
/// 每个盘一个后台 isolate，在里面做阻塞式 `ReadDirectoryChangesW`。之所以
/// 放进 isolate：这个调用在没有事件时会一直阻塞线程，留在主 isolate 上等于
/// 把 HTTP 服务一起冻住。
///
/// 事件只用来「标脏」，绝不在回调里刷新任何东西；真正的重算由主 isolate
/// 在盘静止 ≥2 秒后跑一次脏目录增量。
void _watchIsolateEntry(Map<String, Object?> args) {
  final root = (args['root'] as String).replaceAll('/', '\\');
  final send = args['send'] as SendPort;
  final drive = driveKeyOf(args['root'] as String);
  try {
    final kernel = DynamicLibrary.open('kernel32.dll');
    final crt = DynamicLibrary.open('msvcrt.dll');
    final createFile = kernel.lookupFunction<
        IntPtr Function(Pointer<Uint16>, Uint32, Uint32, Pointer<Void>, Uint32,
            Uint32, IntPtr),
        int Function(Pointer<Uint16>, int, int, Pointer<Void>, int, int,
            int)>('CreateFileW');
    final readChanges = kernel.lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Int32, Uint32,
            Pointer<Uint32>, Pointer<Void>, Pointer<Void>),
        int Function(int, Pointer<Uint8>, int, int, int, Pointer<Uint32>,
            Pointer<Void>, Pointer<Void>)>('ReadDirectoryChangesW');
    final closeHandle =
        kernel.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'CloseHandle');
    final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)>('malloc');

    final wide = malloc((root.length + 1) * 2).cast<Uint16>();
    for (var i = 0; i < root.length; i++) {
      wide[i] = root.codeUnitAt(i);
    }
    wide[root.length] = 0;
    // FILE_LIST_DIRECTORY / share read+write+delete / OPEN_EXISTING /
    // FILE_FLAG_BACKUP_SEMANTICS（打开目录必须带这一位，不需要管理员）。
    final handle = createFile(wide, 0x1, 0x7, nullptr, 3, 0x02000000, 0);
    if (handle == 0 || handle == -1) {
      send.send({'drive': drive, 'fatal': true});
      return;
    }
    send.send({'drive': drive, 'ready': true});
    const bufLen = 64 * 1024;
    final buf = malloc(bufLen);
    final got = malloc(4).cast<Uint32>();
    const filter = 0x1 | 0x2 | 0x8 | 0x10; // 文件名/目录名/大小/修改时间
    while (true) {
      got.value = 0;
      final ok =
          readChanges(handle, buf, bufLen, 1, filter, got, nullptr, nullptr);
      if (ok == 0) {
        // 目录句柄失效（盘拔了 / 权限被撤）：告诉上层，然后自杀。
        send.send({'drive': drive, 'fatal': true});
        closeHandle(handle);
        return;
      }
      final n = got.value;
      if (n == 0) {
        // 缓冲区溢出：这一段变更已经丢了，只能整盘标脏。
        send.send({'drive': drive, 'overflow': true});
        continue;
      }
      final bytes = buf.asTypedList(n);
      final dirs = <String>{};
      var off = 0;
      while (off + 12 <= n) {
        final next = _u32At(bytes, off);
        final nameLen = _u32At(bytes, off + 8);
        final units = <int>[];
        for (var i = off + 12;
            i + 1 < off + 12 + nameLen && i + 1 < n;
            i += 2) {
          units.add(bytes[i] | (bytes[i + 1] << 8));
        }
        final name = String.fromCharCodes(units).replaceAll('\\', '/');
        if (name.isNotEmpty) {
          final full = name.startsWith('/')
              ? '${args['root']}${name.substring(1)}'
              : '${args['root']}$name';
          final cut = full.lastIndexOf('/');
          if (cut > 2) {
            dirs.add(full.substring(0, cut));
          } else {
            dirs.add(args['root'] as String);
          }
        }
        if (next == 0) break;
        off += next;
      }
      if (dirs.isNotEmpty) {
        send.send({'drive': drive, 'dirs': dirs.toList(), 'bytes': n});
      } else {
        // 解析出 0 个目录也要上报：说明「读到了但没解析出来」，与「一直阻塞」
        // 是两种完全不同的故障，日志里必须能区分。
        send.send({'drive': drive, 'dirs': const <String>[], 'bytes': n});
      }
    }
  } catch (e) {
    try {
      send.send({'drive': drive, 'fatal': true});
    } catch (_) {}
  }
}

int _u32At(Uint8List b, int off) =>
    b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24);

/// 主 isolate 侧的登记处：一个盘一个 isolate，收到的事件原样交给上层。
class DirWatcher {
  DirWatcher(this.onEvent);

  /// [overflow]=true 表示这一段变更不可枚举（缓冲区溢出），上层应把它当成
  /// 「整盘都脏了」，退化为一次整盘增量。
  final void Function(String drive, List<String> dirs, bool overflow) onEvent;

  final Map<String, Isolate> _isolates = {};
  final Map<String, StreamSubscription<FileSystemEvent>> _subs = {};
  final Set<String> _dead = {};

  bool watching(String drive) =>
      _isolates.containsKey(drive) || _subs.containsKey(drive);

  Future<void> watchRoot(String root) async {
    final drive = driveKeyOf(root);
    if (_isolates.containsKey(drive) || _subs.containsKey(drive)) return;
    if (!Platform.isWindows) {
      // macOS FSEvents / Linux inotify：Dart Directory.watch(recursive) 在
      // 两平台分别落到 FSEvents 与 inotify，事件同样只标脏目录。
      final stats = kWatchStats.putIfAbsent(drive, () => WatchStats());
      try {
        final sub = Directory(root).watch(recursive: true).listen((e) {
          stats.messages++;
          stats.events++;
          stats.lastAt = DateTime.now();
          final p = e.path.replaceAll('\\', '/');
          final cut = p.lastIndexOf('/');
          onEvent(drive, [cut > 0 ? p.substring(0, cut) : root], false);
        }, onError: (Object e) {
          stats.fatal = true;
          stats.error = '$e';
          _dead.add(drive);
          _subs.remove(drive);
          onEvent(drive, const [], true);
        });
        _subs[drive] = sub;
        stats.ready = true;
        log('watch · $drive: 递归监听中（${Platform.operatingSystem}）');
      } catch (e) {
        stats.error = '$e';
        log('watch · $drive 起不来：$e');
      }
      return;
    }
    final rp = ReceivePort();
    final errors = ReceivePort();
    final stats = kWatchStats.putIfAbsent(drive, () => WatchStats());
    try {
      final iso = await Isolate.spawn(
          _watchIsolateEntry,
          {
            'root': root,
            'send': rp.sendPort,
          },
          debugName: 'watch-$drive',
          onError: errors.sendPort,
          errorsAreFatal: false);
      _isolates[drive] = iso;
      errors.listen((msg) {
        stats
          ..fatal = true
          ..error =
              '$msg'.length > 200 ? '${'$msg'.substring(0, 200)}…' : '$msg';
        log('watch · $drive isolate error: $msg');
      });
      rp.listen((msg) {
        stats.messages++;
        stats.lastAt = DateTime.now();
        if (msg is! Map) return;
        if (msg['ready'] == true) {
          stats.ready = true;
          log('watch · $drive 句柄就绪');
          return;
        }
        if (msg['fatal'] == true) {
          stats.fatal = true;
          _dead.add(drive);
          _isolates.remove(drive);
          onEvent(drive, const [], true);
          return;
        }
        final bytes = msg['bytes'];
        if (bytes is int) stats.bytes += bytes;
        final dirs = (msg['dirs'] as List?)?.cast<String>() ?? const <String>[];
        if (dirs.isNotEmpty) stats.events++;
        onEvent(drive, dirs, msg['overflow'] == true);
      });
      log('watch · $drive: 递归监听中');
    } catch (e) {
      kWatchStats[drive] = WatchStats()..error = '$e';
      log('watch · $drive 起不来：$e');
    }
  }
}
