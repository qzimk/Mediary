// MED-IARY CONTRACT
// 职责：索引缓存持久化与扫描状态。
// 边界：只管缓存读写与状态形状；扫描逻辑留在 scanner。
// 红线：缓存格式版本只增，旧版必须能迁移或安全重建。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 索引状态与条目存储
//
// 2027-01-01 爬坡拆分第四块：自 bin/mediary_service.dart 机械搬移，
// 注释原样跟随、行为不变，无改名（ScanState / IndexStore / driveKeyOf
// 本就是公开名）。kTag / kIndexVersion 是索引格式常量，随 IndexStore
// 的序列化（toJson / loadFrom）一起搬，bin 侧经 import 继续用原名；
// driveKeyOf 是 IndexStore.driveCounts 的依赖，一并随块走。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'entry.dart';

const String kTag = 'mediary-local-scan';

/// v3：条目多了 `t`（EXIF 拍摄时间）与 `c`（相机）。
/// v4：条目多了 `W/H`（解码后的真实尺寸）、`x`（64 位 dHash，十六进制串）、
///     `g`（平均色）、`lu`（明度）。版本一升旧缓存自动作废，客户端不需要迁移逻辑。
/// v8：EXIF 读取扩到 PNG 的 `eXIf` 块，并把体积门槛从 2048 降到 512。旧缓存里
///     这两类文件的拍摄时间是空的，且「大小+修改时间」没变就不会被重读——
///     不升版本，它们会永远停在空值上。代价是升级后的一次全量重扫。
/// v9：索引按盘记账（`drives`），并把「盘」变成唯一的索引单位——启动不再
///     自动全量扫，每个盘第一次索引必须由用户显式发起。
const int kIndexVersion = 9;

/* ------------------------------------------------------------------ */
/* 索引状态                                                            */
/* ------------------------------------------------------------------ */

/// 扫描状态机：idle → queued → scanning → finalizing →
/// done/cancelled/failed。结束只认终态阶段，不靠计数猜。
/// [found] 是本轮新确认数、[files] 是 preserved+found，两者同一
/// runId 内只增不减；新一轮 runId+1 后 found 从 0 起，界面按
/// runId 分段显示，数字不会跨轮摆动。
class ScanState {
  bool scanning = false;
  String phase = 'idle';
  int runId = 0;
  int found = 0;
  int files = 0;
  String error = '';
  final List<String> queuedDrives = [];

  bool get terminal =>
      phase == 'done' || phase == 'cancelled' || phase == 'failed';

  void reportFound(int base, int total) {
    final f = total - base;
    if (f > found) found = f;
    if (total > files) files = total;
  }

  int dirs = 0;
  int skippedDirs = 0;
  String current = '';

  /// 正在索引哪个盘（大写盘符）。`scanning=false` 时保留最后一个盘。
  String drive = '';

  /// 本轮是「用户显式要的重扫」还是「文件变更后的脏目录增量」。
  /// 界面上这两件事的说法不同，别混成一句话。
  String kind = '';

  bool paused = false;
  bool cancelled = false;

  /// 分段计时（本轮累计）：枚举 / 记账 / 内容补算各占多少。
  /// 优化顺序靠这个定，不靠猜（2026-12-30 索引对齐）。
  /// 口径补记（2027-01-01 索引坡）：enumMs/bookMs 是多 worker 的
  /// worker-毫秒累计（每目录本地计时再累加，见 scanner._walkRoot），
  /// 并行时可超过扫描墙钟；此前共用单个 Stopwatch 记的是并集墙钟，
  /// 与「累计」注释不符，旧读数按墙钟理解、新读数按累计理解，
  /// 两代读数不可直接横比。
  int enumMs = 0;
  int bookMs = 0;
  int backfillMs = 0;

  /// 内容补算进度：文件名层先可用，EXIF/音频/像素后台补。
  int backfillTotal = 0;
  int backfillDone = 0;
  int backfillPending = 0;

  /// 本轮云占位文件数：只记账不探针（读=触发云端下载）。
  int cloudPlaceholders = 0;
  DateTime? startedAt;
  DateTime? finishedAt;

