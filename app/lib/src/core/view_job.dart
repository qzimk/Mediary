// MED-IARY CONTRACT
// 职责：维护 view_job.dart 已声明的公开接口及其现有单一职责。
// 边界：保持纯数据/纯逻辑，不引入 dart:io、网络、平台通道或 Flutter UI。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:typed_data';

import '../attention.dart';
import '../models.dart';
import '../mute_rules.dart';
import 'filter_rules.dart';
import 'sort/natural.dart';

export 'filter_rules.dart' show autoTagsOf;

/// 构视图（scan / sort / sink）的唯一实现。
///
/// 为什么要单独成文件：这段活以前写在 `Library` 里，和界面代码绑在一起，
/// 于是「把 20 万条的扫描搬进后台 isolate」就等于把整个 Library 搬走。
/// 现在它只依赖 `MediaItem` + 纯函数规则，于是**同一份代码**可以有两种跑法：
///
///   * 后台 isolate：`ViewJobRunner.step()` 之间只让出事件循环，不碰帧；
///   * UI isolate：同样的 `step()`，只是每片之后 `await` 一次让出。
///
/// 两种跑法共用同一个实现，语义不会分叉——这是「搬到后台」不改变产品行为
/// 的唯一可靠办法。

/// 一次构视图需要的全部输入。
///
/// 必须可跨 isolate 传递：只放 String / int / bool / List / Map / Set，
/// 不放闭包、不放 RegExp（`MuteRule` 因此序列化成裸描述）。
class ViewJobSpec {
  ViewJobSpec({
    required this.page,
    required this.query,
    required this.filterExts,
    required this.filterQuick,
    required this.advConds,
    required this.advMode,
    required this.filterFav,
    required this.filterSize,
    required this.filterTime,
    required this.filterTag,
    required this.filterGroup,
    required this.isCollectionPage,
    required this.collectionRels,
    required this.hiddenExts,
    required this.tags,
    required this.favorites,
    required this.recent,
    required this.detailSeen,
    required this.viewCounts,
    required this.attentionOverrides,
    required this.muteRules,
    required this.sortId,
    required this.recentMode,
    required this.cut,
    required this.attentionSink,
    required this.showHidden,
    required this.muteSink,
    required this.scopedPage,
    required this.ordered,
    required this.centreFirst,
    required this.nowMs,
    required this.orderKey,
    required this.version,
  });

  final String page;
  final String query;
  /// 格式精细筛选（扩展名多选，空 = 不限）。左边类型已定大类，
  /// 筛选里不再给文件类型，只在当前板块内精细到格式。
  final Set<String> filterExts;

  /// 快捷筛选 id 集合（kQuickFilters），多选为与。
  final Set<String> filterQuick;

  /// 高级条件裸描述 [field, op, value]，口径见 filter_rules。
  final List<List<Object?>> advConds;

  /// 高级条件组合：all = 全部满足，any = 任一满足。
  final String advMode;
  final bool filterFav;
  final String? filterSize;
  final String? filterTime;
  final String? filterTag;

  /// `MediaGroup.name`，null = 看整个中心。
  final String? filterGroup;

  /// 集合页（`col:`）：命中集合由 [collectionRels] 决定。
  final bool isCollectionPage;
  final Set<String> collectionRels;

  /// 展示口径：全局隐藏 ∪ 本视图隐藏，合起来一份。
  final Set<String> hiddenExts;

  final Map<String, List<String>> tags;
  final Set<String> favorites;
  final Map<String, int> recent;
  final Map<String, int> detailSeen;
  final Map<String, int> viewCounts;
  final Map<String, String> attentionOverrides;

  /// `[id, label, enabled, byName, needles]`，按这个顺序取字段。
  final List<List<Object?>> muteRules;

  final String sortId;
  final String recentMode;
  final int cut;
  final bool attentionSink;
  final bool showHidden;
  final bool muteSink;

  /// 全景页（这台电脑 / 全部文件 / 盘 / 来源）不做关注度筛选。
  final bool scopedPage;

  /// 要不要一份排好序的完整列表（时间轴不需要）。
  final bool ordered;

  /// 分组为「按分类」且是有序视图时，还要按中心分段一次。
  final bool centreFirst;

  final int nowMs;

