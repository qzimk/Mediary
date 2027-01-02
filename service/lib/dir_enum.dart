// MED-IARY CONTRACT
// 职责：目录批量枚举。
// 边界：只做只读枚举；索引合并留在 scanner。
// 红线：占位文件只记录不触发下载；失败返回空由调用方降级。
// 回归：dart analyze；dart test。
// END CONTRACT

/// 目录批量枚举：一次拿回名字/大小/修改时间/是否目录，消灭逐文件 stat。
///
/// Windows 走 FindFirstFileExW（FindExInfoBasic 跳过 8.3 短名查询 +
/// FIND_FIRST_EX_LARGE_FETCH 大缓冲），枚举本身就带大小与时间；
/// 非 Windows 在 isolate 里 listSync+statSync（同步调用不占主 isolate）。
/// 任何失败返回 null，调用方降级回 Directory.list 路径，扫描不因此挂。
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

class DirEntry {
  const DirEntry(this.name, this.isDir, this.size, this.mtimeMs,
      [this.attrs = 0]);
  final String name;
  final bool isDir;
  final int size;
  final int mtimeMs;

  /// Windows dwFileAttributes（非 Windows 为 0）。枚举本来就带回，
  /// 以前丢弃——云占位文件因此无从识别，探针整读触发云端下载。
  final int attrs;

  /// 云占位（Google Drive 流式 / OneDrive 按需）：内容不在本地，
  /// 读它 = 触发下载。索引只记账，不探针（2026-12-31 G 盘慢根源）。
  bool get isCloudPlaceholder => attrs & kCloudPlaceholderAttrs != 0;
}

/// FILE_ATTRIBUTE_OFFLINE | RECALL_ON_OPEN | RECALL_ON_DATA_ACCESS。
const int kCloudPlaceholderAttrs = 0x1000 | 0x40000 | 0x400000;

bool isCloudPlaceholderAttrs(int attrs) =>
    attrs & kCloudPlaceholderAttrs != 0;

