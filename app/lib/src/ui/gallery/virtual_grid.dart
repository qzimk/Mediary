/// 虚拟网格：计划高度、三种铺法、轻量卡与入场动画
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

enum GridMode { rows, cols, square }

/// 行式瀑布流的排布自检开关：`flutter build --dart-define=MEDIARY_ROWS_DEBUG=true`
/// 会在标准输出里逐行打印每行的宽度合计，用来核对「每行都铺满」这个约束。
/// 默认关闭，发布构建不受影响。
const bool _rowsDebug =
    bool.fromEnvironment('MEDIARY_ROWS_DEBUG', defaultValue: false);

class VirtualGrid extends StatefulWidget {
  const VirtualGrid({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.sections,
    required this.items,
    required this.onOpen,
    this.mode = GridMode.rows,
    this.controller,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final List<GallerySection> sections;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final GridMode mode;
  final ScrollController? controller;

  @override
  State<VirtualGrid> createState() => _VirtualGridState();
}

class _VirtualGridState extends State<VirtualGrid> {
  static const double _gap = 8;

  /// 分组头 / 日期头 / 末尾条的确切高度。
  ///
  /// 这三类是「非卡片」条目，高度本来由内容自己撑出来，滚动条只能靠已布局
  /// 子项的平均高度外推剩余部分——平均值随滚动位置变，于是 maxScrollExtent
  /// 一路漂，滑块忽长忽短、拖起来也不跟手。现在把它们钉成固定高度：
  /// 头和尾的 padding + 内容行高都是常量，总高度就是算出来的。
  static const double _headRowH = 24; // 日期头里的 24px 切换按钮
  static const double _dayHeaderH = 22 + 12 + _headRowH; // 58
  static const double _groupHeaderH = 20 + 10 + _headRowH; // 54
  static const double _moreH = 6 + 12 + 30; // 48

  // 注意：这里刻意不监听 scrubSignal 去「松手补展开」。
  // 拖滚动条永远不触发自动加载（哪怕拖到底）——列表长度在拖动期间冻结，
  // 拉到的位置都是提前备好的元素；要继续展开，用户用滚轮/中键滚到底，
  // 或点列表末尾的「继续滚动载入更多」。

  List<_GridEntry> _entries = const [];

  /// 全部条目的确切高度之和（不含 ListView 的 padding）。
  /// 滚动条用它算比例：滑块长 = 轨道 × 视口 ÷ 内容总高。
  double _contentHeight = 0;
  double _planWidth = -1;
  GridMode _planMode = GridMode.rows;
  Object? _planToken;

  /// ── 视口窗口 ───────────────────────────────────────────────────────────
  ///
  /// 本地视图不再"滚到底再要一批"：一共多少条，索引早就知道。所以这里只
  /// 实体化从第 0 条到覆盖视口的那一段，剩下的按**数量**占位，占位不假定
  /// 宽高。[ExtentLedger] 负责"已知按实测、未知按冻结平均"的两段记账，
  /// 冻结是关键：量到一张卡不会牵动其他格子的尺寸，视口上方高度恒定，
  /// 于是加载不会让卡片自己漂。
  /// **窗口**：`[_winStart, _winEnd)` 这一段是实体化的卡片，之外只有数量。
  ///
  /// 之所以是"区间"而不是"前 N 条"：用户可以把滚动条一把拖到五年前，那时
  /// 从 0 开始补就等于把中间十几万张全建出来。区间窗口让跳转的代价恒等于
  /// "一屏多一点"，落在窗口外的那两段只是占位。
  int _winStart = 0;
  int _winEnd = 0;

  /// 一次实体化多少条。
  ///
  /// 这不是"一屏"——真实卡片的构建是懒的，ListView 只建看得见的那几行；
  /// 这里定的其实是"重排计划"的粒度。给到 900（约 4~6 屏）是为了留出足够的
  /// 缓冲：视口来回滚、上下小幅度抖动时都不用换窗口，换窗口才有一次重排。
  static const int _initialWindow = 900;
  static const int _margin = 220; // 视口两端之外多备的量
  final ExtentLedger _ledger = ExtentLedger(seed: 240);
  double _viewportH = 0;
  String? _ledgerKey;
  bool _winAttached = false;

  /// 时间刻度的月份起点缓存：内容不变就不重扫。
  String? _tickKey;
  List<int> _monthFirst = const [];
  List<String> _monthLabel = const [];
  bool _tickFlushQueued = false;

  /// 新展开的一批卡片：cacheKey → 入场窗口的截止时间。
  ///
  /// 只有「刚加进来、随即就被构建到」的卡才播入场动画。用户之后才滚到
  /// 的旧卡不播——否则滚动全程每张新出现的卡都在淡入，比不播更吵。
  final Map<String, DateTime> _revealDeadline = {};

  /// cacheKey → 在这一批里排第几个。只给前 [Motion.staggerMax] 个做错峰。
  final Map<String, int> _revealOrder = {};

  @override
  void didUpdateWidget(covariant VirtualGrid old) {
    super.didUpdateWidget(old);
    final before = old.items.length;
    final after = widget.items.length;
    if (after <= before || before < 0) return;
    final until = DateTime.now().add(const Duration(milliseconds: 380));
    for (var i = before; i < after; i++) {
      final k = widget.items[i].cacheKey;
      _revealDeadline[k] = until;
      _revealOrder[k] = i - before;
    }
  }

  /// 布局规则（对齐主流相册 / 文件管理器）：行计划只随「内容 + 宽度 + 铺法」
  /// 重建，缩略图陆续到达绝不重排。卡片先占格位、图来了只填充画面，不推挤
  /// 邻居；item.aspect 只在下次布局重建时被采纳。计划本身是 O(n) 纯算术，
  /// ListView.builder 按需实例化条目，滚动条直接读 controller 的实际布局
  /// 高度——三层各管各的，重排不会传导成滚动卡顿。
  Object _token() {
    // Identity + 窗口区间 + 铺法 + 密度：窗口一变就必须重排计划，
    // 而缩略图到达（items 内容不变）不触发重排。
    return Object.hash(identityHashCode(widget.sections), _winStart, _winEnd,
        widget.mode.index, widget.lib.density, widget.lib.filteredTotal);
  }

  /// 占位区的"每张卡"初值：按当前铺法的名义尺寸给，避免一开始占位区
  /// 高得离谱或矮成一条线（0 高会让滚动条一上来就贴满轨道）。
  double _seedFor(double width) {
    switch (widget.mode) {
      case GridMode.square:
        final target = 172 * widget.lib.densityScale;
        return target + _gap;
      case GridMode.rows:
        return 220 * widget.lib.densityScale + _gap;
      case GridMode.cols:
        return 260 * widget.lib.densityScale + _gap;
    }
  }

  /// 一个条目覆盖了多少张卡（头是 0：头部高度不参与摊销）。
  int _itemsOf(_GridEntry e) {
    if (e is _RowEntry) return e.items.length;
    if (e is _BandEntry) {
      var n = 0;
      for (final c in e.cells) {
        n += c.length;
      }
      return n;
    }
    return 0;
  }

  void _buildPlan(double width) {
    final all = widget.lib.allFiltered;
    final total = all.length;
    final key =
        '${widget.mode.index}/${width.round()}/${widget.lib.density}/${identityHashCode(all)}/$total';
    if (_ledgerKey != key) {
      _ledgerKey = key;
      _ledger.retotal(total, seed: _seedFor(width));
      // 换了内容（筛选/排序/换页）：旧窗口的实测对新内容没有意义。
      _winStart = 0;
      _winEnd = math.min(total, _initialWindow);
      _tickKey = null;
    } else if (_ledger.total != total) {
      _ledger.retotal(total);
    }
    if (_winEnd <= 0) {
      _winStart = 0;
      _winEnd = math.min(total, _initialWindow);
    }
    if (_winStart >= total) {
      // 内容变短了（筛出几条、索引回流）：窗口落回顶部。
      _winStart = 0;
      _winEnd = math.min(total, _initialWindow);
    }
    _winStart = _winStart.clamp(0, total);
    _winEnd = _winEnd.clamp(_winStart, total);
    // 窗口外的实测回收掉：prefix 的成本是 O(实测数)，不回收会随"逛过的
    // 地方"单调增长。
    _ledger.forgetOutside(_winStart, _winEnd);

    final slice = _winEnd >= total && _winStart == 0
        ? all
        : all.sublist(_winStart, _winEnd);
    final sections = widget.lib.sections(slice);
    final entries = <_GridEntry>[];
    // 窗口上方：只有数量和估计高度（不假定它有多宽多高）。
    final leadH = _ledger.prefix(_winStart);
    if (leadH > 0) entries.add(_GapEntry(_winStart, leadH));
    for (final section in sections) {
      if (section.type != 'none' && section.items.isNotEmpty) {
        entries.add(_HeaderEntry(section));
      }
      switch (widget.mode) {
        case GridMode.square:
          final target = 172 * widget.lib.densityScale;
          final columns = ((width + _gap) / (target + _gap)).floor().clamp(2, 12);
          final tile = (width - _gap * (columns - 1)) / columns;
          for (var i = 0; i < section.items.length; i += columns) {
            final row = section.items.skip(i).take(columns).toList();
            entries.add(
                _RowEntry(row, tile, List<double>.filled(row.length, tile)));
          }
        case GridMode.cols:
          entries.addAll(_columns(section.items, width));
        case GridMode.rows:
          entries.addAll(_justified(section.items, width));
      }
    }

    // 实测回填：行高按张数摊销到每一张。ledger 用"张"作单元，于是
    // 「已实体化的那一张」和「还没实体化的那一张」在同一个坐标系里。
    var cursor = _winStart;
    var loaded = 0.0;
    for (final e in entries) {
      if (e is _GapEntry) continue; // 占位带不是实测
      final h = _heightOf(e);
      loaded += h;
      final n = _itemsOf(e);
      if (n <= 0) continue;
      final each = h / n;
      for (var i = 0; i < n; i++) {
        _ledger.record(cursor + i, each);
      }
      cursor += n;
    }
    // 未实体化的部分：只有数量，没有尺寸。
    // 先把这一轮量到的尺寸提交成新的冻结平均：占位带的高度要贴近真实卡片，
    // 否则 18 万条 × 一个臆想的种子值会把滚动条拉到离谱的长度。平均值一变，
    // 只有"占位带"那一段的高度会变；视口上方的每一格都是实测值，[ExtentLedger]
    // 的前缀对这些格子的结果是实测之和，与平均值无关——所以定位不会漂。
    _ledger.reseat();
    final tailH = _ledger.prefix(total) - _ledger.prefix(_winEnd);
    if (tailH > 0) entries.add(_GapEntry(total - _winEnd, tailH));

    _entries = entries;
    _contentHeight = leadH + loaded + math.max(0.0, tailH);
    _planWidth = width;
    _planMode = widget.mode;
    _planToken = _token();
    final dayGrouped = sections.isNotEmpty && sections.first.type == 'day';
    _publishTicks(all, dayGrouped);
  }

  /// 把"时间"换算成滚动条上的位置。
  ///
  /// 按月取刻度（一天一条会把 18 万条压成一条实线）：列表按日期倒序时月份
  /// 是单调的，线性扫一遍就能拿到每个月的第一条，扫完缓存在内容身份上——
  /// 只有筛选/排序变了才重扫。比例每次重排都按当前账本重算：视口上方是实测
  /// 高度，比例不会因为加载而漂。
  void _publishTicks(List<MediaItem> all, bool dayGrouped) {
    final key = '${identityHashCode(all)}/${all.length}';
    if (key != _tickKey) {
      _tickKey = key;
      if (!dayGrouped || all.isEmpty) {
        _monthFirst = const [];
        _monthLabel = const [];
      } else {
        final first = <int>[];
        final label = <String>[];
        var i = 0;
        while (i < all.length) {
          final w = all[i].when;
          first.add(i);
          label.add('${w.year}年${w.month}月');
          i++;
          while (i < all.length &&
              all[i].when.year == w.year &&
              all[i].when.month == w.month) {
            i++;
          }
        }
        _monthFirst = first;
        _monthLabel = label;
      }
    }
    if (_monthFirst.isEmpty || _contentHeight <= 0) {
      _queueTicks(const []);
      return;
    }
    final ticks = <ScrollTimeTick>[
      for (var k = 0; k < _monthFirst.length; k++)
        ScrollTimeTick(
          (_ledger.prefix(_monthFirst[k]) / _contentHeight).clamp(0.0, 1.0),
          _monthLabel[k],
        ),
    ];
    _queueTicks(ticks);
  }

  /// 滚动条是网格的祖先，构建期直接改它的数据会 markNeedsBuild(祖先)——
  /// 那是构建期的非法操作。所以推到这一帧之后。
  void _queueTicks(List<ScrollTimeTick> ticks) {
    if (_tickFlushQueued || _sameTicks(ticks, galleryTimeTicks.value)) return;
    _tickFlushQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tickFlushQueued = false;
      if (!mounted) return;
      galleryTimeTicks.value = ticks;
    });
  }