  /// 全库顺序表的缓存键。只跟排序键和数据版本有关，与看哪一页无关。
  final String orderKey;

  /// 数据版本：镜子和这份 spec 必须来自同一版数据，否则结果按被丢弃处理。
  final int version;
}

/// 一次构视图的结果。`order` 是 `rows` 的下标，按最终展示顺序排列。
class ViewJobOutcome {
  ViewJobOutcome({
    required this.order,
    required this.scanned,
    required this.matched,
    required this.low,
    required this.muted,
    required this.hidden,
    required this.version,
    this.dayKeys,
    this.dayGroups,
  });

  final Int32List order;
  final int scanned;
  final int matched;
  final int low;
  final int muted;
  final int hidden;
  final int version;

  /// 时间轴用：每天的条目下标分组，与 [dayKeys] 一一对应（`y*10000+m*100+d`）。
  final Int32List? dayKeys;
  final List<Int32List>? dayGroups;
}

/// 可恢复的分片执行器。
///
/// 每个 [step] 只做一小段同步工作就返回，调用方决定两片之间是「让出事件循环」
/// 还是「睡一帧」。这样同一段逻辑既能跑在后台 isolate（让出即可），也能在
/// isolate 不可用时退回 UI（让出 + 检查取消）。
class ViewJobRunner {
  ViewJobRunner(this.rows, this.spec, {this.smartTest});

  final List<MediaItem> rows;
  final ViewJobSpec spec;

  /// 智能集（`smart:` 页）的判定。闭包传不进 isolate，所以只有 UI 路径会给。
  final bool Function(MediaItem item, DateTime now)? smartTest;

  late final String _queryLower = spec.query.toLowerCase();
  late final List<AdvCond> _advDecoded = [
    for (final raw in spec.advConds) AdvCond.decode(raw)
  ];
  bool _decoded = false;

  final List<int> _matched = <int>[];
  final Map<int, List<int>> _days = <int, List<int>>{};

  Int32List? _order;
  int _cursor = 0;
  int _stage = 0;
  int _sortWidth = 1;
  int _sortLeft = 0;
  bool _inMerge = false;
  int _sortI = 0;
  int _sortJ = 0;
  int _sortMid = 0;
  int _sortRight = 0;
  int _sortK = 0;
  Int32List? _src;
  Int32List? _dst;

  int _hidden = 0;
  int _low = 0;
  int _muted = 0;
  int _scanned = 0;

  /// 扫描进度（已看过的条数 / 已命中的条数），底栏进度条读它。
  int get scannedSoFar => _scanned;
  int get matchedSoFar => _matched.length;
  bool get finished => _stage == 9;

  /* ---------------- 页面判定 ---------------- */

  static const int _pgDevice = 0;
  static const int _pgCenter = 1;
  static const int _pgSource = 2;
  static const int _pgPath = 3;
  static const int _pgDrive = 4;
  static const int _pgCollection = 5;
  static const int _pgSmart = 6;
  static const int _pgCategory = 7;
  static const int _pgFavorites = 8;
  static const int _pgRecent = 9;
  static const int _pgAll = 10;

  int _pgMode = _pgAll;
  String _pgArg = '';
  bool _pgRecentPreviewed = false;
  String _pgCategoryName = '';

  void _decodePage() {
    final page = spec.page;
    _pgArg = '';
    if (page == 'all') {
      _pgMode = _pgDevice;
      return;
    }
    if (page == kDevicePage) {
      _pgMode = _pgDevice;
      return;
    }
    if (page.startsWith('center:')) {
      _pgMode = _pgCenter;
      _pgArg = page.substring(7);
      return;
    }
    if (page.startsWith('source:')) {
      _pgMode = _pgSource;
      _pgArg = page.substring(7);
      return;
    }
    if (page.startsWith('path:')) {
      _pgMode = _pgPath;
      _pgArg = normalizeViewPath(page.substring(5));
      return;
    }
    if (page.startsWith('drive:')) {
      _pgMode = _pgDrive;
      _pgArg = page.substring(6).toUpperCase();
      return;
    }
    if (page.startsWith('col:')) {
      _pgMode = _pgCollection;
      return;
    }
    if (page.startsWith('smart:')) {
      _pgMode = _pgSmart;
      _pgArg = page.substring(6);
      return;
    }
    switch (page) {
      case 'photo':
      case 'video':
      case 'audio':
      case 'document':
      case 'code':
        _pgMode = _pgCategory;
        _pgCategoryName = page;
        return;
      case 'favorites':
        _pgMode = _pgFavorites;
        return;
      case 'recent':
        _pgMode = _pgRecent;
        _pgRecentPreviewed = spec.recentMode == 'previewed';
        return;
    }
    _pgMode = _pgAll;
  }

