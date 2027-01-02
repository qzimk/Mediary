// MED-IARY CONTRACT
// 职责：视口窗口模型：真实尺寸与未知数量分开记账。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 视口窗口模型：真实尺寸与未知数量分开记账。
///
/// 背景（为什么不再"滚到底加载下一批"）：
///
/// 本地索引已经把「一共多少个文件」提前算清了。所以本地视图不需要"加载更多"
/// 这种网络分页的语义——它只需要知道**当前视口附近有哪几条是实体**，其余
/// 位置按"还有多少个"占位。占位项不假定宽度/高度：未知就是未知，绝不伪造
/// 一个尺寸再让真实尺寸去顶替它。
///
/// 但这样就产生一个必须解决的副作用：占位换成实体时，尺寸几乎一定变。
/// 如果什么都不做，用户正在看的那张卡会随之上移/下移——这就是"自动漂移"。
///
/// 解决办法是浏览器圈里成熟的 **scroll anchoring**：记住视口顶部那一个
/// 实体单元，任何"这一个单元之前的总高度"发生变化时，把滚动偏移按差值补
/// 回来。于是上方怎么长怎么缩都与用户无关，屏幕内容钉在原地。
///
/// 本文件是纯算术，不依赖 Flutter，便于单测。UI 侧只负责：
/// 1) 报告某个单元被量到的真实高度；2) 在滚动时问"该保留哪一段"；
/// 3) 把 [AnchorGuard.delta] 应用到 ScrollController。
library;

/// 一个布局单元（瀑布流的一列卡、行式瀑布流的一整行、网格的一整行）。
///
/// 单元而不是条目：行式瀑布流里一行有多张图，量到的是"这一行有多高"，
/// 拿单品去记账会和实际布局对不上。
typedef UnitIndex = int;

/// 尺寸账本。
///
/// - 已量到的单元：记确切值（含与下一单元之间的间距）。
/// - 未量到的单元：按滚动平均估。
/// - 从未量到任何单元时用一个种子值，保证占位区不是 0 高（0 高会让滚动条
///   一开始就贴满轨道，然后随着加载突然缩短，比估错更难看）。
class ExtentLedger {
  ExtentLedger({this.total = 0, double seed = 280}) : _seed = seed;

  /// 单元总数。窗口化之后它不随滚动变化——它就是"一共有多少个"。
  int total;

  double _seed;

  /// 实测值。key 是单元下标。
  final Map<UnitIndex, double> _measured = {};

  /// 最近一次实测值（用于给新增单元一个贴近现实的初值，避免全库平均被
  /// 早期的大图/小图带偏）。
  double _last = 0;

  /// **冻结**的平均值。
  ///
  /// 这是整套模型的关键：占位区的高度必须在一段布局内保持不变。如果每量到
  /// 一张卡就重算全库平均，所有未加载格子都会跟着变尺寸，锚点上方的高度
  /// 也跟着变——用户看到的正是"卡片自己漂"。所以实测只入账，不影响平均；
  /// 只有调用 [reseat]（换布局、换筛选、用户停手）才允许平均值跳一次。
  double? _frozen;

  /// 待提交的样本：合计与个数。
  double _sum = 0;
  int _samples = 0;

  /// 单个单元的代表尺寸。没有冻结值也没有样本时用种子值。
  double get average => _frozen ?? _seed;

  /// 是否有实测样本（含未提交的）。
  bool get hasSamples => _frozen != null || _samples > 0;

  /// 已量到的单元数量。
  int get measuredCount => _measured.length;

  /// 提交当前样本，重算冻结平均。返回新的平均值。
  ///
  /// 调用方必须在调用**之前**捕获锚点、之后重新捕获——平均值一跳，占位区
  /// 整体换高，中间那一下不属于"局部加载"，不该由 [AnchorGuard] 去补。
  double reseat() {
    if (_samples > 0) {
      final mean = _sum / _samples;
      final base = _frozen ?? _seed;
      // 先验 4 个样本压在旧值上：一张极端长图拉不动整库估计。
      _frozen = (_sum + base * 4) / (_samples + 4);
      // 防御：平均再怎么修，也不该比旧值偏离一个数量级。
      _frozen = (_frozen!).clamp(mean * 0.5, mean * 2.0);
      _sum = 0;
      _samples = 0;
    }
    return average;
  }

