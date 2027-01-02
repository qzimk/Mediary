// MED-IARY CONTRACT
// 职责：桌面实现：缩略图的磁盘缓存（读 / 原子写 / 容量淘汰）。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 桌面实现：缩略图的磁盘缓存（读 / 原子写 / 容量淘汰）。
///
/// 设计约束（全部来自实测，不是纸面偏好）：
///
/// * **不占 UI isolate**：所有 IO 都是 `async`，没有一处 `existsSync`/`statSync`；
///   首屏路径上不 await 它——命中就直接出图，未命中就走原有解码，写盘是
///   后台 fire-and-forget。
/// * **原子**：先写 `<key>.tmp<随机>`，`flush` 后 `rename` 到最终名。Windows 上
///   rename 到已存在的名字会失败，所以先让旧的走开再落位；同一把键的并发写
///   在进程内只放一个过去。
/// * **坏文件当未命中**：文件头是 magic + 版本 + 元数据长度 + 载荷长度，
///   读时逐项校验；半截文件（长度对不上）直接删掉重来，不能让一张坏图
///   永久占着那把键。
/// * **有上限**：默认 512MB，超了按「最后访问时间」淘汰到 80%。扫描和淘汰都
///   分片，每干满 6ms 让出一轮事件循环（和 `library.dart` 的 `_sortCooperative`
///   同一套写法），几十万个文件也不会把 UI 线程按在地上。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'thumb_cache.dart';
import 'trace.dart';

class ThumbCache {
  ThumbCache._();

  static final ThumbCache instance = ThumbCache._();

  /// 文件头长度：magic(4) + 版本(2) + 元数据长度(2) + 载荷长度(4)。
  static const int _headerLen = 12;

  /// `'MEDT'`——一眼能认出这不是随便一个 `.bin`。
  static const List<int> _magic = <int>[0x4d, 0x45, 0x44, 0x54];

  /// 分片预算：每干满这么久让出一轮事件循环。
  static const int _sliceMs = 6;

  /// 启动后延迟多久做第一次统计/淘汰：首屏和正在滚的那几秒不掺这活。
  static const int _maintainDelaySeconds = 10;

  /// 同一把键的年龄更新至少隔这么久——命中一次写一次 mtime 等于把命中
  /// 变成一次小 IO，反而更贵。
  static const int _touchThrottleMs = 60 * 1000;

  Directory? _rootMemo;
  bool _rootResolved = false;

  final Set<String> _writing = <String>{};
  final Map<String, int> _touchedAt = <String, int>{};
  Timer? _maintainTimer;
  bool _maintaining = false;

  /// `%LOCALAPPDATA%\Mediary\thumbcache`。拿不到用户数据目录就整个缓存退化为
  /// 空操作（不往仓库或临时目录里乱写）。
  Directory? _root() {
    if (_rootResolved) return _rootMemo;
    _rootResolved = true;
    final base = Platform.environment['LOCALAPPDATA'];
    if (base == null || base.isEmpty) return _rootMemo = null;
    final sep = Platform.pathSeparator;
    return _rootMemo = Directory('$base${sep}Mediary${sep}thumbcache');
  }

  /// 两级分桶：`<key[0:2]>/<key[2:4]>/<key>.bin`。
  ///
  /// 六万多张缩略图摊在一个目录里，Windows 的资源管理器与 NTFS 目录索引都会
  /// 明显变慢（`File.open` 的单次开销从几十微秒涨到毫秒级）。两级各 256 个桶，
  /// 平均每个桶也就一两百个文件。
  File _fileOf(String key) {
    final root = _root()!;
    final sep = Platform.pathSeparator;
    return File('${root.path}$sep${key.substring(0, 2)}$sep'
        '${key.substring(2, 4)}$sep$key.bin');
  }

  /* ---------------- trace 计数 ----------------
     磁盘缓存有没有真的生效，光看代码看不出来：命中与未命中在图上是同一张
     卡片。所以这里给四个事件各留一个计数（命中 / 未命中 / 写成功 / 写失败），
     `MEDIARY_TRACE=1` 时每 2 秒或每 200 个事件刷一行
     `THUMBCACHE hit=.. miss=.. write=.. wfail=..`；trace 关掉时 [_bump] 第一行
     就返回，正式版零开销。 */

  int _hit = 0;
  int _miss = 0;
  int _writes = 0;
  int _writeFails = 0;
  int _events = 0;
  int _lastFlushMs = 0;

  static const int _flushEveryMs = 2000;
  static const int _flushEveryEvents = 200;