  bool _inPage(MediaItem i) {
    if (!isCollectedExt(i.ext)) return false;
    switch (_pgMode) {
      case _pgDevice:
        return true;
      case _pgCenter:
        if (!inCenter(i, MediaCenter.values.byName(_pgArg))) return false;
        final g = spec.filterGroup;
        return g == null || groupOf(i).name == g;
      case _pgSource:
        return i.sourceId == _pgArg;
      case _pgPath:
        // 递归：这个目录本身 + 它下面所有层级（子目录、孙目录……）。
        // 用前缀比对并卡住路径边界，`C:/Foo` 不会把 `C:/Foobar` 里的文件吞进来。
        return _inPathTree(i.dir, _pgArg);
      case _pgDrive:
        return driveOfItem(i) == _pgArg;
      case _pgCollection:
        return true;
      case _pgSmart:
        final t = smartTest;
        if (t == null) {
          for (final s in kViewJobSmartIds) {
            if (s == _pgArg) return _matchSmartById(s, i);
          }
          return true;
        }
        return t(i, DateTime.fromMillisecondsSinceEpoch(spec.nowMs));
      case _pgCategory:
        return i.kind.category == _pgCategoryName;
      case _pgFavorites:
        return spec.favorites.contains(i.rel);
      case _pgRecent:
        return _pgRecentPreviewed
            ? spec.recent.containsKey(i.rel)
            : spec.detailSeen.containsKey(i.rel);
      default:
        return true;
    }
  }

  /// 智能集的判定与 `kSmartSets` 一一对应（后台拿不到闭包，只能按 id 复算）。
  bool _matchSmartById(String id, MediaItem i) {
    switch (id) {
      case 'recent7':
        return spec.nowMs - i.modified.millisecondsSinceEpoch <
            7 * 24 * 3600 * 1000;
      case 'big':
        return i.size > 100 * 1024 * 1024;
      case 'hires':
        return i.kind == MediaKind.image && (i.width ?? 0) >= 3000;
      case 'motion':
        return i.ext == 'gif' ||
            (i.kind == MediaKind.video && (i.duration ?? 999) < 30);
      case 'ready':
        return i.previewable;
      case 'rare':
        return !i.previewable;
    }
    return true;
  }

  bool _matchQuery(MediaItem i) {
    if (spec.query.isEmpty) return true;
    final q = _queryLower;
    if (i.name.toLowerCase().contains(q)) return true;
    if (i.rel.toLowerCase().contains(q)) return true;
    if (i.ext == q) return true;
    if (i.kind.label.contains(q)) return true;
    final itemTags = spec.tags[i.rel];
    if (itemTags != null && itemTags.any((t) => t.toLowerCase().contains(q))) {
      return true;
    }
    return false;
  }