  /// 单元 [u] 的尺寸：量过用实测，没量过用平均。
  double extentOf(UnitIndex u) => _measured[u] ?? average;

  /// 单元 [u] 的尺寸是否已知。
  bool isKnown(UnitIndex u) => _measured.containsKey(u);

  /// 记录一次实测。返回尺寸变化的差值（新 - 旧），调用方可据此判断是否
  /// 需要补偿。第一次量到时差值按"实测 - 当时用于占位的估计"计。
  ///
  /// 同一格会被反复量到（每次重排都会把在窗的卡片再记一遍），所以这里按
  /// "替换"处理：`_sum` 只累计每格一份，否则重排次数会污染 [reseat] 的均值
  /// ——越早加载的卡片被记的次数越多，估计就越偏向它们。
  double record(UnitIndex u, double extent) {
    final had = _measured[u];
    final before = had ?? average;
    final safe = extent.isFinite && extent > 0 ? extent : average;
    if (had == null) {
      _sum += safe;
      _samples++;
    } else {
      _sum += safe - had;
    }
    _measured[u] = safe;
    _last = safe;
    return safe - before;
  }

  /// 丢掉某段实测（窗口外回收），尺寸回落到估计值。返回该段的差值合计。
  double forget(Iterable<UnitIndex> units) {
    var delta = 0.0;
    for (final u in units) {
      final had = _measured.remove(u);
      if (had != null) delta += average - had;
    }
    return delta;
  }

  /// 只保留 `[from, to)` 的实测，其余丢掉。
  ///
  /// 窗口会跟着视口左右移动；不回收的话，每跳一次就多留几百格实测，
  /// [prefix] 的 O(实测数) 成本会随着"逛过多少地方"单调增长。
  void forgetOutside(UnitIndex from, UnitIndex to) {
    final dead = <UnitIndex>[
      for (final k in _measured.keys)
        if (k < from || k >= to) k,
    ];
    if (dead.isNotEmpty) forget(dead);
  }

  /// 前 [u] 个单元的总高度（不含第 u 个）。O(实测数)，实测数是窗口大小，
  /// 不是全库数量——这是这套记账能用在 18 万条上的原因。
  double prefix(UnitIndex u) {
    final end = u.clamp(0, total);
    // 已量到的按实测，其余按平均：总 = 平均×总数 + Σ(实测-平均)。
    var sum = average * end;
    for (final e in _measured.entries) {
      if (e.key < end) sum += e.value - average;
    }
    return sum;
  }

  /// 全库内容高度（占位区按估计）。
  double get contentExtent => prefix(total);

  /// 给定纵向偏移，落在哪个单元上；以及该单元内部的进度。
  ///
  /// 用平均高度先粗估再局部校正：实测区可能比平均高很多，直接整除会偏出
  /// 好几个单元。逐步逼近最多两轮，误差落在一个单元内即可——它只用来决定
  /// "从哪开始加载"，不需要像素级精确。
  ({UnitIndex unit, double inner}) locate(double offset) {
    if (total <= 0) return (unit: 0, inner: 0);
    var u = (offset / average).floor().clamp(0, total - 1);
    // 粗估后按实际前缀差修正。
    for (var i = 0; i < 3; i++) {
      final p = prefix(u);
      final e = extentOf(u);
      if (offset < p) {
        final back = ((p - offset) / average).ceil().clamp(1, u);
        u = (u - back).clamp(0, total - 1);
        continue;
      }
      if (offset >= p + e) {
        final fwd = ((offset - p - e) / average).floor() + 1;
        final next = (u + fwd).clamp(0, total - 1);
        if (next == u) break;
        u = next;
        continue;
      }
      return (unit: u, inner: offset - p);
    }
    final p = prefix(u);
    return (unit: u, inner: (offset - p).clamp(0.0, extentOf(u)));
  }

  /// 用新的总数量重建（筛选条件变化时）。实测全清，估计重置。
  void retotal(int next, {double? seed}) {
    if (next == total && seed == null) return;
    total = next;
    _measured.clear();
    _samples = 0;
    _sum = 0;
    _last = 0;
    _frozen = null;
    if (seed != null && seed > 0) _seed = seed;
  }