  /// 这一轮已经写完的盘（多盘全量扫描时用来画进度）。
  final List<String> doneDrives = [];

  Map<String, Object?> toJson() => {
        'scanning': scanning,
        'phase': phase,
        'runId': runId,
        'found': found,
        'files': files,
        'error': error,
        'queuedDrives': queuedDrives,
        'dirs': dirs,
        'skippedDirs': skippedDirs,
        'current': current,
        'drive': drive,
        'kind': kind,
        'paused': paused,
        'cancelled': cancelled,
        'doneDrives': doneDrives,
        'enumMs': enumMs,
        'bookMs': bookMs,
        'backfillMs': backfillMs,
        'backfillTotal': backfillTotal,
        'backfillDone': backfillDone,
        'backfillPending': backfillPending,
        'cloudPlaceholders': cloudPlaceholders,
        'startedAt': startedAt?.toIso8601String(),
        'finishedAt': finishedAt?.toIso8601String(),
      };
}

class IndexStore {
  final Map<String, Entry> entries = {};
  final ScanState state = ScanState();
  List<Entry>? _sortedCache;
  DateTime? generatedAt;

  /// 每个盘最后一次索引完成的时间。**索引的单位是盘**：没有这个键的盘
  /// 就是「还没索引过」，界面会把它显示成待索引，而不是悄悄给一份空列表。
  final Map<String, DateTime> driveScanAt = {};

  /// 索引内容版本。应用侧靠它判断「服务端数据变了」，只在真正改动条目时 +1。
  int rev = 0;

  int get total => entries.length;

  /// 每盘条目数。一次遍历算完按 rev 缓存：`/api/drives` 每 12 秒被问一次，
  /// 每个盘各扫一遍二十万条是纯浪费。
  Map<String, int> _driveCounts = const {};
  int _driveCountsRev = -1;

  Map<String, int> get driveCounts {
    if (_driveCountsRev == rev) return _driveCounts;
    final map = <String, int>{};
    for (final e in entries.values) {
      final d = driveKeyOf(e.path);
      map[d] = (map[d] ?? 0) + 1;
    }
    _driveCounts = map;
    _driveCountsRev = rev;
    return map;
  }

  /// 某个盘在索引里的条目数。
  int countOfDrive(String letter) => driveCounts[letter] ?? 0;

  /// 父目录 → 直接位于这一层的条目路径。按 rev 缓存一份。
  ///
  /// 脏目录增量要回答两个问题：「这个目录下已经有条目了吗」「这一层哪些条目
  /// 没了」。早先这两个问题都是「每问一次就把二十万条全扫一遍」，一个目录几
  /// 百个子项乘下来就是上亿次前缀比较——实测把服务进程按在一个核上，`/api/watch`
  /// 十几秒不响应，用户那边的请求全部排队。改成一次建表 + 哈希查找。
  Map<String, List<String>> _byParent = const {};
  int _byParentRev = -1;

  Map<String, List<String>> get byParent {
    if (_byParentRev == rev) return _byParent;
    final map = <String, List<String>>{};
    for (final path in entries.keys) {
      final slash = path.lastIndexOf('/');
      if (slash <= 0) continue;
      (map[path.substring(0, slash)] ??= <String>[]).add(path);
    }
    _byParent = map;
    _byParentRev = rev;
    return map;
  }

  /// 按修改时间倒序的条目列表，排序结果缓存：索引不变时 /api/index 不再
  /// 每次请求都对二十万条做全量排序（排序本身会长时间占住事件循环）。
  List<Entry> get sortedByModified {
    final cached = _sortedCache;
    if (cached != null) return cached;
    final list = entries.values.toList();
    list.sort((a, b) => b.modifiedMs.compareTo(a.modifiedMs));
    _sortedPos = {
      for (var i = 0; i < list.length; i++) list[i].path: i,
    };
    return _sortedCache = list;
  }

  Map<String, int> _sortedPos = const {};

  void replaceAll(Map<String, Entry> next) {
    entries
      ..clear()
      ..addAll(next);
    _sortedCache = null;
    generatedAt = DateTime.now();
    rev++;
  }

