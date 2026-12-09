// 单文件元数据改写：谁在写、写到哪一步、能不能撤销。
//
// 这一层不画界面，只做三件事：
//   1. **按文件 id 加锁**——同一个文件同时只允许一次写入。锁是"哪个文件正在写"
//      这个事实的投影，多个入口（信息面板、右键菜单、以后的批量页）看的是同一把锁；
//   2. **写完立刻回写索引**——元数据是 exiftool 直接改文件的，索引不知道；
//      不回写，时间轴还按旧时间排，用户会以为没生效；
//   3. **留一份段快照**——撤销回的是字节级原样，不是"把字段再写一遍"。
//
// 为什么要单独一层而不是写在某个按钮的 onTap 里：批量页、右键菜单、推荐系统
// 后面都要走同一条路。如果每个入口各写一遍，锁就会各锁各的，同一个文件能被
// 两个入口同时写——那是最难查的一类损坏。

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../imps/local_service.dart';
import '../models.dart';
import 'segments.dart';
import 'snapshot.dart';
import 'spec.dart';
import 'writer.dart';

/// 一次改动的结果。失败必须带原因，不能只是 `false`。
class MetaEditResult {
  const MetaEditResult({
    required this.ok,
    this.error,
    this.note,
    this.written = const [],
    this.skipped = const [],
  });

  final bool ok;
  final String? error;

  /// 写入本身成了，但有一件事没能确认——目前只有一种：索引没回写。
  ///
  /// 不能塞进 [error]：那会把一个已经生效的改动画成失败；更不能什么都不说，
  /// 因为"文件改了、时间轴不动"正是用户判断"没生效"的依据。
  final String? note;
  final List<String> written;
  final List<String> skipped;

  static const busy = MetaEditResult(ok: false, error: '这个文件正在写入，等它结束');
  static const nothing = MetaEditResult(ok: false, error: '没有改动');

  /// 索引没回写时的一句话。原因只有两种，都说清楚，不猜是哪一种。
  static const staleIndexNote = '文件已写入，但索引没回写（本机索引服务没运行或版本过旧）：'
      '时间轴、排序仍按旧时间，重启索引服务后才跟上。';
}

class MetaEditController extends ChangeNotifier {
  MetaEditController({
    MetaWriter? writer,
    String? snapshotRoot,
    Future<Map<String, dynamic>?> Function(String absPath)? refreshIndex,
    Future<MetaSnapshot?> Function(String path, String id)? capture,
    Future<int?> Function(String path)? fileSize,
  })  : _writer = writer ?? ExifToolWriter(),
        _refresh = refreshIndex ?? LocalService.patchEntry,
        _capture = capture,
        _sizeOf = fileSize ?? _defaultSize,
        _snapshotRoot = snapshotRoot ?? defaultSnapshotRoot();

  final MetaWriter _writer;
  final Future<Map<String, dynamic>?> Function(String absPath) _refresh;
  final Future<int?> Function(String path) _sizeOf;

  /// 拍段快照的函数。可替换是为了让单测不碰真实文件，也能在这里换成
  /// 「先备份到别处」之类的策略。
  final Future<MetaSnapshot?> Function(String path, String id)? _capture;
  final String _snapshotRoot;

  final Set<String> _busy = {};
  final Map<String, MetaSnapshot> _undo = {};
  final Map<String, MetaEditResult> _last = {};

  /// 进程内共享实例：所有入口用同一把锁。测试里请自己 new 一个。
  static final MetaEditController instance = MetaEditController();

  bool isBusy(String id) => _busy.contains(id);
  bool canUndo(String id) => _undo.containsKey(id);
  MetaEditResult? lastOf(String id) => _last[id];

  /// 快照落在用户数据目录下：撤销要能在重启后仍然成立。
  static String defaultSnapshotRoot() {
    final base = Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['APPDATA'] ??
        Directory.systemTemp.path;
    final sep = Platform.pathSeparator;
    return '$base${sep}Mediary${sep}meta_snapshots';
  }