  /// 估算某段（[from, to)）的合计高度，不考虑实测。
  double estimateRange(int from, int to) {
    final n = (to - from).clamp(0, total);
    return average * n;
  }

  // ignore: unused_element
  double get _debugLast => _last;
}

/// 锚点守卫：把"视口顶部那个单元"钉住。
///
/// 用法：
/// ```dart
/// final guard = AnchorGuard();
/// // 每次即将改变内容前（加载、实测回填、窗口回收）
/// guard.capture(ledger, offset, viewport);
/// // 改完之后
/// controller.jumpTo(offset + guard.compensate(ledger));
/// ```
///
/// 补偿只在"锚点之前的长度变了"时非零。锚点之后怎么变都不影响它——
/// 这正是"下方加载不该让上方跳"的数学表达。
class AnchorGuard {
  UnitIndex? _unit;
  double _prefixAtCapture = 0;
  double _offsetAtCapture = 0;

  UnitIndex? get unit => _unit;

  /// 记住当前锚点。视口顶部落在第 u 个单元时，锚点就是 u。
  void capture(ExtentLedger ledger, double offset) {
    if (ledger.total <= 0) {
      _unit = null;
      return;
    }
    final at = ledger.locate(offset);
    _unit = at.unit;
    _prefixAtCapture = ledger.prefix(at.unit);
    _offsetAtCapture = offset;
  }

  /// 内容变化后应追加到滚动偏移上的修正量。
  ///
  /// 为正 = 上方变高了，需要往下补，否则内容整体上移。
  double compensate(ExtentLedger ledger) {
    final u = _unit;
    if (u == null || ledger.total <= 0) return 0;
    final now = ledger.prefix(u.clamp(0, ledger.total));
    return now - _prefixAtCapture;
  }

  /// 修正后的偏移（已钳到合法范围）。
  double resolved(ExtentLedger ledger, double maxExtent) {
    final v = _offsetAtCapture + compensate(ledger);
    if (v < 0) return 0;
    if (v > maxExtent) return maxExtent;
    return v;
  }

  void clear() => _unit = null;
}

/// 时间刻度：滚动条上要画的那几个日期。
class TimelineTick {
  const TimelineTick({
    required this.unit,
    required this.offset,
    required this.date,
    required this.count,
  });

  /// 该日期第一个单元。
  final UnitIndex unit;

  /// 它在内容高度里的位置（像素）。
  final double offset;

  final DateTime date;

  /// 这一天（或这一组）有多少条。
  final int count;
}

/// 时间轴刻度表。
///
/// 微软照片那条滚动条之所以"含时间信息"，是因为它把"位置"和"日期"对齐：
/// 滚动条不是比例尺，是时间尺。这里按天累计估算高度，把每个跨天的边界
/// 记成刻度；刻度间距小于 [minGapPx] 时合并，否则一屏几百个刻度就糊成
/// 一条实线。
class TimelineScale {
  TimelineScale._(this.ticks, this.contentExtent);

  final List<TimelineTick> ticks;
  final double contentExtent;

  /// [dayStarts]：每个单元所属日期的起始单元下标 -> 日期。按单元升序。
  /// [ledger] 提供高度；[minGapPx] 控制合并。
  static TimelineScale build({
    required ExtentLedger ledger,
    required Map<UnitIndex, DateTime> dayStarts,
    double minGapPx = 28,
  }) {
    final units = dayStarts.keys.toList()..sort();
    final ticks = <TimelineTick>[];
    var lastOffset = double.negativeInfinity;
    for (final u in units) {
      final offset = ledger.prefix(u);
      if (offset - lastOffset < minGapPx) continue;
      final date = dayStarts[u]!;
      // 这一组的条数 = 下一个日期起点 - 本起点（末组到末尾）。
      final next = units.firstWhere((e) => e > u, orElse: () => ledger.total);
      ticks.add(TimelineTick(
        unit: u,
        offset: offset,
        date: date,
        count: (next - u).clamp(0, ledger.total),
      ));
      lastOffset = offset;
    }
    return TimelineScale._(List.unmodifiable(ticks), ledger.contentExtent);
  }
}