  void _bump({bool hit = false, bool miss = false, bool write = false, bool fail = false}) {
    if (!traceEnabled) return;
    if (hit) _hit++;
    if (miss) _miss++;
    if (write) _writes++;
    if (fail) _writeFails++;
    _events++;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_events % _flushEveryEvents != 0 &&
        now - _lastFlushMs < _flushEveryMs) {
      return;
    }
    _flushNow();
  }

  /// 立刻打一行累计值。除了每 2 秒一次的节流刷新，维护扫描开始时也打一次：
  /// 首屏那一波缩略图做完之后事件就停了，不补这一行，最后几个增量永远不落纸。
  void _flushNow() {
    _lastFlushMs = DateTime.now().millisecondsSinceEpoch;
    traceLog('THUMBCACHE hit=$_hit miss=$_miss write=$_writes '
        'wfail=$_writeFails');
  }

  /* ---------------- 读 ---------------- */

  /// 命中返回成品字节；不存在 / 坏文件 / 版本不符都返回 null（未命中）。
  Future<CachedThumb?> read(String key) async {
    if (key.length < 4) return null;
    if (_root() == null) return null;
    final file = _fileOf(key);
    try {
      final all = await file.readAsBytes();
      final parsed = _decodeEntry(all);
      if (parsed == null) {
        // 半截文件 / magic 或长度校验不过 / 版本换代：当未命中，顺手清掉。
        unawaited(_deleteQuietly(file));
        _bump(miss: true);
        return null;
      }
      unawaited(_touch(file));
      _scheduleMaintenance();
      _bump(hit: true);
      return parsed;
    } on FileSystemException {
      // 文件不存在就是最普通的未命中，不记日志、不报错。
      _bump(miss: true);
      return null;
    } catch (_) {
      _bump(miss: true);
      return null;
    }
  }

  CachedThumb? _decodeEntry(Uint8List all) {
    if (all.length < _headerLen) return null;
    for (var i = 0; i < 4; i++) {
      if (all[i] != _magic[i]) return null;
    }
    final bd = ByteData.sublistView(all);
    if (bd.getUint16(4, Endian.little) != kThumbCacheFormat) return null;
    final metaLen = bd.getUint16(6, Endian.little);
    final payLen = bd.getUint32(8, Endian.little);
    if (metaLen == 0 || payLen == 0) return null;
    // 长度必须严丝合缝：短了是半截写，长了是被别的什么覆写过。
    if (all.length != _headerLen + metaLen + payLen) return null;
    Map<String, dynamic> meta;
    try {
      final raw = utf8.decode(
          Uint8List.sublistView(all, _headerLen, _headerLen + metaLen));
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      meta = decoded;
    } catch (_) {
      return null;
    }
    final aspect = (meta['a'] as num?)?.toDouble();
    if (aspect == null || aspect <= 0 || !aspect.isFinite) return null;
    final payload = Uint8List.sublistView(all, _headerLen + metaLen);
    if (!_looksLikeImage(payload)) return null;
    return CachedThumb(
      // 直接视图，不复制一份几十 KB 的载荷。
      bytes: payload,
      aspect: aspect,
      color: meta['c'] as String?,
      width: (meta['w'] as num?)?.toInt(),
      height: (meta['h'] as num?)?.toInt(),
    );
  }

  /// 载荷是不是一张 JPEG / PNG。
  ///
  /// 头里的长度已经校验过了，这里再认一下字节签名：被别的进程覆写过、或者
  /// 上一版写入的载荷格式变了，都能在读的时候就判死，而不是把坏字节交给
  /// `Image.memory`，让卡片静默变白。
  bool _looksLikeImage(Uint8List p) {
    if (p.length < 4) return false;
    final jpeg = p[0] == 0xFF && p[1] == 0xD8; // SOI
    final png = p[0] == 0x89 && p[1] == 0x50 && p[2] == 0x4E && p[3] == 0x47;
    return jpeg || png;
  }

  /// 命中即刷新年龄（淘汰排序看它）。异步、容忍失败；同一把键 60s 内不重复写。
  Future<void> _touch(File file) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _touchedAt[file.path];
    if (last != null && now - last < _touchThrottleMs) return;
    _touchedAt[file.path] = now;
    if (_touchedAt.length > 4096) _touchedAt.clear(); // 别把自己养成泄漏
    try {
      await file.setLastModified(DateTime.now());
    } catch (_) {
      // 权限/占用导致刷不动年龄：只影响淘汰先后，不影响正确性。
    }
  }

  /* ---------------- 写 ---------------- */

  /// 写一条缓存。**调用方不要 await 它等出图**——写盘只是增益。
  Future<void> write(String key, CachedThumb data) async {
    if (key.length < 4 || data.bytes.isEmpty) return;
    final root = _root();
    if (root == null) return;
    // 同一把键并发写只放一个过去：两个调用方往往拿到的是同一张图，
    // 第二个赢家除了多一次落盘没有任何收益。
    if (!_writing.add(key)) return;
    File? tmp;
    try {
      final file = _fileOf(key);
      await file.parent.create(recursive: true);

      final meta = utf8.encode(jsonEncode(<String, Object?>{
        'a': data.aspect,
        if (data.color != null) 'c': data.color,
        if (data.width != null) 'w': data.width,
        if (data.height != null) 'h': data.height,
      }));
      final head = ByteData(_headerLen);
      for (var i = 0; i < 4; i++) {
        head.setUint8(i, _magic[i]);
      }
      head.setUint16(4, kThumbCacheFormat, Endian.little);
      head.setUint16(6, meta.length, Endian.little);
      head.setUint32(8, data.bytes.length, Endian.little);

      tmp = File('${file.path}.tmp${_suffix()}');
      final raf = await tmp.open(mode: FileMode.write);
      try {
        await raf.writeFrom(head.buffer.asUint8List());
        await raf.writeFrom(meta);
        await raf.writeFrom(data.bytes);
        // flush 之后再 rename：否则断电/崩溃会留下一个「名字对、内容是半截」
        // 的文件，那是最坏的一种缓存——它会被当命中用。
        await raf.flush();
      } finally {
        await raf.close();
      }

      try {
        await tmp.rename(file.path);
      } on FileSystemException {
        // Windows：目标已存在时 rename 直接失败。让旧的走开再落位。
        await _deleteQuietly(file);
        await tmp.rename(file.path);
      }
      tmp = null;
      _bump(write: true);
      _scheduleMaintenance();
    } catch (_) {
      // 写盘失败只当没有缓存，绝不影响这一帧出图。
      _bump(fail: true);
    } finally {
      _writing.remove(key);
      final leftover = tmp;
      if (leftover != null) unawaited(_deleteQuietly(leftover));
    }
  }

  String _suffix() {
    final r = math.Random();
    final buf = StringBuffer();
    for (var i = 0; i < 8; i++) {
      buf.write(r.nextInt(16).toRadixString(16));
    }
    return buf.toString();
  }

  Future<bool> _deleteQuietly(FileSystemEntity entity) async {
    try {
      await entity.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /* ---------------- 容量 ---------------- */

  void _scheduleMaintenance() {
    if (_maintainTimer != null || _maintaining) return;
    _maintainTimer = Timer(const Duration(seconds: _maintainDelaySeconds), () {
      _maintainTimer = null;
      unawaited(maintain());
    });
  }

  /// 扫一遍缓存目录：超出 [kThumbCacheMaxBytes] 就按「最后访问时间」
  /// （即文件 mtime，命中时会刷新）淘汰到 [kThumbCacheLowWater]。
  ///
  /// 扫描与删除都分片：每干满 [_sliceMs] 让出一轮事件循环。一次扫完几十万个
  /// 文件会把 UI 线程按在地上，而这是纯后台活，没有任何理由抢帧。
  Future<void> maintain() async {
    final root = _root();
    if (root == null || _maintaining) return;
    _maintaining = true;
    if (traceEnabled && _events > 0) _flushNow();
    try {
      if (!await root.exists()) return;
      var total = 0;
      final files = <_CacheFile>[];
      final stale = <File>[];
      final now = DateTime.now().millisecondsSinceEpoch;
      final sw = Stopwatch()..start();
      await for (final entity
          in root.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final path = entity.path;
        // 崩溃/强杀留下的临时文件：过了 2 分钟还没被 rename 就是垃圾。
        if (path.endsWith('.tmp') || path.contains('.tmp')) {
          stale.add(entity);
          continue;
        }
        if (!path.endsWith('.bin')) continue;
        try {
          final st = await entity.stat();
          files.add(_CacheFile(entity, st.modified.millisecondsSinceEpoch, st.size));
          total += st.size;
        } catch (_) {
          // 边扫边被删：跳过。
        }
        if (sw.elapsedMilliseconds >= _sliceMs) {
          sw.reset();
          await Future<void>.delayed(Duration.zero);
        }
      }

      final sw2 = Stopwatch()..start();
      for (final f in stale) {
        try {
          final st = await f.stat();
          if (now - st.modified.millisecondsSinceEpoch < 120000) continue;
        } catch (_) {
          continue;
        }
        await _deleteQuietly(f);
        if (sw2.elapsedMilliseconds >= _sliceMs) {
          sw2.reset();
          await Future<void>.delayed(Duration.zero);
        }
      }

      if (traceEnabled) {
        traceLog('THUMBCACHE files=${files.length} '
            'mb=${(total / (1 << 20)).round()} stale=${stale.length}');
      }
      if (total <= kThumbCacheMaxBytes) return;

      // 最久没被访问的排前面。命中会刷新 mtime，所以这就是 LRU。
      files.sort((a, b) => a.mtimeMs.compareTo(b.mtimeMs));
      final floor = (kThumbCacheMaxBytes * kThumbCacheLowWater).round();
      var dropped = 0;
      var freed = 0;
      final sw3 = Stopwatch()..start();
      for (final f in files) {
        if (total <= floor) break;
        if (await _deleteQuietly(f.file)) {
          total -= f.size;
          freed += f.size;
          dropped++;
        }
        if (sw3.elapsedMilliseconds >= _sliceMs) {
          sw3.reset();
          await Future<void>.delayed(Duration.zero);
        }
      }
      if (traceEnabled) {
        traceLog('THUMBCACHE evict files=$dropped '
            'freed=${(freed / (1 << 20)).round()}mb '
            'left=${(total / (1 << 20)).round()}mb');
      }
    } catch (e) {
      if (traceEnabled) traceLog('THUMBCACHE maintain error=$e');
    } finally {
      _maintaining = false;
    }
  }
}

class _CacheFile {
  _CacheFile(this.file, this.mtimeMs, this.size);
  final File file;
  final int mtimeMs;
  final int size;
}