  /// 把 [changes] 写进这个文件。值为 null 表示清空该字段。
  ///
  /// 只在字段真有变化时调用；这里不判断"值是否相同"，那是调用方的事——
  /// 界面知道原来的值是什么，控制器不知道（它读不到所有 tag）。
  Future<MetaEditResult> apply(MediaItem item, Map<MetaField, Object?> changes) async {
    final path = item.absPath;
    if (path == null || path.isEmpty) {
      return _remember(item.id, const MetaEditResult(ok: false, error: '这个文件不在本机索引里，改不了'));
    }
    if (changes.isEmpty) return _remember(item.id, MetaEditResult.nothing);
    if (_busy.contains(item.id)) return MetaEditResult.busy;

    _busy.add(item.id);
    notifyListeners();

    MetaSnapshot? snap;
    try {
      // 先拍快照再写。写之前那一刻才是"原来的样子"，写完再拍就没得后悔了。
      snap = await _captureOrNull(path, item.id);
      final outcome = await _writer.write(MetaWrite(path: path, values: changes));
      if (!outcome.ok) {
        return _remember(
          item.id,
          MetaEditResult(ok: false, error: outcome.error, written: outcome.written, skipped: outcome.skipped),
        );
      }
      if (snap != null) {
        _undo[item.id] = snap;
      } else {
        // 拍不出快照却写成功了：结果是对的，但不能承诺撤销。界面据此不给撤销入口，
        // 而不是给一个点了会失败的按钮。
        _undo.remove(item.id);
      }
      final confirmed = await _syncAfterWrite(item, path, changes);
      return _remember(
        item.id,
        MetaEditResult(
          ok: true,
          written: outcome.written,
          skipped: outcome.skipped,
          note: confirmed ? null : MetaEditResult.staleIndexNote,
        ),
      );
    } on Object catch (e) {
      return _remember(item.id, MetaEditResult(ok: false, error: '$e'));
    } finally {
      _busy.remove(item.id);
      notifyListeners();
    }
  }

  /// 撤销上一次写入：把段快照原样贴回去，再回写索引。
  Future<MetaEditResult> undo(MediaItem item) async {
    final snap = _undo[item.id];
    if (snap == null) {
      return _remember(item.id, const MetaEditResult(ok: false, error: '这个文件没有可撤销的修改'));
    }
    if (_busy.contains(item.id)) return MetaEditResult.busy;
    _busy.add(item.id);
    notifyListeners();
    try {
      final rep = await MetaSnapshotter.restore(snap);
      if (!rep.ok) {
        return _remember(item.id, MetaEditResult(ok: false, error: rep.message));
      }
      _undo.remove(item.id);
      final confirmed = await _syncAfterWrite(item, item.absPath!, const {});
      return _remember(
        item.id,
        MetaEditResult(
          ok: true,
          written: const ['已还原到修改前的状态'],
          note: confirmed
              ? null
              : '文件已还原，但索引没回写（本机索引服务没运行或版本过旧）：时间轴还按修改后的时间排。',
        ),
      );
    } on Object catch (e) {
      return _remember(item.id, MetaEditResult(ok: false, error: '$e'));
    } finally {
      _busy.remove(item.id);
      notifyListeners();
    }
  }

  /// 写成功后让索引与界面都跟上。
  ///
  /// 优先用服务端重探的结果（它是从磁盘读出来的，最可信），服务没起来时退回
  /// 本地能确定的部分：体积一定变了，拍摄时间就是刚写进去的那个值。
  ///
  /// 返回**索引是否真的回写了**。退回本地估算只是让界面不至于显示旧体积，
  /// 不代表索引认识这次改动——这个区别必须往上抛，否则调用方无从判断。
  Future<bool> _syncAfterWrite(MediaItem item, String path, Map<MetaField, Object?> changes) async {
    Map<String, dynamic>? entry;
    try {
      entry = await _refresh(path);
    } on Object {
      entry = null;
    }
    int? size;
    DateTime? modified;
    DateTime? shotAt;
    var clearShot = false;
    String? camera;

    if (entry != null) {
      size = (entry['s'] as num?)?.toInt();
      final m = (entry['m'] as num?)?.toInt();
      if (m != null) modified = DateTime.fromMillisecondsSinceEpoch(m);
      final t = (entry['t'] as num?)?.toInt();
      shotAt = t == null ? null : DateTime.fromMillisecondsSinceEpoch(t);
      // 服务端读不到这个容器的 EXIF（HEIC），就不要用它把已有的值抹掉。
      clearShot = false;
      camera = entry['c'] as String?;
    } else {
      size = await _sizeOf(path);
    }

    // 刚写进去的拍摄时间比服务端更可信：索引对 HEIC 读不到 EXIF，
    // 如果只信服务端，用户改完 HEIC 的时间轴会原地不动。
    if (changes.containsKey(MetaField.shotAt)) {
      final v = changes[MetaField.shotAt];
      if (v is DateTime) {
        shotAt = v;
        clearShot = false;
      } else if (v == null) {
        clearShot = true;
        shotAt = null;
      }
    }

    item.applyMetaPatch(MetaPatch(
      size: size,
      modified: modified,
      shotAt: shotAt,
      clearShotAt: clearShot,
      camera: camera,
    ));
    return entry != null;
  }

  Future<MetaSnapshot?> _captureOrNull(String path, String id) async {
    final custom = _capture;
    if (custom != null) return custom(path, id);
    try {
      final safe = id.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
      final stamp = DateTime.now().millisecondsSinceEpoch;
      return await MetaSnapshotter.capture(path, root: Directory(_snapshotRoot), id: '$safe-$stamp');
    } on Object {
      return null;
    }
  }

  static Future<int?> _defaultSize(String path) async {
    try {
      return await File(path).length();
    } on Object {
      return null;
    }
  }

