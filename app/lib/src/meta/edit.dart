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

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../perf/tasks.dart';
import '../imps/local_service.dart';
import '../models.dart';
import 'segments.dart';
import 'snapshot.dart';
import 'spec.dart';
import 'task_source.dart';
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

  /// 元数据写入固定走 bulk 档，而不是 visible / interactive：
  /// ① 写入要起 exiftool 进程、重写文件字节，是后台重活，不是用户此刻正等的
  ///    界面响应；
  /// ② bulk 单飞串行 + 40ms 间隔，避免几个写盘进程同时把 IO / 内存顶满；
  /// ③ 焦点期（用户在预览里看图）bulk 不再新开，让位给正看的那张图——写入在
  ///    任务面板里排队可见，不会被悄悄丢掉。
  /// 同一文件的串行由本层 `_busy` 锁保证，与档位并发上限是两道独立的闸。
  static const TaskTier _metaWriteTier = TaskTier.bulk;

  /// 把 [changes] 写进这个文件。值为 null 表示清空该字段。
  ///
  /// 只在字段真有变化时调用；这里不判断"值是否相同"，那是调用方的事——
  /// 界面知道原来的值是什么，控制器不知道（它读不到所有 tag）。
  Future<MetaEditResult> apply(MediaItem item, Map<MetaField, Object?> changes) async {
    // 云端占位在控制器层兜底拦截（2027-01-02 功能坡，表格批量栏核查）：
    // 界面入口都先问 blockReason，但写路径不能只靠界面自觉——占位条目
    // absPath 为空时旧口径误报「不在本机索引里」，若将来占位带本地缓存
    // 路径更不能静默写缓存副本。内容不在本机，写入须先整文件取回，
    // 本层不触发下载，与 blockReason 同一句话。
    if (item.cloudPlaceholder) {
      return _remember(
          item.id, const MetaEditResult(ok: false, error: '云端占位，内容不在本机'));
    }
    final path = item.absPath;
    if (path == null || path.isEmpty) {
      return _remember(item.id, const MetaEditResult(ok: false, error: '这个文件不在本机索引里，改不了'));
    }
    if (changes.isEmpty) return _remember(item.id, MetaEditResult.nothing);
    if (_busy.contains(item.id)) return MetaEditResult.busy;

    _busy.add(item.id);
    notifyListeners();

    try {
      // 写入体整体交给调度器：入队即建任务记录，面板据此看到排队 → 执行 → 终态。
      // 这里只做调度与投影，不重写下面的写入逻辑。
      final task = TaskScheduler.instance.runObserved<MetaEditResult>(
        _metaWriteTier,
        label: _applyLabel(changes),
        fileName: item.name,
        pathTail: pathTailOf(path),
        itemKey: item.id,
        maxAttempts: MetaWriteConfig.maxAttempts(),
        body: (record) => _applyLocked(item, path, changes, record),
      );
      final outcome = await task.future;
      // 结果级失败（exiftool 返回 ok:false 等）也要落进任务终态，带原文。
      task.record.projectResult(outcome.ok, outcome.error);
      return outcome;
    } on Object catch (e) {
      return _remember(item.id, MetaEditResult(ok: false, error: '$e'));
    } finally {
      _busy.remove(item.id);
      notifyListeners();
    }
  }

  /// 批量写入：一条父任务 + N 个子项。供 `runMetaBatch` 顶层入口调用。
  ///
  /// 单条写入也是「只有一个子项的任务」，不另写一套；这里的子项复用 [apply]
  /// 同一条锁、快照、写盘、回写路径。
  Future<MetaBatchOutcome> runBatch({
    required String label,
    required List<MediaItem> items,
    required Map<MetaField, Object?> changes,
    List<MetaSkip> skipped = const [],
  }) async {
    final scheduler = TaskScheduler.instance;
    final parent = scheduler.registerParent(
      label: label,
      fileName: '批量写入',
      maxAttempts: MetaWriteConfig.maxAttempts(),
    );
    return _batchBody(scheduler, parent.id, label, items, changes, skipped);
  }

  Future<MetaBatchOutcome> _batchBody(
    TaskScheduler scheduler,
    String parentId,
    String label,
    List<MediaItem> items,
    Map<MetaField, Object?> changes,
    List<MetaSkip> skipped,
  ) async {
    var ok = 0;
    var failed = 0;
    var skippedCount = skipped.length;
    for (final s in skipped) {
      scheduler.registerSkipped(
        label: label,
        fileName: s.name,
        pathTail: s.pathTail,
        parentId: parentId,
        itemKey: s.id,
        reason: s.reason,
      );
    }
    for (final item in items) {
      // 云端占位计跳过不计失败（2027-01-02 功能坡）：占位是「本批不写入、
      // 不触发下载」的既定口径（批量页预检同），不是写坏了；原因报占位
      // 本身，不再借道下面 absPath 为空的「不在本机索引里」误报。
      if (item.cloudPlaceholder) {
        scheduler.registerSkipped(
          label: label,
          fileName: item.name,
          parentId: parentId,
          itemKey: item.id,
          reason: '云端占位，内容不在本机',
        );
        skippedCount++;
        continue;
      }
      final path = item.absPath;
      if (path == null || path.isEmpty) {
        scheduler.registerSkipped(
          label: label,
          fileName: item.name,
          parentId: parentId,
          itemKey: item.id,
          reason: '这个文件不在本机索引里，改不了',
        );
        failed++;
        continue;
      }
      // 与单条 apply 共用同一把按 id 的锁：入队到终态（含 queued / running /
      // retrying 整段）都占着，重复提交在这里被挡回。锁在 finally 里释放，
      // 提前 return / 抛错 / 超时都不会漏。
      if (_busy.contains(item.id)) {
        scheduler.registerSkipped(
          label: label,
          fileName: item.name,
          pathTail: pathTailOf(path),
          parentId: parentId,
          itemKey: item.id,
          reason: MetaEditResult.busy.error ?? '这个文件正在写入，等它结束',
        );
        skippedCount++;
        continue;
      }
      _busy.add(item.id);
      notifyListeners();
      try {
        final task = scheduler.runObserved<MetaEditResult>(
          _metaWriteTier,
          label: label,
          fileName: item.name,
          pathTail: pathTailOf(path),
          parentId: parentId,
          itemKey: item.id,
          maxAttempts: MetaWriteConfig.maxAttempts(),
          body: (record) => _applyLocked(item, path, changes, record),
        );
        final r = await task.future;
        task.record.projectResult(r.ok, r.error);
        if (r.ok) {
          ok++;
        } else {
          failed++;
        }
      } on Object catch (e) {
        failed++;
        // 子项记录落一条失败终态，避免在飞占位；原文带上。
        scheduler.recordFailure(
          parentId: parentId,
          label: label,
          fileName: item.name,
          pathTail: pathTailOf(path),
          itemKey: item.id,
          reason: '$e',
        );
      } finally {
        _busy.remove(item.id);
        notifyListeners();
      }
    }
    return MetaBatchOutcome(ok: ok, failed: failed, skipped: skippedCount);
  }

  /// 已在本层锁内的写入体：快照 → 带超时重试地写盘 → 回写索引。
  ///
  /// 重试只针对进程级超时；文件被独占、格式不支持、退出码报错等属于确定结论，
  /// 直接失败。重试期间同一文件仍在 [_busy] 锁里，用户插不进来。
  Future<MetaEditResult> _applyLocked(
    MediaItem item,
    String path,
    Map<MetaField, Object?> changes,
    TaskRecord? record,
  ) async {
    MetaSnapshot? snap;
    try {
      // 先拍快照再写。写之前那一刻才是"原来的样子"，写完再拍就没得后悔了。
      snap = await _captureOrNull(path, item.id);
    } on Object {
      snap = null;
    }

    // 在飞任务用启动时的阈值/重试快照，设置中途改动不影响本条任务。
    final maxAttempts = MetaWriteConfig.maxAttempts();
    final timeout = MetaWriteConfig.writeTimeout();
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (attempt > 1 && record != null) {
        record.markRetrying(
          attempt: attempt,
          maxAttempts: maxAttempts,
          reason: '$lastError',
        );
      }

      WriteOutcome? outcome;
      Object? thrown;
      try {
        outcome = await _writer.write(
          MetaWrite(path: path, values: changes),
          timeout: timeout,
        );
      } on TimeoutException catch (e) {
        thrown = e;
      } on Object catch (e) {
        // 非超时异常：不重试，直接失败。
        return _remember(item.id, MetaEditResult(ok: false, error: '$e'));
      }

      if (thrown != null) {
        lastError = thrown;
        if (attempt >= maxAttempts) {
          return _remember(
            item.id,
            MetaEditResult(ok: false, error: _failText('$thrown', attempt, maxAttempts)),
          );
        }
        continue;
      }

      if (outcome!.ok) {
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
      }

      lastError = outcome.error;
      final retryable = isTimeoutError(outcome.error);
      if (!retryable || attempt >= maxAttempts) {
        return _remember(
          item.id,
          MetaEditResult(
            ok: false,
            error: _failText(outcome.error, attempt, maxAttempts),
            written: outcome.written,
            skipped: outcome.skipped,
          ),
        );
      }
      // 超时且还能重试：锁保持住，下一轮重新走一次写入。
    }
    return _remember(
      item.id,
      MetaEditResult(ok: false, error: _failText('$lastError', maxAttempts, maxAttempts)),
    );
  }

  /// 失败文案：原始错误原文保留在前；真的重试过才把重试次数附在后头。
  /// 不许只剩「重试失败」，也不给没重试的失败挂「已重试 0 次」的尾巴。
  String _failText(String? original, int attempt, int maxAttempts) {
    final base = original == null || original.isEmpty ? '未知错误' : original;
    if (attempt <= 1 || maxAttempts <= 1) return base;
    return '$base（已重试 ${attempt - 1} 次 / 共 $maxAttempts 次尝试）';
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
      final task = TaskScheduler.instance.runObserved<MetaEditResult>(
        _metaWriteTier,
        label: '撤销上次修改',
        fileName: item.name,
        pathTail: pathTailOf(item.absPath),
        body: (record) => _undoBody(item, snap),
      );
      final outcome = await task.future;
      task.record.projectResult(outcome.ok, outcome.error);
      return outcome;
    } on Object catch (e) {
      return _remember(item.id, MetaEditResult(ok: false, error: '$e'));
    } finally {
      _busy.remove(item.id);
      notifyListeners();
    }
  }

  /// undo 的写入体：还原快照 → 回写索引。同样只抽出来挂调度器，不改步骤。
  Future<MetaEditResult> _undoBody(MediaItem item, MetaSnapshot snap) async {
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
    }
  }

  /// 任务标签：把改动字段的中文名拼出来，面板一眼看出这条任务在改什么。
  String _applyLabel(Map<MetaField, Object?> changes) {
    final names = changes.keys.map((f) => specOf(f).label).join('、');
    return '写入：$names';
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
    return writableSpecsFor(fmt);
  }

  /// 读这个文件当前的字段值。null = 读不出来（不是"空的"）。
  ///
  /// 必须真读：面板上摆一排空白输入框，用户会以为文件里什么都没有，
  /// 于是把已经正确的标题又填一遍——这比不显示更糟。
  Future<Map<MetaField, Object?>?> readCurrent(MediaItem item) async {
    final path = item.absPath;
    if (path == null || path.isEmpty) return null;
    final fmt = formatOfName(item.name);
    if (specsFor(fmt).isEmpty) return null;
    return _writer.readValues(path, fmt);
  }

  /// 预热读取引擎：表格一打开就调，把常驻进程的冷启动提前到用户还没盯住
  /// 某一行的时候（首次冷启动实测约 450ms，正好卡在「第一行有没有值」上）。
  Future<void> warmUp() => _writer.warmUp();

  /// 上一批批读是否走了「常驻超时 → 一次性重试」的回退路。只给日志用。
  bool get lastReadFellBack => _writer.lastReadFellBack;

  /// 批量读：一次进程读一整屏。
  ///
  /// 逐行读 = 逐行起停 exiftool（单次 280–370ms，几乎全是启动开销），
  /// 一屏 30 行就要 10 秒。这里合并成一条命令，读不出来的项记 null。
  /// 返回以 [MediaItem.cacheKey] 为键，「键不存在」= 这次没请求它。
  Future<Map<String, Map<MetaField, Object?>?>> readMany(
      List<MediaItem> items) async {
    final out = <String, Map<MetaField, Object?>?>{};
    final jobs = <MapEntry<String, MetaFormat>>[];
    final jobKey = <String, String>{}; // path -> cacheKey
    for (final item in items) {
      final path = item.absPath;
      final fmt = formatOfName(item.name);
      // 能不能读由「这个格式有没有字段」决定，而不是「能不能写」：TIFF 与视频
      // 只读，但它们的元数据照样要显示。
      if (path == null ||
          path.isEmpty ||
          specsFor(fmt).isEmpty) {
        out[item.cacheKey] = null;
        continue;
      }
      jobs.add(MapEntry(path, fmt));
      jobKey[path] = item.cacheKey;
    }
    if (jobs.isEmpty) return out;
    final got = await _writer.readValuesMany(jobs);
    got.forEach((path, values) {
      final key = jobKey[path];
      if (key != null) out[key] = values;
    });
    // 引擎把某个路径漏掉了：按读不出算，不留「读了一半」的中间态。
    for (final e in jobKey.entries) {
      out.putIfAbsent(e.value, () => null);
    }
    return out;
  }

  /// 给界面的一句话说明：为什么这个文件不能改。
  String? blockReason(MediaItem item) {
    // 云端占位先于格式判定（0.4 设计 §筛选/批量，2027-01-02 功能坡）：
    // 内容不在本机，写元数据要先整文件取回，批量写入不许静默触发下载；
    // 先报占位，预检才能按占位数与下载量把账讲清。占位条目在索引里，
    // 不能再误报「不在本机索引里」。
    if (item.cloudPlaceholder) return '云端占位，内容不在本机';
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
      case MetaFieldType.seconds:
        // 时长目前只读，这条分支只是为了让类型判断保持穷尽。
        return double.tryParse(text);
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
    if (spec.type == MetaFieldType.seconds) return '$v 秒';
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