  bool _matchFilters(MediaItem i) {
    if (spec.hiddenExts.contains(i.ext)) return false;
    if (!spec.showHidden && _isAttentionHidden(i)) return false;
    if (spec.filterExts.isNotEmpty && !spec.filterExts.contains(i.ext)) {
      return false;
    }
    if (spec.filterQuick.isNotEmpty) {
      final own = spec.tags[i.rel] ?? const <String>[];
      for (final q in spec.filterQuick) {
        if (!matchQuick(i, q, ownTags: own)) return false;
      }
    }
    if (spec.advConds.isNotEmpty &&
        !matchAdvConds(i, _advDecoded, spec.advMode,
            ownTags: spec.tags[i.rel] ?? const <String>[],
            attentionScore: () => _attentionOf(i).score)) {
      return false;
    }
    if (spec.filterFav && !spec.favorites.contains(i.rel)) return false;
    final size = spec.filterSize;
    if (size != null) {
      final s = i.size;
      switch (size) {
        case 'small':
          if (s >= 1024 * 1024) return false;
        case 'mid':
          if (s < 1024 * 1024 || s >= 20 * 1024 * 1024) return false;
        case 'big':
          if (s < 20 * 1024 * 1024 || s >= 100 * 1024 * 1024) return false;
        case 'huge':
          if (s < 100 * 1024 * 1024) return false;
      }
    }
    final time = spec.filterTime;
    if (time != null) {
      final now = DateTime.fromMillisecondsSinceEpoch(spec.nowMs);
      switch (time) {
        case 'today':
          if (dayKey(i.when) != dayKey(now)) return false;
        case 'week':
          if (now.difference(i.when).inDays > 7) return false;
        case 'month':
          if (now.difference(i.when).inDays > 31) return false;
        case 'year':
          if (now.difference(i.when).inDays > 366) return false;
      }
    }
    final tag = spec.filterTag;
    if (tag != null) {
      final own = spec.tags[i.rel] ?? const <String>[];
      if (!own.contains(tag) && !autoTagsOf(i).contains(tag)) return false;
    }
    return true;
  }

  /* ---------------- 关注度 ---------------- */

  /// 关注度打分缓存。**跨 job 保留**：同一版数据下切页 ×13，每页都重打一遍
  /// 20 万条的分就是切页延迟里最大的一块（实测中心页 866ms → 50ms 级）。
  /// 失效口径与 `Library._attnCache` 一致：数据版本 / 关注度版本 / 依据表变化。
  static final Map<String, Attention> _attnCache = <String, Attention>{};
  static String _attnKey = '';

  Map<String, Attention> get _attn {
    if (_attnKey == spec.orderKey) return _attnCache;
    _attnCache.clear();
    _attnKey = spec.orderKey;
    return _attnCache;
  }

  /// 每个目录多少条。只跟数据版本有关，所以跨 job 缓存——否则每切一次页都
  /// 要把 20 万条再数一遍（30–50ms × 每次切页）。
  static Map<String, int>? _fanoutCache;
  static String _fanoutKey = '';

  Map<String, int> get _fanoutOf {
    final key = '${spec.version}|${rows.length}';
    final cached = _fanoutCache;
    if (cached != null && _fanoutKey == key) return cached;
    final map = <String, int>{};
    for (final i in rows) {
      map[i.dir] = (map[i.dir] ?? 0) + 1;
    }
    _fanoutKey = key;
    return _fanoutCache = map;
  }

  Attention _attentionOf(MediaItem i) {
    final manual = spec.attentionOverrides[i.rel];
    if (manual == 'keep') return const Attention(100, ['你手动标记为关注']);
    if (manual == 'mute') return const Attention(0, ['你手动标记为不关注']);
    final cached = _attn[i.rel];
    if (cached != null) return cached;
    final a = AttentionScorer(
      viewCounts: spec.viewCounts,
      detailSeen: spec.detailSeen,
      recent: spec.recent,
      favorites: spec.favorites,
    ).score(i, _fanoutOf[i.dir] ?? 0);
    _attn[i.rel] = a;
    return a;
  }

  bool _isAttentionHidden(MediaItem i) {
    if (!spec.scopedPage) return false;
    if (spec.cut <= 0) return false;
    final manual = spec.attentionOverrides[i.rel];
    if (manual == 'keep') return false;
    if (manual == 'mute') return true;
    return _attentionOf(i).score < spec.cut;
  }

  /* ---------------- 不关注目录 ---------------- */

  List<MuteRule>? _muteDirs;
  List<MuteRule>? _muteNames;
  final Map<String, String?> _muteByDir = <String, String?>{};

  void _ensureMuteRules() {
    if (_muteDirs != null) return;
    final dirs = <MuteRule>[];
    final names = <MuteRule>[];
    for (final raw in spec.muteRules) {
      if (raw[2] != true) continue;
      final needles = (raw[4] as List).cast<String>();
      final rule = MuteRule(
        id: raw[0] as String,
        label: raw[1] as String,
        needles: needles,
        scope: raw[3] == true ? MuteScope.name : MuteScope.dir,
      );
      if (rule.byName) {
        names.add(rule);
      } else {
        dirs.add(rule);
      }
    }
    _muteDirs = dirs;
    _muteNames = names;
  }