  /// 单条替换。批量写元数据会连着改几百条，走 [replaceAll] 等于把整个索引
  /// 换一遍——既没必要，也会让排序缓存每次都被推倒重排。
  void put(Entry e) {
    final prev = entries[e.path];
    entries[e.path] = e;
    // 补算写回不改 modifiedMs、路径不变：原位替换排序缓存那一格，
    // 不推倒重排。旧版每批补算（64 条）rev++ 并清缓存，索引期间
    // 应用一取 /api/index 就在服务事件循环上重排 24 万条（实测
    // ~120ms/次），横幅轮询与打开文件全排在后面。
    final cached = _sortedCache;
    final pos = _sortedPos[e.path];
    if (cached != null &&
        pos != null &&
        prev != null &&
        prev.modifiedMs == e.modifiedMs &&
        pos < cached.length &&
        cached[pos].path == e.path) {
      cached[pos] = e;
    } else {
      _sortedCache = null;
      _sortedPos = const {};
    }
    generatedAt = DateTime.now();
    rev++;
  }

  /// 补算写回：不抬 rev（批末统一抬）、不推倒排序缓存。
  void putBackfill(Entry e) {
    final prev = entries[e.path];
    entries[e.path] = e;
    final cached = _sortedCache;
    final pos = _sortedPos[e.path];
    if (cached != null &&
        pos != null &&
        prev != null &&
        prev.modifiedMs == e.modifiedMs &&
        pos < cached.length &&
        cached[pos].path == e.path) {
      cached[pos] = e;
    } else if (cached != null) {
      _sortedCache = null;
      _sortedPos = const {};
    }
  }

  /// 单条摘除（文件被删掉了）。返回被摘掉的那条，没摘到返回 null。
  Entry? remove(String path) {
    final gone = entries.remove(path);
    if (gone != null) {
      _sortedCache = null;
      generatedAt = DateTime.now();
      rev++;
    }
    return gone;
  }

  Map<String, Object?> toJson(List<String> roots) => {
        'tag': kTag,
        'version': kIndexVersion,
        'generatedAt': (generatedAt ?? DateTime.now()).toIso8601String(),
        'roots': roots,
        'stats': {'total': total},
        'drives': {
          for (final e in driveScanAt.entries) e.key: e.value.toIso8601String(),
        },
        'files': entries.values.map((e) => e.toJson()).toList(growable: false),
      };

  void loadFrom(Map<String, dynamic> map) {
    final raw = map['files'];
    if (raw is! List) return;
    final next = <String, Entry>{};
    for (final item in raw) {
      if (item is! Map) continue;
      final entry = Entry.fromJson(item.cast<String, dynamic>());
      if (entry != null) next[entry.path] = entry;
    }
    entries
      ..clear()
      ..addAll(next);
    _sortedCache = null;
    final at = map['generatedAt'];
    generatedAt = at is String ? DateTime.tryParse(at) : null;
    driveScanAt.clear();
    final drives = map['drives'];
    if (drives is Map) {
      drives.forEach((k, v) {
        final t = v is String ? DateTime.tryParse(v) : null;
        if (t != null) driveScanAt['$k'] = t;
      });
    }
    // 老缓存（v8 及以前）没有按盘记账。里面已经有条目的盘，就是「在
    // generatedAt 那一刻索引过」——按这个补齐，否则升级后每个盘都会被判成
    // 「从没索引过」，界面上每进一个盘都要弹一次许可条。
    final stamp = generatedAt ?? DateTime.now();
    for (final d in driveCounts.keys) {
      if (d == '/') continue;
      driveScanAt.putIfAbsent(d, () => stamp);
    }
  }
}

/// 路径属于哪个盘（大写盘符字母）。非 Windows 路径统一归到 `/`。
String driveKeyOf(String path) {
  if (path.length < 2 || path.codeUnitAt(1) != 0x3A /* : */) return '/';
  var c = path.codeUnitAt(0);
  if (c >= 0x61 && c <= 0x7A) c -= 0x20;
  if (c < 0x41 || c > 0x5A) return '/';
  return String.fromCharCode(c);
}