/// 单文件属性（Windows GetFileAttributesW；非 Windows 返回 0）。
/// 给 reprobe 用：占位文件不读内容，避免一次元数据刷新拉下整个云文件。
int fileAttrsSync(String path) {
  if (!Platform.isWindows) return 0;
  try {
    final kernel = DynamicLibrary.open('kernel32.dll');
    final crt = DynamicLibrary.open('msvcrt.dll');
    final getAttrs = kernel.lookupFunction<
        Uint32 Function(Pointer<Uint16>),
        int Function(Pointer<Uint16>)>('GetFileAttributesW');
    final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)>('malloc');
    final free = crt.lookupFunction<Void Function(Pointer<Uint8>),
        void Function(Pointer<Uint8>)>('free');
    var win = path.replaceAll('/', '\\');
    if (win.length > 240 && !win.startsWith(r'\\?\')) win = '\\\\?\\$win';
    final wide = malloc((win.length + 1) * 2).cast<Uint16>();
    try {
      for (var i = 0; i < win.length; i++) {
        wide[i] = win.codeUnitAt(i);
      }
      wide[win.length] = 0;
      final attrs = getAttrs(wide);
      return attrs == 0xFFFFFFFF ? 0 : attrs;
    } finally {
      free(wide.cast<Uint8>());
    }
  } catch (_) {
    return 0;
  }
}

/// 同步枚举一个目录（在 worker isolate 里调用）。失败返回 null。
List<DirEntry>? enumDirSync(String dirPath) {
  try {
    if (Platform.isWindows) return _enumWindows(dirPath);
    final out = <DirEntry>[];
    for (final e in Directory(dirPath).listSync(followLinks: false)) {
      final name = e.path.split(Platform.pathSeparator).last;
      if (name == '.' || name == '..') continue;
      if (e is Directory) {
        out.add(DirEntry(name, true, 0, 0));
      } else if (e is File) {
        try {
          final st = e.statSync();
          out.add(DirEntry(
              name, false, st.size, st.modified.millisecondsSinceEpoch));
        } on FileSystemException {
          // 单文件 stat 失败跳过，不带走整目录。
        }
      }
    }
    return out;
  } catch (_) {
    return null;
  }
}

/* ---------------- Windows FFI ---------------- */

// WIN32_FIND_DATAW 布局（x64/x86 相同）：
// dwFileAttributes u32 @0，三个 FILETIME 各 8B @4/12/20，
// nFileSizeHigh u32 @28，nFileSizeLow u32 @32，reserved @36/40，
// cFileName WCHAR[260] @44，cAlternateFileName WCHAR[14] @564，总 592。
const int _findDataSize = 592;
const int _fileAttributeDirectory = 0x10;
const int _findExInfoBasic = 1;
const int _findExSearchNameMatch = 0;
const int _findFirstExLargeFetch = 0x2;
const int _invalidHandle = -1;

List<DirEntry>? _enumWindows(String dirPath) {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final crt = DynamicLibrary.open('msvcrt.dll');
  final findFirst = kernel.lookupFunction<
      IntPtr Function(Pointer<Uint16>, Int32, Pointer<Uint8>, Int32,
          Pointer<Void>, Uint32),
      int Function(Pointer<Uint16>, int, Pointer<Uint8>, int, Pointer<Void>,
          int)>('FindFirstFileExW');
  final findNext = kernel.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>)>('FindNextFileW');
  final findClose = kernel.lookupFunction<Int32 Function(IntPtr),
      int Function(int)>('FindClose');
  final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
      Pointer<Uint8> Function(int)>('malloc');
  final free = crt.lookupFunction<Void Function(Pointer<Uint8>),
      void Function(Pointer<Uint8>)>('free');

  var pattern = dirPath.replaceAll('/', '\\');
  if (!pattern.endsWith('\\')) pattern += '\\';
  pattern += '*';
  // 长路径加 \\?\ 前缀，否则 260 字符上限直接失败。
  if (pattern.length > 240 && !pattern.startsWith(r'\\?\')) {
    pattern = '\\\\?\\$pattern';
  }
  final wide = malloc((pattern.length + 1) * 2).cast<Uint16>();
  final data = malloc(_findDataSize + 64);
  try {
    for (var i = 0; i < pattern.length; i++) {
      wide[i] = pattern.codeUnitAt(i);
    }
    wide[pattern.length] = 0;
    final handle = findFirst(wide, _findExInfoBasic, data,
        _findExSearchNameMatch, nullptr, _findFirstExLargeFetch);
    if (handle == _invalidHandle || handle == 0) return null;
    final out = <DirEntry>[];
    try {
      while (true) {
        final attrs = (data + 0).cast<Uint32>().value;
        final namePtr = (data + 44).cast<Uint16>();
        final codes = <int>[];
        for (var i = 0; i < 260; i++) {
          final c = namePtr[i];
          if (c == 0) break;
          codes.add(c);
        }
        final name = String.fromCharCodes(codes);
        if (name != '.' && name != '..' && name.isNotEmpty) {
          final isDir = attrs & _fileAttributeDirectory != 0;
          final sizeHigh = (data + 28).cast<Uint32>().value;
          final sizeLow = (data + 32).cast<Uint32>().value;
          final ftLow = (data + 20).cast<Uint32>().value;
          final ftHigh = (data + 24).cast<Uint32>().value;
          // FILETIME（100ns，自 1601）→ epoch ms。
          final mtimeMs =
              ((ftHigh << 32 | ftLow) ~/ 10000) - 11644473600000;
          out.add(DirEntry(name, isDir, isDir ? 0 : (sizeHigh << 32 | sizeLow),
              mtimeMs, attrs));
        }
        if (findNext(handle, data) == 0) break;
      }
    } finally {
      findClose(handle);
    }
    return out;
  } catch (_) {
    return null;
  } finally {
    free(wide.cast<Uint8>());
    free(data);
  }
}

/* ---------------- 枚举 worker 池 ---------------- */

/// 常驻枚举 isolate 池：目录遍历并行化，阻塞枚举不占主 isolate。
/// 每个 worker 一次处理一个目录；失败回 null 由调用方降级。
class DirEnumPool {
  DirEnumPool(this.workers);
  final int workers;
  final List<SendPort> _ports = [];
  final List<bool> _busy = [];
  final List<(String, void Function(List<DirEntry>?))> _queue = [];
  bool _starting = false;
  bool _dead = false;

  Future<List<DirEntry>?> enumDir(String dirPath) async {
    if (_dead) return null;
    await _ensure();
    if (_dead || _ports.isEmpty) return null;
    final completer = Completer<List<DirEntry>?>();
    _queue.add((dirPath, completer.complete));
    _pump();
    return completer.future;
  }

  Future<void> _ensure() async {
    if (_ports.isNotEmpty || _starting) {
      while (_starting) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return;
    }
    _starting = true;
    try {
      for (var i = 0; i < workers; i++) {
        final ready = ReceivePort();
        await Isolate.spawn(_enumWorkerMain, ready.sendPort,
            errorsAreFatal: false);
        final port = await ready.first.timeout(
            const Duration(seconds: 10),
            onTimeout: () => null);
        ready.close();
        if (port is SendPort) {
          _ports.add(port);
          _busy.add(false);
        }
      }
      if (_ports.isEmpty) _dead = true;
    } catch (_) {
      _dead = true;
    } finally {
      _starting = false;
    }
  }

  void _pump() {
    for (var i = 0; i < _ports.length && _queue.isNotEmpty; i++) {
      if (_busy[i]) continue;
      final (dir, done) = _queue.removeAt(0);
      _busy[i] = true;
      final reply = ReceivePort();
      _ports[i].send((dir, reply.sendPort));
      reply.first.then((msg) {
        reply.close();
        _busy[i] = false;
        if (msg is List) {
          done([
            for (final e in msg)
              if (e is List && e.length >= 4)
                DirEntry(e[0] as String, e[1] as bool, e[2] as int,
                    e[3] as int, e.length > 4 ? e[4] as int : 0),
          ]);
        } else {
          done(null);
        }
        _pump();
      }).catchError((_) {
        reply.close();
        _busy[i] = false;
        done(null);
        _pump();
      });
    }
  }
}

void _enumWorkerMain(SendPort ready) {
  final inbox = ReceivePort();
  ready.send(inbox.sendPort);
  inbox.listen((msg) {
    if (msg is (String, SendPort)) {
      final entries = enumDirSync(msg.$1);
      msg.$2.send(entries == null
          ? null
          : [
              for (final e in entries) [e.name, e.isDir, e.size, e.mtimeMs, e.attrs],
            ]);
    }
  });
}