  bool _isMuted(MediaItem i) {
    _ensureMuteRules();
    final dirRules = _muteDirs!;
    final d = i.dir;
    String? hit;
    if (d.isEmpty) {
      hit = matchMuteRule(dirRules, i.rel);
    } else if (_muteByDir.containsKey(d)) {
      hit = _muteByDir[d];
    } else {
      hit = matchMuteRule(dirRules, d);
      _muteByDir[d] = hit;
    }
    if (hit != null) return true;
    final nameRules = _muteNames!;
    if (nameRules.isEmpty) return false;
    return matchMuteRule(nameRules, i.name) != null;
  }

  /* ---------------- 排序 ---------------- */

  int _compare(MediaItem a, MediaItem b) {
    switch (spec.sortId) {
      case 'modified-asc':
        return a.modified.compareTo(b.modified);
      case 'attention':
        final d = _attentionOf(b).score.compareTo(_attentionOf(a).score);
        return d != 0 ? d : b.when.compareTo(a.when);
      case 'name-asc':
        return naturalCompare(a.name, b.name);
      case 'name-desc':
        return naturalCompare(b.name, a.name);
      case 'size-desc':
        return b.size.compareTo(a.size);
      case 'size-asc':
        return a.size.compareTo(b.size);
      case 'type':
        return (a.kind.label + a.ext).compareTo(b.kind.label + b.ext);
      case 'modified-desc':
      default:
        return b.modified.compareTo(a.modified);
    }
  }

  static Int32List? _orderCache;
  static String _orderKeyCache = '\u0000';

  /// 全库顺序表。排序键没变就直接命中——切页不再重排 20 万条。
  Int32List? _cachedOrder() {
    final hit = _orderCache;
    if (hit != null &&
        _orderKeyCache == spec.orderKey &&
        hit.length == rows.length) {
      return hit;
    }
    return null;
  }

  void _startSort() {
    final n = rows.length;
    final src = Int32List(n);
    for (var i = 0; i < n; i++) {
      src[i] = i;
    }
    _src = src;
    _dst = Int32List(n);
    _sortWidth = 1;
    _sortLeft = 0;
    _inMerge = false;
    if (n <= 256) {
      // 小列表直接排，分片反而更贵。
      final box = List<int>.generate(n, (i) => i);
      box.sort((a, b) => _compare(rows[a], rows[b]));
      for (var i = 0; i < n; i++) {
        src[i] = box[i];
      }
      _srtDone = true;
      _finishSort();
    }
  }

  bool _srtDone = false;

  void _finishSort() {
    _order = _src;
    _orderCache = _src;
    _orderKeyCache = spec.orderKey;
  }

  /// 归并排序的一片：最多处理 [budget] 次比较/搬移。
  /// 返回 true 表示排完了。
  bool _sortStep(int budget) {
    if (_srtDone) return true;
    final n = rows.length;
    var ops = 0;
    while (_sortWidth < n) {
      while (_sortLeft < n) {
        if (!_inMerge) {
          _sortMid = (_sortLeft + _sortWidth).clamp(0, n);
          _sortRight = (_sortLeft + _sortWidth * 2).clamp(0, n);
          _sortI = _sortLeft;
          _sortJ = _sortMid;
          _sortK = _sortLeft;
          if (_sortJ >= _sortRight) {
            _sortLeft += _sortWidth * 2;
            continue;
          }
          _inMerge = true;
        }
        final src = _src!;
        final dst = _dst!;
        while (_sortI < _sortMid && _sortJ < _sortRight) {
          if (_compare(rows[src[_sortI]], rows[src[_sortJ]]) <= 0) {
            dst[_sortK++] = src[_sortI++];
          } else {
            dst[_sortK++] = src[_sortJ++];
          }
          if (++ops >= budget) return false;
        }
        while (_sortI < _sortMid) {
          dst[_sortK++] = src[_sortI++];
          if (++ops >= budget) return false;
        }
        while (_sortJ < _sortRight) {
          dst[_sortK++] = src[_sortJ++];
          if (++ops >= budget) return false;
        }
        _inMerge = false;
        _sortLeft += _sortWidth * 2;
      }
      final tmp = _src!;
      _src = _dst;
      _dst = tmp;
      _sortWidth *= 2;
      _sortLeft = 0;
    }
    _srtDone = true;
    _finishSort();
    return true;
  }