  MetaEditResult _remember(String id, MetaEditResult r) {
    _last[id] = r;
    return r;
  }

  /// 清理过期的快照目录。只保留最近 [keep] 份，其余删掉。
  ///
  /// 段快照很小（JPEG 通常几十 KB，整文件备份的 HEIC 最多 32MB），但改几百张
  /// 之后会攒成一堆没人会用的垃圾。这里按目录修改时间从旧到新删。
  Future<void> pruneSnapshots({int keep = 200}) async {
    try {
      final dir = Directory(_snapshotRoot);
      if (!dir.existsSync()) return;
      final subs = dir.listSync().whereType<Directory>().toList()
        ..sort((a, b) => a.statSync().modified.compareTo(b.statSync().modified));
      final extra = subs.length - keep;
      for (var i = 0; i < extra; i++) {
        try {
          subs[i].deleteSync(recursive: true);
        } on Object {
          // 正在被别的进程占用的就跳过，下一轮再说。
        }
      }
    } on Object {
      // 清理失败不影响任何功能。
    }
  }

  /// 诊断用：当前有多少份可撤销快照。
  int get undoCount => _undo.length;

  /// 列出某个格式可写的字段。界面按它渲染，不自己维护一份清单。
  List<MetaFieldSpec> fieldsFor(MediaItem item) {
    final fmt = formatOfName(item.name);
    if (!fmt.writable) return const [];
    return specsFor(fmt);
  }

  /// 读这个文件当前的字段值。null = 读不出来（不是"空的"）。
  ///
  /// 必须真读：面板上摆一排空白输入框，用户会以为文件里什么都没有，
  /// 于是把已经正确的标题又填一遍——这比不显示更糟。
  Future<Map<MetaField, Object?>?> readCurrent(MediaItem item) async {
    final path = item.absPath;
    if (path == null || path.isEmpty) return null;
    final fmt = formatOfName(item.name);
    if (!fmt.writable) return null;
    return _writer.readValues(path, fmt);
  }

  /// 给界面的一句话说明：为什么这个文件不能改。
  String? blockReason(MediaItem item) {
    final fmt = formatOfName(item.name);
    if (!fmt.writable) return unsupportedReason(fmt);
    if (item.absPath == null) return '这个文件不在本机索引里，改不了';
    return null;
  }

  /// 把界面上的文本还原成要写的值。返回 null 表示"这一项不合法"，由界面提示。
  static Object? parseValue(MetaFieldSpec spec, String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null; // 空 = 清空该字段
    switch (spec.type) {
      case MetaFieldType.dateTime:
        // DateTime.parse 会把 2023-13-01 规范化成 2024-01-01，不报错。
        // 改元数据时"悄悄换一天"是最坏的结果，所以自己校验再构造。
        return _parseLooseDateTime(text);
      case MetaFieldType.integer:
        return int.tryParse(text);
      case MetaFieldType.multiText:
        // 逗号/顿号/分号都当分隔符：用户不会为了打标签去学一种标点。
        return text
            .split(RegExp(r'[,，、;；]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      case MetaFieldType.coordinate:
      case MetaFieldType.text:
        return text;
    }
  }

  /// `2023-08-15 14:22` / `2023:08:15 14:22:33` / `2023-08-15T14:22:00` 都认。
  static DateTime? _parseLooseDateTime(String s) {
    final m = RegExp(r'^(\d{4})[-:/](\d{1,2})[-:/](\d{1,2})(?:[ T](\d{1,2}):(\d{1,2})(?::(\d{1,2}))?)?$')
        .firstMatch(s);
    if (m == null) return null;
    final y = int.tryParse(m.group(1)!);
    final mo = int.tryParse(m.group(2)!);
    final d = int.tryParse(m.group(3)!);
    if (y == null || mo == null || d == null) return null;
    if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
    final h = int.tryParse(m.group(4) ?? '0') ?? 0;
    final mi = int.tryParse(m.group(5) ?? '0') ?? 0;
    final se = int.tryParse(m.group(6) ?? '0') ?? 0;
    if (h > 23 || mi > 59 || se > 59) return null;
    final out = DateTime(y, mo, d, h, mi, se);
    // 2 月 30 日之类会被 DateTime 顺手进位，这里把它拦下来。
    if (out.year != y || out.month != mo || out.day != d) return null;
    return out;
  }

  /// 把要写的值转成界面上回显的文本。
  static String displayValue(MetaFieldSpec spec, Object? v) {
    if (v == null) return '';
    if (v is DateTime) {
      String two(int n) => n.toString().padLeft(2, '0');
      return '${v.year}-${two(v.month)}-${two(v.day)} ${two(v.hour)}:${two(v.minute)}:${two(v.second)}';
    }
    if (v is Iterable) return v.map((e) => '$e').join('、');
    return '$v';
  }

  @override
  String toString() => 'MetaEditController(busy=${_busy.length}, undo=$undoCount)';
}