  static bool _sameTicks(List<ScrollTimeTick> a, List<ScrollTimeTick> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if ((a[i].frac - b[i].frac).abs() > 0.0005 || a[i].label != b[i].label) {
        return false;
      }
    }
    return true;
  }

  /// 视口位置 → 窗口该盖到哪一段。
  ///
  /// 这是"只注重视口和邻近区域"的入口：用户在哪儿，就把窗口挪到哪儿。
  /// 窗口保持一个固定跨度（首屏 240 条，之后随视口宽度收敛到 ~2 屏），
  /// 所以"一把拖到五年前"的代价和一屏滚动一样——只是换一段来实体化，
  /// 中间没建过的部分仍然只是数字。
  ///
  /// 拖滚动条期间不换窗口（沿用既有约束：拖动中列表长度冻结）。
  void _ensureAt(double offset) {
    final total = widget.lib.allFiltered.length;
    if (total <= 0 || _winEnd - _winStart >= total) return;
    if (ThumbEngine.scrubSignal.value) return;
    final at = _ledger.locate(offset + _viewportH * 0.5);
    final u = at.unit;
    // 视口中心已经在窗口里、而且两边都还留着一屏余量：什么都不用做。
    if (u >= _winStart + _margin && u + _margin < _winEnd) return;

    final span = (_winEnd - _winStart).clamp(_initialWindow, total);
    // 目标窗口以视口中心为轴，两头各留一屏多；贴边时向内收。
    var start = (u - span ~/ 3).clamp(0, math.max(0, total - span)).toInt();
    final end = math.min(total, start + span);
    if (start == _winStart && end == _winEnd) return;

    // 换窗口会让"视口上方那一段"从估计变成实测（或反过来），内容总高改变。
    // 先把视口顶部钉住，重排后补回像素差——这就是"卡片不许自己漂"。
    final guard = AnchorGuard()..capture(_ledger, offset);
    setState(() {
      _winStart = start;
      _winEnd = end;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final c = widget.controller;
      if (c == null || !c.hasClients) return;
      final maxExtent = c.position.maxScrollExtent;
      final want = guard.resolved(_ledger, maxExtent);
      if ((want - c.offset).abs() <= 0.5) return;
      ThumbEngine.scrollbarSeek = true;
      c.jumpTo(want.clamp(0.0, maxExtent));
      ThumbEngine.scrollbarSeek = false;
    });
  }

  void _attachController() {
    final c = widget.controller;
    if (c == null || _winAttached) return;
    c.addListener(_onScroll);
    // 拖滚动条期间 _ensureAt 是被挡住的（列表长度在拖动中必须冻结）。
    // 松手后 offset 往往不再变化，没有新的滚动事件可以依赖，所以在这里
    // 补一次：见 _onScrubState。
    ThumbEngine.scrubSignal.addListener(_onScrubState);
    _winAttached = true;
    // 首屏：等 controller 有 client 之后立刻补齐到视口。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final live = widget.controller;
      if (live == null || !live.hasClients) return;
      _ensureAt(live.offset);
    });
  }

  void _onScrubState() {
    if (ThumbEngine.scrubSignal.value) return;
    final c = widget.controller;
    if (c == null || !c.hasClients) return;
    _ensureAt(c.offset);
  }

  void _onScroll() {
    final c = widget.controller;
    if (c == null || !c.hasClients) return;
    _ensureAt(c.offset);
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onScroll);
    ThumbEngine.scrubSignal.removeListener(_onScrubState);
    // 离开网格后滚动条回到纯比例尺：列表 / 文件夹没有日期分组可对齐。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      galleryTimeTicks.value = const [];
    });
    super.dispose();
  }

  /// 单条目的确切高度（含与下一条之间的间距）。渲染时用同一个值撑开，
  /// 所以布局结果和计划不会有两套数字。
  double _heightOf(_GridEntry e) {
    if (e is _RowEntry) return e.height + _gap;
    if (e is _BandEntry) return e.height + _gap;
    if (e is _GapEntry) return e.height;
    if (e is _HeaderEntry) {
      return e.section.type == 'day' ? _dayHeaderH : _groupHeaderH;
    }
    return _moreH;
  }

  /// 行式瀑布流：**每行都铺满屏宽**（对齐 Windows 文件管理器「图库」的排法）。
  ///
  /// 以前是固定行高 + 自然宽度，行尾必然留一段越来越大的空档；现在反过来：
  /// 先按名义行高估出每张图的比例宽度，攒够一行的量之后，把整行**等比放大到
  /// 刚好铺满屏宽**，行高是这个等比解出来的结果，所以行高会在名义值附近浮动
  /// 而各行宽度严丝合缝。
  ///
  /// 攒行判定只有一条：**同样能铺满时，选行高更接近名义值的那种切法**。
  /// 加进这一张才铺满、但退掉它之后的切法反而离名义行高更近 → 把这张退回去
  /// 留给下一行；否则就地收行。效果是行高在名义值上下小幅浮动（实测大多落在
  /// 名义值的 0.8–1.15 倍），不会出现某一行突然变成一条窄边或一排队头。
  ///
  /// 图片始终按原比例显示：不裁、不拉扁，只是缩放。分组视图里每个日期都是
  /// 一段，段末那行也尽力铺满：撑到名义行高 1.8 倍以内就铺满（一天剩四五张时
  /// 常见），再宽就不干——两张图铺满整屏会变成一对大头照，那时宁可右侧留白。
  List<_GridEntry> _justified(List<MediaItem> list, double width) {
    // 名义行高跟着密度档走：行式瀑布流的密度就是「一行多高」，
    // 由它反解每张卡的宽度（行永远铺满屏宽），所以改行高就等于整屏变疏变密。
    final targetH = 260 * widget.lib.densityScale;
    final maxH = targetH * 1.8;
    if (width <= 0) return const [];
    // 整列都是音频时走专用行布局：卡高固定、宽度即时长。
    // 图片那套「按比例解行高」的逻辑套到音频上，卡宽和卡高会一起变，
    // 宽度就失去了刻度意义。
    if (list.isNotEmpty && list.every((e) => e.kind == MediaKind.audio)) {
      return _audioRows(list, width);
    }

    final out = <_GridEntry>[];
    var row = <MediaItem>[];
    var sumW = 0.0; // 名义行高下各行图片宽度之和

    // 音频不走「图片比例」那套：它的宽高比是时长推出来的（见 audioAspectOf），
    // 上限也要放宽到 4.2——否则一首 40 分钟的播客会被 2.1 的图片上限压回方卡。
    double aspectOf(MediaItem it) {
      if (it.kind == MediaKind.audio) return audioAspectOf(it).clamp(0.55, 4.2);
      return (it.aspect ?? defaultAspect(it.kind)).clamp(0.42, 2.1);
    }

    // 铺满 width 所需的等比行高。
    double heightFor(double sum, int n) {
      final avail = width - _gap * (n - 1);
      if (avail <= 0 || sum <= 0) return targetH;
      return targetH * avail / sum;
    }

    void flush(double h) {
      final widths = <double>[];
      var acc = 0.0;
      for (var i = 0; i < row.length; i++) {
        if (i == row.length - 1) {
          // 最后一张吃掉取整误差：行右边缘严格贴齐，不留 1px 缝。
          final rest = width - _gap * (row.length - 1) - acc;
          widths.add(rest.clamp(1.0, width));
        } else {
          final w = h / aspectOf(row[i]);
          widths.add(w);
          acc += w;
        }
      }
      out.add(_RowEntry(row, h, widths));
      if (_rowsDebug) {
        var sum = 0.0;
        for (final w in widths) {
          sum += w;
        }
        debugPrint('JUSTIFIED w=${width.toStringAsFixed(1)} items=${row.length} '
            'h=${h.toStringAsFixed(1)} sumW=${sum.toStringAsFixed(1)} '
            'avail=${(width - _gap * (row.length - 1)).toStringAsFixed(1)}');
      }
      row = <MediaItem>[];
      sumW = 0;
    }

    for (final item in list) {
      row.add(item);
      sumW += targetH / aspectOf(item);
      final h = heightFor(sumW, row.length);
      if (h > targetH) continue; // 还没铺满
      // 已经能铺满：比一比「含这一张 / 退掉这一张」哪种行高更接近名义值。
      if (row.length >= 2) {
        final last = row.last;
        final sumPrev = sumW - targetH / aspectOf(last);
        final hPrev = heightFor(sumPrev, row.length - 1);
        final closerPrev = (hPrev - targetH).abs() < (h - targetH).abs();
        if (closerPrev && hPrev <= maxH) {
          row.removeLast();
          sumW = sumPrev;
          flush(hPrev);
          row.add(last);
          sumW = targetH / aspectOf(last);
          continue;
        }
      }
      flush(h);
    }

    if (row.isNotEmpty) {
      // 末行：撑得进 1.5 倍就铺满；撑不进就退回名义行高，宁可右侧留白。
      final fill = heightFor(sumW, row.length);
      flush(fill <= maxH ? fill : targetH);
    }
    return out;
  }

  /// 听觉页的行式瀑布流：行高恒为 [kAudioRowHeight] × 密度档，卡宽由时长决定
  /// （见 [audioWidthOf]）。行高和卡宽同乘一个密度系数，所以「宽度 = 时长」的
  /// 刻度关系不因密度档改变；一行装不下时把这一行剩下的空隙按比例摊给已有的
  /// 卡——等比放大不改变「谁比谁长」，宽度仍然是可比的时间轴。
  ///
  /// 最后一行不满就按自然宽度左对齐，不拉满：一屏只有三首歌时把三张抻平，
  /// 三首歌会变成一样宽，"哪首更长"当场失真。
  List<_GridEntry> _audioRows(List<MediaItem> list, double width) {
    final d = widget.lib.densityScale;
    final h = kAudioRowHeight * d;
    final out = <_GridEntry>[];
    var row = <MediaItem>[];
    var sum = 0.0;

    // 卡宽同乘密度系数：只改行高不改宽会把卡压成横条，宽高比失真。
    double wOf(MediaItem it) => audioWidthOf(it) * d;

    List<double> widthsFor(List<MediaItem> items, double scale) => [
          for (final it in items) wOf(it) * scale,
        ];

    void flush({required bool fill}) {
      final gaps = _gap * (row.length - 1);
      final avail = width - gaps;
      final natural = row.fold<double>(0, (s, it) => s + wOf(it));
      // 铺满：整行等比缩放到正好填满；末行：不缩，留白。
      var scale = fill && natural > 0 ? avail / natural : 1.0;
      if (fill && scale < 1.0) scale = 1.0; // 横向不压，宁可换行
      var ws = widthsFor(row, scale);
      if (fill) {
        // 缩放后仍有余量（scale 被 1.0 卡住时）：摊给最后一张，别留缝。
        final used = ws.fold<double>(0, (s, w) => s + w);
        final rest = avail - used;
        if (rest > 0.5 && ws.isNotEmpty) {
          ws[ws.length - 1] = ws.last + rest;
        }
      }
      out.add(_RowEntry(List<MediaItem>.of(row), h, ws));
      row = <MediaItem>[];
      sum = 0;
    }

    for (final item in list) {
      final w = wOf(item);
      if (row.isNotEmpty && sum + _gap + w > width) {
        flush(fill: true);
      }
      row.add(item);
      sum += (row.length == 1 ? 0 : _gap) + w;
    }
    if (row.isNotEmpty) flush(fill: false);
    return out;
  }

  /// 列式瀑布流（宽度一致，小红书 / Pinterest 风）：列宽固定，
  /// 卡片高 = 列宽 ÷ aspect，竖图自然拉高、横图自然压扁，图片完整展示。
  ///
  /// 排布逻辑与小红书一致：**每张卡放进当前高度最小的列**——
  /// 也就是「找到上一处高度最小的地方作为起点」。item 顺序不变，
  /// 落点由前缀唯一决定，所以增量加载只往已有列上追加，已渲染内容不漂移。
  ///
  /// 渲染仍走 ListView（虚拟化、滚动条、按需实例化都保留）：把完整布局
  /// 按纵向连通区切成「列带」，每条列带里每列是 0..k 张连续卡 + 顶部留空；
  /// 切片保证不切断任何一张卡，带间接缝 ≤ 一个间距。计划是 O(n·列数)
  /// 纯算术，滚动条照常读实际布局高度。
  List<_GridEntry> _columns(List<MediaItem> list, double width) {
    final targetColW = 208 * widget.lib.densityScale;
    final columns = ((width + _gap) / (targetColW + _gap)).floor().clamp(2, 7);
    final colW = (width - _gap * (columns - 1)) / columns;

    // 1) 模拟落点：每张卡进当前最矮的列。
    final stacks = List<List<_Placed>>.generate(columns, (_) => <_Placed>[]);
    final colY = List<double>.filled(columns, 0);
    for (final item in list) {
      var c = 0;
      for (var i = 1; i < columns; i++) {
        if (colY[i] < colY[c]) c = i;
      }
      final a = (item.aspect ?? defaultAspect(item.kind)).clamp(0.42, 2.4);
      final h = colW / a;
      stacks[c].add(_Placed(item, colY[c], h));
      colY[c] += h + _gap;
    }

    // 2) 纵向切片：从当前最低的卡顶开始，把所有与该区间相连的卡收进同一条
    //    列带；某列在带内可能没有卡（记为空），其顶部留空就是它在原布局里
    //    的真实空隙。
    final ptr = List<int>.filled(columns, 0);
    final out = <_GridEntry>[];
    var emitted = 0;
    while (emitted < list.length) {
      var top = double.infinity;
      for (var c = 0; c < columns; c++) {
        if (ptr[c] < stacks[c].length && stacks[c][ptr[c]].y < top) {
          top = stacks[c][ptr[c]].y;
        }
      }
      if (top.isInfinite) break;
      final cells =
          List<List<MediaItem>>.generate(columns, (_) => <MediaItem>[]);
      final cellH = List<List<double>>.generate(columns, (_) => <double>[]);
      final leads = List<double>.filled(columns, 0);
      var bottom = top;
      while (true) {
        var pick = -1;
        var best = double.infinity;
        for (var c = 0; c < columns; c++) {
          if (ptr[c] >= stacks[c].length) continue;
          final y = stacks[c][ptr[c]].y;
          if (y < bottom + 0.5 && y < best) {
            best = y;
            pick = c;
          }
        }
        if (pick < 0) break;
        final p = stacks[pick][ptr[pick]];
        if (cells[pick].isEmpty) leads[pick] = p.y - top;
        cells[pick].add(p.item);
        cellH[pick].add(p.h);
        ptr[pick]++;
        emitted++;
        if (p.y + p.h > bottom) bottom = p.y + p.h;
      }
      out.add(_BandEntry(cells, cellH, leads, bottom - top, colW));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final sw = BuildProbe.on ? (Stopwatch()..start()) : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - 44;
        if (width <= 0) return const SizedBox.shrink();
        _viewportH = constraints.maxHeight;
        _attachController();
        if (_planWidth != width ||
            _planMode != widget.mode ||
            _planToken != _token()) {
          _buildPlan(width);
        }
        if (sw != null) {
          sw.stop();
          BuildProbe.add(sw.elapsedMicroseconds);
        }
        return ValueListenableBuilder<bool>(
          valueListenable: ThumbEngine.scrubSignal,
          builder: (context, scrubbing, _) => ListView.custom(
            controller: widget.controller,
            padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, Insets.x5l),
            // 视口外预取一屏多，滚动时下一批卡片的解码已经开跑（相册主流做法）。
            // 从 420 收到 260：预取区里的每一格都会真的建出卡片、发一次缩略图
            // 请求，420 意味着常驻多建一屏半的卡；260 仍够滚轮连滚一屏不空档。
            scrollCacheExtent: const ScrollCacheExtent.pixels(260),
            // 总高度用计划里的确切值，不用「已建子项平均高度 × 剩余条数」
            // 外推——后者会随滚动位置漂，滑块长度和拖动比例跟着一起漂。
            childrenDelegate: _PlanDelegate(
              childCount: _entries.length,
              contentHeight: _contentHeight,
              builder: (context, index) => _entry(context, index, scrubbing),
            ),
          ),
        );
      },
    );
  }

  /// 尺寸下限守卫。
  ///
  /// 还原滚动位置时，网格会先用「还没定型」的视口宽度算出一批格子；那些格子
  /// 可能只有十几像素宽、0 像素高。这样的格子一旦进 `RepaintBoundary` +
  /// 圆角裁剪，Impeller(OpenGLES) 会去建一张 <宽>x0 的离屏纹理，校验直接
  /// 判无效（stderr: `texture descriptor is invalid. The size 16x0 must be
  /// nonempty`），随后栅格线程空指针，进程 0xC0000005 退出。所以任何小于
  /// 4px 的边长都按 0 处理 —— 反正那种尺寸本来就什么也看不见。
  static double _safeExtent(double v) => (v.isFinite && v >= 4) ? v : 0;

  Widget _entry(BuildContext context, int index, bool scrubbing) {
    final entry = _entries[index];
    if (entry is _GapEntry) {
      // 纯占位：只有"还有多少张"，不给尺寸假设。它按估计高度撑开，
      // 滚到它就说明视口要覆盖到这里，[_ensureAt] 会把这一段实体化。
      if (_safeExtent(entry.height) == 0) return const SizedBox.shrink();
      return SizedBox(
        height: entry.height,
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(top: 18, left: 2),
            child: Text(
              '还有 ${entry.count} 张',
              style: Tx.faint.copyWith(fontSize: 12),
            ),
          ),
        ),
      );
    }
    if (entry is _HeaderEntry) {
      return SizedBox(
        height: _heightOf(entry),
        child: _sectionHeader(entry.section),
      );
    }
    if (entry is _BandEntry) {
      final b = entry;
      // 视口还没定型时的退化条带：宽或高不足 4px 就整条不建，见 _safeExtent。
      if (_safeExtent(b.colWidth) == 0 || _safeExtent(b.height) == 0) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: _gap),
        child: SizedBox(
          height: b.height,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var c = 0; c < b.cells.length; c++)
                Padding(
                  padding: EdgeInsets.only(
                      right: c == b.cells.length - 1 ? 0 : _gap),
                  child: SizedBox(
                    width: b.colWidth,
                    child: Column(
                      children: [
                        if (b.leads[c] > 0) SizedBox(height: b.leads[c]),
                        for (var i = 0; i < b.cells[c].length; i++) ...[
                          if (i > 0) const SizedBox(height: _gap),
                          // 0 尺寸的格子一律不建：`SizedBox(height: 0)` 里塞
                          // `RepaintBoundary` 会让 Impeller 去建 16x0 / 32x0 的
                          // 离屏纹理，正是那个必然失败的校验（见 _safeExtent）。
                          if (_safeExtent(b.cellHeights[c][i]) > 0)
                            SizedBox(
                              height: _safeExtent(b.cellHeights[c][i]),
                              // 单元格独立合成：hover / 选中动画只重绘自己。
                              child: RepaintBoundary(
                                child: _cell(b.cells[c][i], scrubbing),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    final r = entry as _RowEntry;
    if (_safeExtent(r.height) == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: SizedBox(
        height: r.height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          // 每行都等比铺满屏宽；末行图不够时停在左侧，不居中。
          children: [
            for (var i = 0; i < r.items.length; i++)
              // 同上：宽或高退化成 0 的格子直接不建，别让 0 尺寸进合成层。
              if (_safeExtent(r.widths[i]) > 0 &&
                  _safeExtent(r.heights?[i] ?? r.height) > 0)
                Padding(
                padding:
                    EdgeInsets.only(right: i == r.items.length - 1 ? 0 : _gap),
                child: SizedBox(
                  width: _safeExtent(r.widths[i]),
                  height: _safeExtent(r.heights?[i] ?? r.height),
                  // 单元格独立合成：hover / 选中动画只重绘自己，不拖整行。
                  child: RepaintBoundary(
                    child: _cell(r.items[i], scrubbing,
                        square: widget.mode == GridMode.square),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 一格内容：拖滚动条时是极轻的块（缓存图 / 波形 / 色块），平时是真卡。
  ///
  /// 刚随新一批「渐进展开」进来的卡片，在它被构建到的那一刻播一次入场
  /// 动画——加载的份量落在内容自己身上，而不是只让滚动条缩一下。
  Widget _cell(MediaItem item, bool scrubbing, {bool square = false}) {
    if (scrubbing) return _PlainCard(item, widget.thumbs);
    final key = item.cacheKey;
    final deadline = _revealDeadline[key];
    final card = MediaCard(
      key: ValueKey(key),
      lib: widget.lib,
      thumbs: widget.thumbs,
      item: item,
      items: widget.items,
      onOpen: widget.onOpen,
      square: square,
    );
    if (deadline == null) return card;
    if (DateTime.now().isAfter(deadline)) {
      // 这批卡片是用户后来才滚到的，早过了入场窗口：直接出现，不补播。
      _revealDeadline.remove(key);
      return card;
    }
    return _RevealIn(
      key: ValueKey('rv:$key'),
      order: _revealOrder[key] ?? 999,
      onDone: () {
        if (_revealDeadline.remove(key) == null) return;
        if (mounted) setState(() {});
      },
      child: card,
    );
  }

  Widget _sectionHeader(GallerySection section) {
    if (section.type == 'day') {
      return _DayHeader(
        label: section.label,
        weekday: weekdayOf(section.items.first.when),
        year: section.items.first.when.year,
        count: section.items.length,
        grouped: widget.lib.groupByDay,
        onToggleGroup: widget.lib.toggleGroup,
      );
    }
    return _GroupHeader(
      label: section.label,
      count: section.items.length,
      partial: widget.lib.hasMoreItems,
      icon: section.type == 'folder'
          ? Icons.folder_rounded
          : section.type == 'group'
              ? _groupIcon(section.label)
              : section.type == 'center'
                  ? _centerIcon(section.label)
                  : Icons.calendar_month_rounded,
      sub: section.type == 'month'
          ? '按月份浏览'
          : section.type == 'group'
              ? _groupHint(section.label)
              : section.type == 'center'
                  ? _centerHint(section.label)
                  : _folderSub(section),
    );
  }

  IconData _groupIcon(String label) {
    if (label.endsWith('图片')) return Icons.image_outlined;
    if (label.endsWith('视频')) return Icons.movie_outlined;
    if (label.endsWith('展示文档')) return Icons.slideshow_outlined;
    if (label.endsWith('可展示网页')) return Icons.public;
    if (label.endsWith('三维模型')) return Icons.view_in_ar_outlined;
    if (label.endsWith('音频')) return Icons.graphic_eq;
    if (label.endsWith('代码')) return Icons.code;
    if (label.endsWith('文稿')) return Icons.article_outlined;
    if (label.endsWith('数据与表格')) return Icons.table_chart_outlined;
    if (label.endsWith('网页源码')) return Icons.html_outlined;
    if (label.endsWith('字体')) return Icons.font_download_outlined;
    if (label.endsWith('压缩包')) return Icons.folder_zip_outlined;
    return Icons.insert_drive_file_outlined;
  }

  String _groupHint(String label) {
    if (label.endsWith('图片')) return '看画面';
    if (label.endsWith('视频')) return '看封面 · 可播放';
    if (label.endsWith('展示文档')) return '看首页';
    if (label.endsWith('可展示网页')) return '看渲染结果';
    if (label.endsWith('三维模型')) return '看渲染视图';
    if (label.endsWith('音频')) return '点击试听片段';
    return '看名与描述';
  }

  IconData _centerIcon(String label) => switch (label) {
        '视觉' => Icons.photo_library_outlined,
        '听觉' => Icons.graphic_eq,
        _ => Icons.description_outlined,
      };

  String _centerHint(String label) => switch (label) {
        '视觉' => '看缩略图',
        '听觉' => '点击试听辨识片段',
        _ => '看名与描述',
      };

  String _folderSub(GallerySection section) {
    final bytes = section.items.fold(0, (s, i) => s + i.size);
    return '${humanSize(bytes)} · ${section.items.map((e) => e.ext).toSet().take(4).join(' / ')}';
  }
}

sealed class _GridEntry {
  const _GridEntry();
}

class _HeaderEntry extends _GridEntry {
  const _HeaderEntry(this.section);
  final GallerySection section;
}

class _RowEntry extends _GridEntry {
  const _RowEntry(this.items, this.height, this.widths, [this.heights]);
  final List<MediaItem> items;
  final double height;
  final List<double> widths;

  /// 列式瀑布流用：每张卡自己的高度（行式为 null，统一用 [height]）。
  final List<double>? heights;
}

/// 列式瀑布流的一张已落位卡片。
class _Placed {
  const _Placed(this.item, this.y, this.h);
  final MediaItem item;
  final double y; // 卡顶在整片布局中的纵坐标
  final double h;
}

/// 拖动滚动条期间的轻量卡片。
///
/// 一屏三十多张卡片若都建成完整 MediaCard（手势、阴影、悬停动画、缩略图、
/// 文本排版），一次落地就是 150–200ms 的构建——这正是大跨度拖动最卡的那一帧。
/// 拖动时用户只关心「画面在跟着指针走」，所以这里不建排版、不请求解码，
/// 只做三件事，按优先级：
///
/// 1. 缓存里已经有这张图 → 直接画出来（用户拉到的位置本来就有图，
///    不该是一片色块）；
/// 2. 音频已经有波形（`peaks`）→ 用一条极轻的 CustomPaint 画包络，
///    和真卡上的波形同一份数据，拖动中也能认得出是哪一段；
/// 3. 都没有 → 按文件名取色的渐变块（和缩略图未解码时的底色同一套 hue）。
class _PlainCard extends StatelessWidget {
  const _PlainCard(this.item, this.thumbs);

  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  Widget build(BuildContext context) {
    final bytes = thumbs.peekBytes(item);
    final peaks = item.peaks;
    Widget? art;
    if (bytes != null) {
      // cacheWidth 固定成一个小值：同一张图在拖动里反复出现时命中
      // ImageCache，不会每次都重新解码一张大图；160px 也够「认出是哪张」。
      art = Image.memory(
        bytes,
        fit: BoxFit.cover,
        cacheWidth: 160,
        filterQuality: FilterQuality.low,
        gaplessPlayback: true,
      );
    } else if (peaks != null && peaks.isNotEmpty) {
      art = CustomPaint(
        painter: _PlainWave(peaks, const Color(0x7AFFFFFF)),
        child: const SizedBox.expand(),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(Radii.card),
      child: DecoratedBox(
        // 0xFF171B21 是换 zinc 前的冷蓝底，音频/文档占位块会在一墙中性灰里泛蓝。
        decoration: const BoxDecoration(color: Pal.bg2),
        child: art == null ? const SizedBox.expand() : SizedBox.expand(child: art),
      ),
    );
  }
}

/// 音频包络的极简画法：只画竖条，不做渐变、不做圆角、不做动画。
/// 拖动一屏 30 张时，它是「有波形」和「什么都没有」之间成本最低的一档。
class _PlainWave extends CustomPainter {
  _PlainWave(this.peaks, this.color);

  final List<double> peaks;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const bars = 24;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final step = size.width / bars;
    for (var i = 0; i < bars; i++) {
      final at = (i * peaks.length / bars).floor().clamp(0, peaks.length - 1);
      final v = peaks[at].clamp(0.0, 1.0).toDouble();
      final h = (v * size.height * 0.6).clamp(3.0, size.height).toDouble();
      final x = step * (i + 0.5);
      canvas.drawLine(
        Offset(x, (size.height - h) / 2),
        Offset(x, (size.height + h) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_PlainWave old) =>
      old.color != color || old.peaks.length != peaks.length;
}

/// 新一批卡片的入场：上浮，前 4 个错峰，像内容从底部涌上来。
///
/// 时长 220ms、位移 14px，刻意不做弹跳——加载是「有份量」，不是「活泼」。
/// 错峰改成「按下标、只错前 4 个」：之前是 `seed % 5 × 16`，等于给每张卡随机
/// 挑一档延迟，长列表滚起来每一屏都在重播楼梯，尾部永远晚 64ms 落位。现在
/// 第 5 个起一起动，尾部是齐的，帧预算也更平（同时起点 ≤ 4 个）。
class _RevealIn extends StatefulWidget {
  const _RevealIn({
    super.key,
    required this.child,
    required this.order,
    this.onDone,
  });

  final Widget child;

  /// 在这一批里的序号（0 起）。只影响前 [Motion.staggerMax] 个的延迟。
  final int order;
  final VoidCallback? onDone;

  @override
  State<_RevealIn> createState() => _RevealInState();
}

class _RevealInState extends State<_RevealIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final Animation<double> _t =
      CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);

  @override
  void initState() {
    super.initState();
    final step = widget.order < 0 || widget.order >= Motion.staggerMax
        ? 0
        : widget.order;
    final delay = Motion.stagger * step;
    if (delay == Duration.zero) {
      _run();
    } else {
      Future<void>.delayed(delay, () {
        if (mounted) _run();
      });
    }
  }

  void _run() {
    _c.forward().whenComplete(() {
      if (mounted) widget.onDone?.call();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 减少动效：新批次直接以终态出现，不做淡入与 14px 上浮。
    // 动画本身仍在跑（onDone 依赖它通知"这批已落地"），只是不再被画出来。
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) {
      return widget.child;
    }
    // 入场只用位移，不用透明度。
    //
    // 之前这里是 `Opacity(opacity: _t.value, ...)`：分数透明度会让每张卡各开
    // 一个离屏图层，一屏 60 张同时入场就是 60 个离屏目标/帧。Impeller(OpenGLES)
    // 下这正是「停下来一顿 110–190ms」和纹理/渲染目标压力堆到驱动 AV 的来源。
    // 位移是纯几何变换，不进离屏，光栅代价几乎为零，观感上同样是「卡片落位」。
    return AnimatedBuilder(
      animation: _t,
      child: widget.child,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, 14 * (1 - _t.value)),
        child: child,
      ),
    );
  }
}

/// 列式瀑布流的一条「列带」：纵向上相互连通的一组卡片，
/// 每列 0..k 张，列顶部按 [leads] 留出该列在原布局中的真实空隙。
class _BandEntry extends _GridEntry {
  const _BandEntry(
      this.cells, this.cellHeights, this.leads, this.height, this.colWidth);
  final List<List<MediaItem>> cells;
  final List<List<double>> cellHeights;
  final List<double> leads;
  final double height;
  final double colWidth;
}

/// 未实体化的那一段：只有一个数量和一个估计高度。
///
/// 这里刻意不存任何卡片、不假定宽高——它存在的意义是把"还有多少"换算成
/// 一段可滚的空间，让滚动条从头到尾都是稳定的，而不是随着"再来一批"一路
/// 变长。高度来自 [ExtentLedger] 的冻结平均，因此不会随加载抖动。
class _GapEntry extends _GridEntry {
  const _GapEntry(this.count, this.height);
  final int count;
  final double height;
}

/// 知道自己确切总高度的 SliverList 代理。
///
/// 默认实现（[SliverChildDelegate.estimateMaxScrollOffset] 返回 null）会用
/// 「已布局子项的平均高度 × 剩余条数」外推总高度：滚到不同位置，参与平均
/// 的子项就不同，`maxScrollExtent` 于是一路变。实测 120 条时滑块顶部 159px、
/// 往下滚两屏缩到 42px（被 minThumb 兜住）——滑块长度与拖动比例都在漂，
/// 手感就是「严重不跟手」。
///
/// 布局计划本来就知道每一条的确切高度（行/列带来自计划，分组头与末尾条是
/// 固定高度），所以这里直接返回算出来的总高度：视口多大、内容多高、滑块
/// 该多长，三者是同一个等式。
class _PlanDelegate extends SliverChildBuilderDelegate {
  _PlanDelegate({
    required IndexedWidgetBuilder builder,
    required int childCount,
    required this.contentHeight,
  }) : super(builder, childCount: childCount);

  final double contentHeight;

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) =>
      contentHeight;
}