  /* ---------------- 分片驱动 ---------------- */

  /// 跑一片，返回**是否还需要继续**。
  ///
  /// 阶段：0 排序准备 → 1 扫描 → 2 按中心分段 → 3 关注度沉底 → 4 不关注沉底
  /// → 9 收尾。每片都从游标处接着跑，不重复不丢项。
  bool step([int budget = 16384]) {
    if (!_decoded) {
      _decodePage();
      _decoded = true;
    }
    switch (_stage) {
      case 0:
        if (!spec.ordered) {
          _order = null;
          _stage = 1;
          return true;
        }
        final hit = _cachedOrder();
        if (hit != null) {
          _order = hit;
          _stage = 1;
          return true;
        }
        if (_src == null) {
          _startSort();
        }
        if (_srtDone) {
          _stage = 1;
          return true;
        }
        if (_sortStep(budget)) _stage = 1;
        return true;

      case 1:
        return _scanStep(budget);

      case 2:
        _centreFirstStep();
        _stage = 3;
        return true;

      case 3:
        return _attentionSinkStep(budget);

      case 4:
        return _muteSinkStep(budget);

      case 9:
        return false;
    }
    return false;
  }

  bool _scanStep(int budget) {
    final order = _order;
    final total = order?.length ?? rows.length;
    final cut = spec.cut;
    final dayMap = spec.ordered ? null : _days;
    var processed = 0;
    while (_cursor < total) {
      final index = order == null ? _cursor : order[_cursor];
      final item = rows[index];
      final inPage = spec.isCollectionPage
          ? spec.collectionRels.contains(item.rel)
          : _inPage(item);
      if (inPage && _matchQuery(item)) {
        if (cut > 0 && _isAttentionHidden(item)) _hidden++;
        if (_matchFilters(item)) {
          _matched.add(index);
          if (dayMap != null) {
            final t = item.when;
            final dk = t.year * 10000 + t.month * 100 + t.day;
            (dayMap[dk] ??= <int>[]).add(index);
          }
        }
      }
      _cursor++;
      _scanned = _cursor;
      if (++processed >= budget) return true;
    }
    _stage = spec.centreFirst ? 2 : 3;
    return true;
  }

  void _centreFirstStep() {
    if (_matched.isEmpty) return;
    final visual = <int>[];
    final audio = <int>[];
    final other = <int>[];
    for (final i in _matched) {
      switch (centerOf(rows[i])) {
        case MediaCenter.visual:
          visual.add(i);
        case MediaCenter.audio:
          audio.add(i);
        case MediaCenter.other:
          other.add(i);
      }
    }
    _matched
      ..clear()
      ..addAll(visual)
      ..addAll(audio)
      ..addAll(other);
  }

  int _sinkCursor = 0;
  List<int> _lowBuf = <int>[];
  List<int> _highBuf = <int>[];

  bool _attentionSinkStep(int budget) {
    final cut = spec.cut;
    final shouldSink = spec.ordered &&
        spec.scopedPage &&
        cut <= 0 &&
        spec.attentionSink &&
        spec.sortId != 'attention';
    if (!shouldSink) {
      if (!spec.ordered) {
        _stage = 4;
        return true;
      }
      var n = 0;
      while (_sinkCursor < _matched.length) {
        final i = _matched[_sinkCursor++];
        final item = rows[i];
        if (_isAttentionHidden(item) ||
            _attentionOf(item).score < kAttentionLow) {
          _low++;
        }
        if (++n >= budget) return true;
      }
      _stage = 4;
      return true;
    }
    var n = 0;
    while (_sinkCursor < _matched.length) {
      final i = _matched[_sinkCursor++];
      if (_attentionOf(rows[i]).score < kAttentionLow) {
        _low++;
        _lowBuf.add(i);
      } else {
        _highBuf.add(i);
      }
      if (++n >= budget) return true;
    }
    if (_lowBuf.isNotEmpty) {
      _matched
        ..clear()
        ..addAll(_highBuf)
        ..addAll(_lowBuf);
    }
    _lowBuf = <int>[];
    _highBuf = <int>[];
    _sinkCursor = 0;
    _stage = 4;
    return true;
  }

  bool _muteSinkStep(int budget) {
    final keep = <int>[];
    final muted = <int>[];
    if (!spec.ordered) {
      for (final i in _matched) {
        if (_isMuted(rows[i])) _muted++;
      }
      _stage = 9;
      return false;
    }
    var n = 0;
    while (_sinkCursor < _matched.length) {
      final i = _matched[_sinkCursor++];
      if (_isMuted(rows[i])) {
        _muted++;
        if (spec.muteSink) muted.add(i);
      } else if (spec.muteSink) {
        keep.add(i);
      }
      if (++n >= budget) return true;
    }
    if (spec.muteSink && muted.isNotEmpty) {
      _matched
        ..clear()
        ..addAll(keep)
        ..addAll(muted);
    }
    _stage = 9;
    return false;
  }

  ViewJobOutcome finish() {
    final order = Int32List.fromList(_matched);
    Int32List? dayKeys;
    List<Int32List>? dayGroups;
    if (_days.isNotEmpty) {
      final keys = _days.keys.toList();
      dayKeys = Int32List.fromList(keys);
      dayGroups = [
        for (final k in keys) Int32List.fromList(_days[k]!),
      ];
    }
    return ViewJobOutcome(
      order: order,
      scanned: _scanned,
      matched: _matched.length,
      low: _low,
      muted: _muted,
      hidden: _hidden,
      version: spec.version,
      dayKeys: dayKeys,
      dayGroups: dayGroups,
    );
  }

  /// 一次跑完（后台 isolate 用：没有帧要保，不必让出）。
  ViewJobOutcome runAll({int budget = 32768}) {
    while (step(budget)) {}
    return finish();
  }
}

const String kDevicePage = 'device';

const List<String> kViewJobSmartIds = <String>[
  'recent7',
  'big',
  'hires',
  'motion',
  'ready',
  'rare',
];

/// 与 `Library.normalizeDir` 同一口径（引擎不依赖那个类，所以复制这一小段）。
String normalizeViewPath(String path) {
  var s = path.replaceAll('\\', '/');
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.length == 2 && s[1] == ':') s = '$s/';
  return s.toLowerCase();
}

const List<String> _driveLetters = <String>[
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z'
];

/// [dir] 是否等于 [root] 或位于其下（递归口径）。
///
/// 不写成 `normalizeViewPath(dir).startsWith(root)`：那要给每条 item 现造一个
/// 规范化字符串，20 万条就是 20 万次 `replaceAll` + `toLowerCase`。这里只读
/// code unit，逐字符比较、`/` 与 `\` 等价、ASCII 大小写折叠，零分配；
/// 前缀之后的第一个字符必须是分隔符，所以 `c:/foo` 不会匹配 `c:/foobar`。
/// [root] 必须是 [normalizeViewPath] 的结果（小写、`/`、盘根带尾斜杠）。
bool _inPathTree(String dir, String root) {
  if (root.isEmpty || dir.length < root.length) return false;
  for (var k = 0; k < root.length; k++) {
    if (!_samePathChar(dir.codeUnitAt(k), root.codeUnitAt(k))) return false;
  }
  if (dir.length == root.length) return true;
  // 盘根（`c:/`）后面直接跟子项名，不需要额外的分隔符。
  if (root.endsWith('/')) return true;
  final next = dir.codeUnitAt(root.length);
  return next == 0x2F /* / */ || next == 0x5C /* \ */;
}

bool _samePathChar(int a, int b) {
  if (a == b) return true;
  if (a == 0x5C) a = 0x2F;
  if (b == 0x5C) b = 0x2F;
  if (a == b) return true;
  if (a >= 0x41 && a <= 0x5A) a += 0x20;
  if (b >= 0x41 && b <= 0x5A) b += 0x20;
  return a == b;
}

String? driveOfItem(MediaItem i) {
  final d = i.dir;
  if (d.length < 2 || d.codeUnitAt(1) != 0x3A) return null;
  var c = d.codeUnitAt(0);
  if (c >= 0x61 && c <= 0x7A) c -= 0x20;
  if (c < 0x41 || c > 0x5A) return null;
  return _driveLetters[c - 0x41];
}
