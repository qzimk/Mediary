// MED-IARY CONTRACT
// 职责：用有界实体卡片呈现全库虚拟网格。
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：实体卡片数与帧内工作必须有界，禁止退化为全库 Widget 或全量同步布局。
// 回归：flutter test --no-pub test/virtual_grid_widget_test.dart test/gallery_geometry_test.dart。
// END CONTRACT

/// 全量虚拟网格：稳定几何计划 + 视口卡片实体化。
///
/// 不再让 SliverList 管理巨大占位带，也不在滚动监听里迁移数据窗口。
/// 全库只保存 typed data 坐标，Widget 只覆盖视口与少量预取范围。
part of '../gallery.dart';

enum GridMode { rows, cols, square }

typedef _GridPlanKey = (int, int, int, int, int, int, double);

/// 回归探针：用于证明跳到远处时实体卡片数仍有界、总高度不随滚动增长。
int debugGalleryVisibleCards = 0;
int debugGalleryCompletedPlans = 0;
int debugGalleryInputsStarted = 0;
int debugGalleryInputsCompleted = 0;
int debugGalleryInputsCancelled = 0;
int debugGalleryInputCacheHits = 0;
int debugGalleryPlanCacheHits = 0;
double debugGalleryContentHeight = 0;

class VirtualGrid extends StatefulWidget {
  const VirtualGrid({
    super.key,
    required this.lib,
    required this.thumbs,
    this.sections,
    this.grouping,
    required this.items,
    required this.onOpen,
    this.mode = GridMode.rows,
    this.controller,
    this.onToggleSection,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final List<GallerySection>? sections;
  final int? grouping;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final GridMode mode;
  final ScrollController? controller;

  /// 点标题栏折叠 / 展开这一段。为空表示这个视图不支持折叠。
  final void Function(String label)? onToggleSection;

  @override
  State<VirtualGrid> createState() => _VirtualGridState();
}

class _VirtualGridState extends State<VirtualGrid> {
  static const double _headRowH = 24;
  static const double _dayHeaderH = 22 + 12 + _headRowH;
  static const double _groupHeaderH = 20 + 10 + _headRowH;

  GalleryGeometry? _geometry;
  List<MediaItem> _geometryItems = const [];
  List<MediaItem>? _planSourceItems;
  List<GallerySection> _geometrySections = const [];
  _GridPlanKey? _requestedKey;
  Object? _planError;
  int _generation = 0;
  bool _restorePending = true;
  bool _planning = false;
  bool _applyingRestore = false;

  /// 上一次提交几何之后，用户/ScrollMemory 是否自己落过位。落过位就不再拿
  /// 旧锚点回填（见 [_onExternalScroll] 与 [_commitPlan]）。
  bool _userScrolledSincePlan = false;
  ({int index, double inner})? _anchor;

  Map<String, Object>? _cachedInput;
  List<MediaItem>? _cachedInputItems;
  List<GallerySection>? _cachedInputSections;
  int? _cachedInputGrouping;
  double? _cachedInputDensity;
  bool? _cachedInputWithTime;

  /// 已算好的几何计划（按 [_GridPlanKey] 的 LRU）。
  ///
  /// 为什么要有它：侧栏折叠/展开是在两个宽度之间来回切，每切一次整份几何
  /// 就要重排一遍——`GEO plan items=147764 ms=209~285`，其中 `compute()`
  /// 要起一个新 isolate、回传 5MB typed data，回来还要在主 isolate 上
  /// `List.generate` + 每段 `sublist`。实测这些全落在折叠/展开动画的帧里，
  /// 单帧 30–45ms（S11 的 B 因此冲到 13%）。宽度只有两种、其余身份不变，
  /// 缓存最近几份计划就能把「切回来」变成零成本。
  static const int _planCacheLimit = 3;
  final List<_PlanCacheEntry> _planCache = <_PlanCacheEntry>[];

  ScrollController? _ownedController;
  ScrollController? _listenedController;
  Timer? _resizeSettle;

  /// 最近一次观察到的内容宽度，以及它是什么时候变的（见 [_deferPlanWhileWidthSettling]）。
  double? _seenWidth;
  DateTime? _seenWidthAt;

  /// 卡片实例记忆（见 [_cell]）。随几何计划一起作废：换了条目顺序或
  /// `_geometryItems` 就不再是同一份数据。
  final Map<String, Widget> _cardCache = <String, Widget>{};
  int _memoHit = 0;
  int _memoMiss = 0;

  /// 可见窗 Stack 缓存：滚动每帧 AnimatedBuilder 都重跑 _visibleStack，
  /// 但窗内条目没变时 Stack 内容完全一样（位置是绝对坐标，位移由
  /// SingleChildScrollView 自己做）。签名不变就交回同一实例，框架跳过
  /// 整窗布局——滚轮滚动僵硬的主线程开销之一（2026-12-29）。
  Widget? _stackCache;
  Object? _stackGeometry;
  (int, int, int, int, int, bool, int)? _stackSig;

  ScrollController get _controller =>
      widget.controller ?? (_ownedController ??= ScrollController());

  /// 首屏铺开进度。
  ///
  /// 为什么要拆帧：索引落盘后第一次铺满时，一屏几十张冷卡片在同一帧里建树、
  /// 同一帧里各自首次上传纹理，光栅一侧交付不了——实测单帧 raster
  /// 763–928ms，紧接着还有 423/182/157ms 的几帧，这正是「打开后三四秒
  /// 低于 30fps」的来源。这里把铺开拆成 [_revealSteps] 帧：第一帧只铺视口
  /// 顶部的三分之一，之后每帧补三分之一。
  ///
  /// 卡片位置全部来自几何计划（`Positioned` 绝对定位），补进来的卡片不会
  /// 推动任何已有内容，所以拆帧在视觉上只是「图陆续到」，没有跳版。
  /// 用户一动手（滚动/拖滚动条）立刻补完，不在交互中留空。
  static const int _revealSteps = 3;
  int _revealStep = _revealSteps;

  /// 上一次看到的滚动位置（只用来判「这是不是一次大跨度跳转」）。
  double _lastSeenOffset = 0;

  /* ---------------- 视口预取 ----------------
     网格只实体化视口附近一两行，但用户可以在一秒内滚过好几屏。这里按
     「滚动方向」把视口前后最多两屏的条目交给 ThumbEngine 预热成品字节：
     卡片还没建，解码已经在后台跑。等它真的滚进来，request 直接命中内存/
     磁盘，只剩一次纹理上传。 */
  DateTime _prefetchAt = DateTime.fromMillisecondsSinceEpoch(0);
  double _prefetchLastOffset = 0;

  /// 1 = 向下滚，-1 = 向上滚。方向决定「哪边多预取两屏」。
  double _prefetchDir = 1;

  void _beginReveal() {
    _revealStep = 0;
    _revealTick();
  }

  void _revealTick() {
    if (!mounted || _revealStep >= _revealSteps) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _revealStep >= _revealSteps) return;
      final next = _revealStep + 1;
      setState(() => _revealStep = next >= _revealSteps ? _revealSteps : next);
      if (_revealStep < _revealSteps) _revealTick();
    });
  }

  @override
  void initState() {
    super.initState();
    _syncControllerListener();
    if (!_timeEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _timeEnabled) return;
        galleryTimeTicks.value = const [];
        galleryTimeContentExtent = 0;
      });
    }
  }

  void _syncControllerListener() {
    final controller = _controller;
    if (identical(_listenedController, controller)) return;
    _listenedController?.removeListener(_onExternalScroll);
    _listenedController = controller;
    controller.addListener(_onExternalScroll);
  }

  void _onExternalScroll() {
    // 大跨度跳转（命令 `scroll=…`、ScrollMemory 回位、滚轮甩到底）等于换了一屏：
    // 手没在动时按「新的一屏」重新分帧铺开，别让一帧里建满 65 个卡片
    // （实测单帧 build 52–54.7ms，就是 S4 持续段 p99=40.6ms 的来源）。
    // 手在动时仍走下面那条老口径——交互中不留空白。
    if (mounted && !_applyingRestore && _controller.hasClients) {
      final pos = _controller.position;
      final off = pos.pixels;
      final vp = pos.viewportDimension;
      final handBusy =
          TaskScheduler.instance.interacting || ThumbEngine.scrubbing;
      if (!handBusy &&
          vp > 0 &&
          _revealStep >= _revealSteps &&
          (off - _lastSeenOffset).abs() > vp * 1.5) {
        _beginReveal();
      }
      _lastSeenOffset = off;
    }
    // 手已经在动：铺开立刻补完，交互中不留空白。
    //
    // 只在「真的有人在动」（指针宽限窗口内 / 正拖着滚动条）时补完：启动时的
    // 滚动位置恢复也会走这个监听，若在那里补完，首屏就又会一帧铺满。
    if (_revealStep < _revealSteps &&
        mounted &&
        (TaskScheduler.instance.interacting || ThumbEngine.scrubbing)) {
      setState(() => _revealStep = _revealSteps);
    }
    if (!_applyingRestore) {
      // 用户、滚轮命令或 ScrollMemory 已经先落位：之后任何「旧恢复」都不许
      // 再回填。标志必须在这里无条件立起来，而不是只在「计划进行中」立：
      // 宽度变化现在会先等 150ms 安定再起计划，用户很可能在这段窗口里就
      // 已经滚走了——那种情况下锚点是在滚动之后才采的，回填等于把视口又
      // 推走一次（实测 1200 → 1525）。
      _userScrolledSincePlan = true;
    }
    if (!_planning || _applyingRestore) return;
    // 用户、滚轮命令或 ScrollMemory 已经先落位时，旧计划不得再把它们拉回。
    _restorePending = false;
    _anchor = null;
  }

  @override
  void didUpdateWidget(covariant VirtualGrid old) {
    super.didUpdateWidget(old);
    // 换排序/换成非时间排序：旧刻度立即撤下，新计划算完再发，不许
    // 在新顺序上短暂（或永久）挂着上一份坐标。
    if (!_timeEnabled && galleryTimeTicks.value.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _timeEnabled) return;
        galleryTimeTicks.value = const [];
        galleryTimeContentExtent = 0;
      });
    }
    if (old.controller != widget.controller) {
      if (widget.controller == null) _ownedController ??= ScrollController();
      _syncControllerListener();
    }
  }

  @override
  void dispose() {
    _generation++;
    _resizeSettle?.cancel();
    _planCache.clear();
    _cardCache.clear();
    _listenedController?.removeListener(_onExternalScroll);
    _ownedController?.dispose();
    // 网格走了，出图节流的等待定时器也该走：它挂的是这一屏的卡片回调，
    // 留着只会让事件循环多背一个定时器（测试里会直接报 Timer 未清理）。
    ThumbPace.reset();
    // 换视图/换目录后旧视口的预取没有意义，别再解下去。
    widget.thumbs.stopPrefetch();
    galleryTimeTicks.value = const [];
    galleryTimeContentExtent = 0;
    super.dispose();
  }

  _GridPlanKey _key(double width) => (
        widget.sections == null
            ? 1000 + (widget.grouping ?? galleryGroupingNone)
            : identityHashCode(widget.sections),
        identityHashCode(widget.items),
        widget.items.length,
        widget.mode.index,
        widget.lib.density,
        // 排序进 key：换排序必须重算并重发刻度，旧刻度不许留在新顺序上。
        widget.lib.sortId.hashCode,
        width,
      );

  bool get _timeEnabled {
    if (widget.lib.sortId != 'modified-desc' &&
        widget.lib.sortId != 'modified-asc') {
      return false;
    }
    final sections = widget.sections;
    if (sections == null) {
      return widget.grouping == galleryGroupingNone ||
          widget.grouping == galleryGroupingDay ||
          widget.grouping == galleryGroupingMonth;
    }
    return sections
        .every((s) => s.type == 'none' || s.type == 'day' || s.type == 'month');
  }

  void _captureAnchor() {
    _anchor = null;
    final geometry = _geometry;
    if (geometry == null ||
        !identical(_planSourceItems, widget.items) ||
        !_controller.hasClients) {
      return;
    }
    final offset = _controller.offset.clamp(0.0, geometry.contentHeight);
    final index = geometry.itemAt(offset);
    if (index == null || index >= geometry.itemCount) return;
    _anchor = (index: index, inner: offset - geometry.top[index]);
  }

  Future<void> _inputBreath() {
    final binding = WidgetsBinding.instance;
    final done = Completer<void>();
    late final Timer fallback;
    void finish() {
      if (done.isCompleted) return;
      fallback.cancel();
      done.complete();
    }

    fallback = Timer(const Duration(milliseconds: 1), finish);
    binding.endOfFrame.then((_) => finish());
    binding.scheduleFrame();
    // 可见窗口优先在帧边界继续；occluded/后台窗口没有稳定 vsync 时，
    // 定时器兜底完成。无论哪边先到都取消另一边，不留悬挂 Timer。
    return done.future;
  }

  Future<Map<String, Object>?> _input(
      double width, int generation, _GridPlanKey key) async {
    final density = widget.lib.densityScale;
    final cached = _cachedInput;
    if (cached != null &&
        identical(_cachedInputItems, widget.items) &&
        identical(_cachedInputSections, widget.sections) &&
        _cachedInputGrouping == widget.grouping &&
        _cachedInputDensity == density &&
        _cachedInputWithTime == _timeEnabled) {
      debugGalleryInputCacheHits++;
      // 宽度与布局只改变 worker 的排布参数，底层 typed data 原样复用。
      return Map<String, Object>.of(cached)
        ..['width'] = width
        ..['density'] = density
        ..['mode'] = switch (widget.mode) {
          GridMode.rows => galleryLayoutRows,
          GridMode.cols => galleryLayoutCols,
          GridMode.square => galleryLayoutSquare,
        };
    }
    final inputWatch = Stopwatch()..start();
    debugGalleryInputsStarted++;
    // 首片之前先让骨架和旧画面完成一帧；之后固定分片，避免 17 万条冷路径
    // 在同一个 UI turn 内读完。几何计算仍在后台 isolate。
    await _inputBreath();
    if (!mounted || generation != _generation || _requestedKey != key) {
      debugGalleryInputsCancelled++;
      return null;
    }
    final count = widget.items.length;
    final rowAspects = Float64List(count);
    final colAspects = Float64List(count);
    final audioWidths = Float64List(count);
    final audioFlags = Uint8List(count);
    final yearMonths = Int32List(count);
    final dateKeys = Int32List(count);
    final groupMode = widget.sections == null
        ? widget.grouping ?? galleryGroupingNone
        : galleryGroupingProvided;
    final folderKeys = groupMode == galleryGroupingFolder
        ? List<String>.filled(count, '')
        : const <String>[];
    var chunkAt = inputWatch.elapsedMilliseconds;
    var chunkMax = 0;
    // 让出按**时间片**算，不按条数：Windows 的 `Timer(1ms)` 实际睡 15.6ms，
    // 每 4096 条让一次就是 36 次 × 15.6ms ≈ 0.6 秒的纯等待，还都是掉帧。
    // 干满 6ms 再让，同样 14.7 万条只让 3–5 次。
    const budgetMs = 6;
    for (var i = 0; i < count; i++) {
      final item = widget.items[i];
      final audio = item.kind == MediaKind.audio;
      // 同一个「比例回退」原来在下面算了两遍（行比例和列比例各一次），
      // 14.7 万条就是 14.7 万次多余的分支与查表。
      final fallbackAspect = item.aspect ?? defaultAspect(item.kind, item.ext);
      audioFlags[i] = audio ? 1 : 0;
      rowAspects[i] = audio
          ? audioAspectOf(item).clamp(0.55, 4.2)
          : fallbackAspect.clamp(0.42, 2.1);
      colAspects[i] = fallbackAspect.clamp(0.42, 2.4);
      audioWidths[i] = audioWidthOf(item) * density;
      final when = item.when;
      // 滚动条坐标跟排序键走：按修改时间排序就刻修改时间。刻拍摄时间
      // （when）会与排序顺序脱节、月份复现乱序（2026-12-31 业主报）。
      final modified = item.modified;
      yearMonths[i] = modified.year * 12 + modified.month - 1;
      if (groupMode == galleryGroupingDay ||
          groupMode == galleryGroupingMonth) {
        dateKeys[i] = groupMode == galleryGroupingMonth
            ? when.year * 100 + when.month
            : when.year * 10000 + when.month * 100 + when.day;
      } else if (groupMode == galleryGroupingFolder) {
        folderKeys[i] = item.dir.isEmpty ? '根目录' : item.dir;
      }
      if ((i & 1023) == 1023 &&
          inputWatch.elapsedMilliseconds - chunkAt >= budgetMs) {
        final at = inputWatch.elapsedMilliseconds;
        if (at - chunkAt > chunkMax) chunkMax = at - chunkAt;
        // 分片让路。以前这里是「每 4096 条强制等一整帧」，14.7 万条要白等
        // 36 帧（实测 `GEOINPUT items=147873 ms=913`，其中约 600ms 纯粹在
        // 等帧）。首片之前已经由 `_inputBreath()` 保证旧画面/骨架先画过一帧，
        // 中间这些片只需要把当前这一帧让出去。
        //
        // 让路只在**真有下一帧要交付**时才做，而且等的是「这一帧画完」
        // 而不是一个 0ms 定时器：定时器在「没有事件循环推进」的宿主里
        // （窗口不可见、flutter_test 的假时钟）永远不回来——四个虚拟网格
        // 单测就是因此卡在「计划永远算不完」。空闲时跳过它是安全的：
        // 那时候没有帧需要让，继续算反而更快把首屏交出来。
        final binding = WidgetsBinding.instance;
        if (binding.hasScheduledFrame) {
          await binding.endOfFrame;
        }
        if (!mounted || generation != _generation || _requestedKey != key) {
          return null;
        }
        // 让出之后再起表：chunkMax 只反映同步段，不把等帧算进去。
        chunkAt = inputWatch.elapsedMilliseconds;
      }
    }
    final providedSections = widget.sections ?? const <GallerySection>[];
    final starts = Int32List(providedSections.length);
    final lengths = Int32List(providedSections.length);
    final headers = Float64List(providedSections.length);
    var cursor = 0;
    for (var s = 0; s < providedSections.length; s++) {
      final section = providedSections[s];
      starts[s] = cursor;
      lengths[s] = section.items.length;
      // 空段只在「没有分组」时不给标题。折叠起来的段也是空段，但它的标题
      // 必须留着——那正是用户用来展开它的那一行。
      headers[s] = section.type == 'none'
          ? 0
          : section.type == 'day'
              ? _dayHeaderH
              : _groupHeaderH;
      cursor += section.items.length;
    }
    // sections 与 items 必须来自同一份全量列表。若上游未来改变约定，
    // 用最后一段兜底而不是读取越界；正常路径 cursor 恒等于 count。
    if (cursor != count && providedSections.isNotEmpty) {
      lengths[lengths.length - 1] =
          (count - starts[starts.length - 1]).clamp(0, count);
    }
    final result = <String, Object>{
      'rowAspects': rowAspects,
      'colAspects': colAspects,
      'audioWidths': audioWidths,
      'audioFlags': audioFlags,
      'sectionStarts': starts,
      'sectionLengths': lengths,
      'headerHeights': headers,
      'yearMonths': yearMonths,
      'groupMode': groupMode,
      'dateKeys': dateKeys,
      'folderKeys': folderKeys,
      'dayHeaderHeight': _dayHeaderH,
      'groupHeaderHeight': _groupHeaderH,
      'withTime': _timeEnabled,
      'width': width,
      'density': density,
      'audioRowHeight': kAudioRowHeight,
      'mode': switch (widget.mode) {
        GridMode.rows => galleryLayoutRows,
        GridMode.cols => galleryLayoutCols,
        GridMode.square => galleryLayoutSquare,
      },
    };
    _cachedInput = result;
    _cachedInputItems = widget.items;
    _cachedInputSections = widget.sections;
    _cachedInputGrouping = widget.grouping;
    _cachedInputDensity = density;
    _cachedInputWithTime = _timeEnabled;
    if (traceEnabled && inputWatch.elapsedMilliseconds >= 8) {
      traceLog('GEOINPUT items=$count ms=${inputWatch.elapsedMilliseconds}'
          ' chunkMax=${chunkMax}ms');
    }
    debugGalleryInputsCompleted++;
    return result;
  }

  /// 宽度还在变（拖窗口 / 侧栏折叠展开的动画）时先不排，等它稳住再排。
  ///
  /// 每变一次宽度就起一份后台排布，既追不上手又互相取消——用户看到的是
  /// 「边缘跟着移动，卡片在原地抽」。这里把只有宽度变化的排布推迟到停手
  /// 后 160ms：期间维持旧布局（视口宽窄照变，卡片位置不动），停手一次性
  /// 排准，再按锚点把位置对回去。
  ///
  /// 侧栏折叠/展开走的是同一条路：它在 200–300ms 的动画里逐帧改宽度，
  /// 如果每帧都排，每一帧都要 `compute()` 起一个 isolate、回传 5MB typed
  /// data、再在主 isolate 上重建十几万条的 `List.generate` 与分段 sublist。
  /// 实测（S11）单帧因此 30–45ms，`wait` 21–28ms，慢帧占比 72%。
  bool _deferPlanWhileWidthSettling(_GridPlanKey key) {
    final last = _requestedKey;
    if (last == null || _geometry == null) return false;
    final sameContent = last.$1 == key.$1 &&
        last.$2 == key.$2 &&
        last.$3 == key.$3 &&
        last.$4 == key.$4 &&
        last.$5 == key.$5 &&
        last.$6 == key.$6;
    if (!sameContent) return false;
    if (last.$7 == key.$7) return false;
    final now = DateTime.now();
    if (_seenWidth != key.$7) {
      _seenWidth = key.$7;
      _seenWidthAt = now;
    }
    final since = _seenWidthAt;
    if (since != null &&
        now.difference(since).inMilliseconds >= _widthSettleMs) {
      // 已经稳住了：这一帧就排。
      return false;
    }
    _resizeSettle?.cancel();
    _resizeSettle =
        Timer(const Duration(milliseconds: _widthSettleMs + 20), () {
      if (!mounted) return;
      // 停手后重跑一次 build，让 key 比对落到 _startPlan 上去。
      setState(() {});
    });
    return true;
  }

  /// 宽度「算稳住了」的判据（毫秒）。必须小于一次侧栏动画的时长，否则
  /// 动画期间会被判成「稳住了」而照旧逐帧排。
  static const int _widthSettleMs = 150;

  _PlanCacheEntry? _lookupPlan(_GridPlanKey key) {
    for (var i = 0; i < _planCache.length; i++) {
      final e = _planCache[i];
      if (e.key != key) continue;
      // 光比 key 不够：identityHashCode 会撞，条目/分段列表的对象身份才是
      // 硬条件。两者都必须是同一份实例，几何才对得上。
      if (!identical(e.sourceItems, widget.items)) continue;
      if (!identical(e.sourceSections, widget.sections)) continue;
      if (i != 0) {
        _planCache
          ..removeAt(i)
          ..insert(0, e);
      }
      return e;
    }
    return null;
  }

  void _rememberPlan(_PlanCacheEntry entry) {
    for (var i = 0; i < _planCache.length; i++) {
      final e = _planCache[i];
      if (e.key == entry.key && identical(e.sourceItems, entry.sourceItems)) {
        _planCache
          ..removeAt(i)
          ..insert(0, entry);
        return;
      }
    }
    _planCache.insert(0, entry);
    while (_planCache.length > _planCacheLimit) {
      _planCache.removeLast();
    }
  }

  Future<void> _startPlan(double width, _GridPlanKey key) async {
    _requestedKey = key;
    final generation = ++_generation;
    _planning = true;
    // 「这一屏是不是刚要出现」：之前没有几何，或者换了另一份条目（切页 /
    // 切视图 / 换筛选）。只有这两种情况值得拆帧铺开；窗口被拖着改宽度
    // 重排时没必要让卡片分批出现。
    final freshScreen =
        _geometry == null || !identical(_planSourceItems, widget.items);
    _captureAnchor();
    // 命中缓存（宽度切回来）：整份几何直接复用，跳过 compute 与重建。
    final hit = _lookupPlan(key);
    if (hit != null) {
      debugGalleryPlanCacheHits++;
      // 不在 build 调用栈里 setState：让它落到事件循环的下一拍。
      await Future<void>.delayed(Duration.zero);
      if (!mounted || generation != _generation || _requestedKey != key) {
        if (generation == _generation) _planning = false;
        return;
      }
      _planning = false;
      _commitPlan(
        key: key,
        generation: generation,
        geometry: hit.geometry,
        orderedItems: hit.orderedItems,
        sections: hit.sections,
        freshScreen: freshScreen,
        elapsedMs: 0,
        cacheHit: true,
      );
      return;
    }
    final input = await _input(width, generation, key);
    if (input == null ||
        !mounted ||
        generation != _generation ||
        _requestedKey != key) {
      if (generation == _generation) _planning = false;
      return;
    }
    final stopwatch = Stopwatch()..start();
    try {
      final result = await compute(galleryLayoutWorker, input);
      if (!mounted || generation != _generation || _requestedKey != key) {
        if (generation == _generation) _planning = false;
        return;
      }
      _planning = false;
      final geometry = GalleryGeometry.fromMap(result);
      final providedSections = widget.sections;
      var orderedItems = widget.items;
      var resolvedSections = providedSections;
      if (providedSections == null) {
        final sourceOrder = result['sourceOrder']! as Int32List;
        orderedItems = List<MediaItem>.generate(
          sourceOrder.length,
          (i) => widget.items[sourceOrder[i]],
          growable: false,
        );
        final starts = result['sectionStarts']! as Int32List;
        final lengths = result['sectionLengths']! as Int32List;
        final labels = result['sectionLabels']! as List<String>;
        final types = result['sectionTypes']! as Int32List;
        resolvedSections = List<GallerySection>.generate(labels.length, (i) {
          final start = starts[i];
          final type = switch (types[i]) {
            1 => 'day',
            2 => 'month',
            3 => 'folder',
            _ => 'none',
          };
          return GallerySection(
            type,
            labels[i],
            orderedItems.sublist(start, start + lengths[i]),
          );
        }, growable: false);
      }
      _rememberPlan(_PlanCacheEntry(
        key: key,
        sourceItems: widget.items,
        sourceSections: widget.sections,
        geometry: geometry,
        orderedItems: orderedItems,
        sections: resolvedSections ?? const [],
      ));
      _commitPlan(
        key: key,
        generation: generation,
        geometry: geometry,
        orderedItems: orderedItems,
        sections: resolvedSections ?? const [],
        freshScreen: freshScreen,
        elapsedMs: stopwatch.elapsedMilliseconds,
        cacheHit: false,
      );
    } catch (error) {
      if (!mounted || generation != _generation) return;
      _planning = false;
      setState(() => _planError = error);
      if (traceEnabled) traceLog('GEO plan failed: $error');
    }
  }

  /// 把一份几何落到界面上（命中缓存与真算出来的共用这一条）。
  void _commitPlan({
    required _GridPlanKey key,
    required int generation,
    required GalleryGeometry geometry,
    required List<MediaItem> orderedItems,
    required List<GallerySection> sections,
    required bool freshScreen,
    required int elapsedMs,
    required bool cacheHit,
  }) {
    setState(() {
      _geometry = geometry;
      _geometryItems = orderedItems;
      _planSourceItems = widget.items;
      _geometrySections = sections;
      _planError = null;
      debugGalleryContentHeight = geometry.contentHeight;
      debugGalleryCompletedPlans++;
    });
    // 卡片记忆不在这里作废：顺序表由 `itemsOf` 现读，重排不必把整屏卡片
    // 标脏（见 [_cell]）。
    // 新的一屏：先铺视口前三分之一，随后两帧补完（见 [_revealSteps]）。
    if (freshScreen) _beginReveal();
    _publishTimeTicks(geometry);
    perfMark('geometryPlan', data: {
      'items': geometry.itemCount,
      'ms': elapsedMs,
      'mode': widget.mode.name,
    });
    if (traceEnabled) {
      traceLog('GEO plan${cacheHit ? ' hit' : ''} items=${geometry.itemCount} '
          'ms=$elapsedMs mode=${widget.mode.name} '
          'height=${geometry.contentHeight.round()}');
    }
    final anchor = _userScrolledSincePlan ? null : _anchor;
    final restore = _userScrolledSincePlan ? false : _restorePending;
    _userScrolledSincePlan = false;
    _restorePending = false;
    _anchor = null;
    if (anchor != null || restore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _generation || !_controller.hasClients) {
          return;
        }
        final position = _controller.position;
        var target =
            restore ? _controller.initialScrollOffset : position.pixels;
        if (anchor != null && anchor.index < geometry.itemCount) {
          target = geometry.top[anchor.index] + anchor.inner;
        }
        _applyingRestore = true;
        try {
          _controller.jumpTo(target.clamp(0.0, position.maxScrollExtent));
        } finally {
          _applyingRestore = false;
        }
      });
    }
  }

  void _publishTimeTicks(GalleryGeometry geometry) {
    if (!_timeEnabled ||
        geometry.timeMonths.isEmpty ||
        geometry.contentHeight <= 0) {
      galleryTimeTicks.value = const [];
      galleryTimeContentExtent = 0;
      return;
    }
    final ticks = <ScrollTimeTick>[];
    var previousYear = -1;
    for (var i = 0; i < geometry.timeMonths.length; i++) {
      final value = geometry.timeMonths[i];
      final year = value ~/ 12;
      final month = value % 12 + 1;
      final major = year != previousYear;
      previousYear = year;
      ticks.add(ScrollTimeTick(
        (geometry.timeTop[i] / geometry.contentHeight).clamp(0.0, 1.0),
        '$year年$month月',
        major: major,
      ));
    }
    galleryTimeContentExtent = geometry.contentHeight;
    galleryTimeTicks.value = List<ScrollTimeTick>.unmodifiable(ticks);
  }

  @override
  Widget build(BuildContext context) {
    final sw = BuildProbe.on ? (Stopwatch()..start()) : null;
    final result = LayoutBuilder(
      builder: (context, constraints) {
        // 内容宽度 = 可用宽度 - 左留白 - 右留白。滚动条在视口外占独立
        // 轨道（ScrollMemory 并排布局），不占内容宽度、不用内容让位。
        final width = constraints.maxWidth - Insets.xl - Insets.xl;
        if (width <= 0) return const SizedBox.shrink();
        final key = _key(width);
        if (_requestedKey != key) {
          // 只启动后台工作，不在 build 中 setState；结果按 generation 归属。
          if (!_deferPlanWhileWidthSettling(key)) _startPlan(width, key);
        }
        final geometry = _geometry;
        if (geometry == null) {
          return Center(
            child: _planError == null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 1.6),
                      ),
                      const SizedBox(height: 12),
                      Text('正在准备 ${widget.items.length} 项布局', style: Tx.faint),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('布局暂时不可用', style: Tx.dim),
                      const SizedBox(height: 10),
                      TextButton(
                        onPressed: () => setState(() => _requestedKey = null),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
          );
        }
        return SingleChildScrollView(
          controller: _controller,
          padding: const EdgeInsets.fromLTRB(
              Insets.xl, 0, Insets.xl, Insets.x5l),
          child: SizedBox(
            width: width,
            height: math.max(1, geometry.contentHeight),
            child: ValueListenableBuilder<bool>(
              valueListenable: ThumbEngine.scrubSignal,
              builder: (context, scrubbing, _) => AnimatedBuilder(
                animation: _controller,
                builder: (context, _) => _visibleStack(
                  geometry,
                  constraints.maxHeight,
                  scrubbing,
                ),
              ),
            ),
          ),
        );
      },
    );
    if (sw != null) {
      sw.stop();
      BuildProbe.add(sw.elapsedMicroseconds, tag: 'grid');
      if (traceEnabled && (_memoHit + _memoMiss) > 0) {
        traceLog('CARDMEMO hit=$_memoHit miss=$_memoMiss'
            ' cache=${_cardCache.length}');
        _memoHit = 0;
        _memoMiss = 0;
      }
    }
    return result;
  }

  /// 把视口前后几屏的条目交给缩略图引擎预热。
  ///
  /// 每 32ms 最多一次（滚动帧仍优先），目标窗口变化不大时直接跳过。
  /// 拖滚动条（一次跨很多屏）不预取：中间的屏用户根本不停，预取它们只是
  /// 白解码；松手后当前视口自然会成为新的预取窗口。
  void _maybePrefetch(
      GalleryGeometry geometry, double offset, double viewportHeight) {
    if (ThumbEngine.scrubbing) return;
    final now = DateTime.now();
    if (now.difference(_prefetchAt) < const Duration(milliseconds: 32)) return;
    _prefetchAt = now;
    if (_geometryItems.isEmpty) return;

    final delta = offset - _prefetchLastOffset;
    _prefetchLastOffset = offset;
    if (delta.abs() > 2) _prefetchDir = delta > 0 ? 1 : -1;

    final vp = math.max(viewportHeight, 1.0);
    // 往前 4 屏：用户快速滚时，预取和纹理入场才有存量可吃。往后 1 屏够回滚。
    final ahead = vp * 3.0;
    final behind = vp * 1.0;
    final minY = math.max(0.0, offset - (_prefetchDir < 0 ? ahead : behind));
    final maxY = offset + vp + (_prefetchDir > 0 ? ahead : behind);

    final inView = <MediaItem>[];
    final above = <MediaItem>[];
    final below = <MediaItem>[];
    for (final index in geometry.visibleIndices(minY, maxY)) {
      if (index < 0 || index >= _geometryItems.length) continue;
      final item = _geometryItems[index];
      final top = geometry.top[index];
      final bottom = top + geometry.height[index];
      if (bottom < offset) {
        above.add(item);
      } else if (top > offset + vp) {
        below.add(item);
      } else {
        inView.add(item);
      }
    }
    // 「前方」是滚动方向上的那一半，不是「视口下方」：往上滚时，上方那批
    // 才是马上要出现在屏幕上的。visibleIndices 按 top 升序，反向就是由近到远。
    final aheadItems =
        _prefetchDir > 0 ? below : above.reversed.toList(growable: false);
    final behindItems =
        _prefetchDir > 0 ? above.reversed.toList(growable: false) : below;
    final ordered = <MediaItem>[
      ...inView,
      ...aheadItems,
      ...behindItems,
    ];
    if (ordered.isEmpty) return;
    final limit = ordered.length > 240 ? 240 : ordered.length;
    widget.thumbs.prefetch(
      ordered.sublist(0, limit),
      surface: ThumbEngine.thumbSurfaceGrid,
    );
  }

  Widget _visibleStack(
      GalleryGeometry geometry, double viewportHeight, bool scrubbing) {
    final offset = _controller.hasClients ? _controller.offset : 0.0;
    _maybePrefetch(geometry, offset, viewportHeight);
    // 拖动滚动条期间只铺当前视口。轻量卡在快速位移里本来就看不清楚，
    // 少建几十个 Widget 就是少几十次布局与绘制，拖动帧才留得住；
    // 停手揭示真卡时恢复预取，滚动到边缘不会露白。
    //
    // 预取带不能给太大：每一张进带的卡片都要在同一帧里建树、布局、绘制，
    // 而跳转/甩轮时整窗的条目都换了一批。实测 S4 的持续段 p99 直接由
    // 快速滚动（S2）时预取量要够覆盖几帧，减少每帧 build 新卡片。
    // 但跳转帧不能太大——320/480 首帧 build≈46ms 超标。这里用中等值：
    // 上下各多铺 1-2 行，滚动到边缘不露白同时 build 不超 40ms。
    // 拖动滚动条期间按上面那条口径真的只留「一行的余量」：原来写的是 144/240，
    // 每步跳 4048px（约一整屏）时上下各多铺一两行，单帧要建 65 个卡片，
    // 实测 build 52–54.7ms（S4 持续段 p99=40.6ms 的唯一来源）。96/160 仍能
    // 盖住视口上下各半张卡的错位，但不整行整行地白建。
    final lead = scrubbing ? 96.0 : 180.0;
    final tail = scrubbing ? 160.0 : 300.0;
    final minY = math.max(0.0, offset - lead);
    final tailY = offset + math.max(viewportHeight, 1.0) + tail;
    // 首屏铺开：只铺到本帧允许的那条线，剩下的下一帧补（位置由几何给定，
    // 补进来不会推动已有内容）。`_revealStep == _revealSteps` 时就是全铺。
    final double maxY = _revealStep >= _revealSteps
        ? tailY
        : minY + (tailY - minY) * ((_revealStep + 1) / _revealSteps);
    final headers = geometry.visibleHeaders(minY, maxY).toList();
    final indices = geometry.visibleIndices(minY, maxY).toList();
    // 视口分母递给缩略图批次账（仅 MEDIARY_TRACE，2027-01-02
    // UI/UX 爬坡）：严格视口内（不含上下预取带 lead/tail）的
    // 条目键集合，THUMBSCREEN 的 vpMs 以它为分母判「视口全部
    // 上屏」，预取带先完成不冒充。必须在建卡片之前报，卡片
    // 请求开批时分母才已就位；trace 关闭时整段跳过、零开销。
    // 键只在引擎内对账不进日志（见 ThumbScreenTrace）。
    if (traceEnabled) {
      final vpBottom = offset + math.max(viewportHeight, 1.0);
      final vpKeys = <String>{};
      for (final index in indices) {
        if (index >= _geometryItems.length) continue;
        final top = geometry.top[index];
        if (top < vpBottom && top + geometry.height[index] > offset) {
          vpKeys.add(_geometryItems[index].cacheKey);
        }
      }
      widget.thumbs.noteViewportKeys(vpKeys);
    }
    final sig = (
      indices.isEmpty ? -1 : indices.first,
      indices.isEmpty ? -1 : indices.last,
      indices.length,
      headers.isEmpty ? -1 : headers.first,
      headers.length,
      scrubbing,
      _revealStep,
    );
    final cachedStack = _stackCache;
    if (cachedStack != null &&
        identical(_stackGeometry, geometry) &&
        _stackSig == sig) {
      debugGalleryVisibleCards = indices.length;
      return cachedStack;
    }
    final children = <Widget>[];
    for (final header in headers) {
      final sectionIndex = geometry.headerSection[header];
      if (sectionIndex >= _geometrySections.length) continue;
      children.add(Positioned(
        key: ValueKey('h:$sectionIndex'),
        left: 0,
        right: 0,
        top: geometry.headerTop[header],
        height: geometry.headerHeight[header],
        child: _sectionHeader(_geometrySections[sectionIndex]),
      ));
    }
    var visibleCards = 0;
    for (final index in indices) {
      if (index >= _geometryItems.length) continue;
      final w = geometry.width[index];
      final h = geometry.height[index];
      if (w < 4 || h < 4 || !w.isFinite || !h.isFinite) continue;
      final item = _geometryItems[index];
      visibleCards++;
      children.add(Positioned(
        key: ValueKey(item.cacheKey),
        left: geometry.left[index],
        top: geometry.top[index],
        width: w,
        height: h,
        child: RepaintBoundary(
          child: _cell(item, scrubbing, square: widget.mode == GridMode.square),
        ),
      ));
    }
    debugGalleryVisibleCards = visibleCards;
    final stack = Stack(clipBehavior: Clip.hardEdge, children: children);
    _stackCache = stack;
    _stackGeometry = geometry;
    _stackSig = sig;
    return stack;
  }

  Widget _cell(MediaItem item, bool scrubbing, {bool square = false}) {
    if (scrubbing) return _PlainCard(item, widget.thumbs);
    // 卡片实例按「条目身份 + 布局参数」记住。
    //
    // 为什么要记：索引流式落库时数据版本每秒跳几次，每一次都会把整棵树
    // 重建一遍——42 张卡的 build 虽然各自很便宜（`card=0/42x`），但那 42 个子树
    // 的布局与绘制全在这一帧里，实测单帧 build 40–52ms（S4 持续段 p99=48ms）。
    // 内容没变的卡片交回**同一个 widget 实例**，`Element.updateChild` 会直接
    // 跳过整棵子树，只有真的换了条目/布局参数才重建。
    final key = '${item.cacheKey}|${scrubbing ? 1 : 0}|${square ? 1 : 0}';
    final cached = _cardCache[key];
    if (cached != null) {
      _memoHit++;
      return cached;
    }
    _memoMiss++;
    if (traceEnabled && _memoMiss == 1) {
      traceLog('CARDMISS key=$key cache=${_cardCache.length}');
    }
    if (_cardCache.length > 2048) _cardCache.clear();
    final built = MediaCard(
      key: ValueKey(item.cacheKey),
      lib: widget.lib,
      thumbs: widget.thumbs,
      item: item,
      // 顺序表用取值器传：点选那一刻读到的永远是最新一份，卡片实例因此
      // 不必因为「重排换了新列表」而重建。
      itemsOf: _listNow,
      // 稳定的回调：不再每帧造一个新闭包，否则上面的记忆一半永远命中不了。
      onOpen: _openItem,
      square: square,
    );
    _cardCache[key] = built;
    return built;
  }

  List<MediaItem> _listNow() => _geometryItems;

  /// 卡片打开的稳定入口（见 [_cell] 里为什么不能用内联闭包）。
  void _openItem(MediaItem item) => widget.onOpen(item);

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
      count: section.count,
      partial: false,
      collapsed: section.collapsed,
      onToggle: widget.onToggleSection == null || section.type != 'folder'
          ? null
          : () => widget.onToggleSection!(section.label),
      icon: section.type == 'folder'
          ? Icons.folder_rounded
          : section.type == 'group'
              ? _groupIcon(section.label)
              : section.type == 'center'
                  ? _centerIcon(section.label)
                  : Icons.calendar_month_rounded,
      // 副标题只留功能性信息（是否已收起、目录的体积与类型），不再写
      // 「这组能干什么」那种说明。
      sub: section.collapsed
          ? '已收起'
          : section.type == 'none' || section.type == 'folder'
              ? _folderSub(section)
              : null,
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

  IconData _centerIcon(String label) => switch (label) {
        '视觉' => Icons.photo_library_outlined,
        '听觉' => Icons.graphic_eq,
        _ => Icons.description_outlined,
      };

  String _folderSub(GallerySection section) {
    final bytes = section.items.fold(0, (s, i) => s + i.size);
    return '${humanSize(bytes)} · ${section.items.map((e) => e.ext).toSet().take(4).join(' / ')}';
  }
}

/// 拖动滚动条期间的轻量卡片：只画缓存图、波形或底色，不启动新解码。
///
/// 位图生命周期必须和 [MiniThumb] 同口径：先拿这一张的 keepAlive 手柄，放手
/// 时过 [RasterFence]。框架在「最后一个监听者被摘掉」时会**立刻** dispose
/// 位图（`ImageStreamCompleter._maybeDispose`，见 `painting/image_stream.dart`），
/// 不用等 ImageCache 淘汰——实测 `TEXUP churn=0` 也照崩。这张卡只在拖动/滑行
/// 期间存在，一进一出就是几十张位图同时创建、同时销毁，而光栅线程此时可能
/// 还在给上一帧上传像素，于是 `Texture_InitializeFromImage` 读到已归还的页
/// （`flutter_windows.dll+0xF8BE3C`，0xC0000005）。网格本体走 `MiniThumb`
/// 已经有栅栏，这里以前是唯一没保护的一条送图路。
class _PlainCard extends StatefulWidget {
  const _PlainCard(this.item, this.thumbs);

  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  State<_PlainCard> createState() => _PlainCardState();
}

class _PlainCardState extends State<_PlainCard> {
  /// 必须与下面 `Image.memory(..., cacheWidth: _cw)` 完全一致：宽度不同就是
  /// 换 provider、换缓存键，keepAlive 也拿在另一张位图上，等于没保护。
  static const int _cw = 160;

  Uint8List? _bytes;
  ImageStreamCompleterHandle? _hold;

  @override
  void initState() {
    super.initState();
    _bytes = widget.thumbs.peekBytes(widget.item);
    _holdDecoded();
  }

  @override
  void didUpdateWidget(covariant _PlainCard old) {
    super.didUpdateWidget(old);
    if (old.item.id == widget.item.id) return;
    _bytes = widget.thumbs.peekBytes(widget.item);
    _holdDecoded();
  }

  void _holdDecoded() {
    _releaseHold();
    final bytes = _bytes;
    if (bytes == null) return;
    final provider = ResizeImage.resizeIfNeeded(_cw, null, MemoryImage(bytes));
    final completer = provider.resolve(ImageConfiguration.empty).completer;
    if (completer == null) return;
    _hold = completer.keepAlive();
  }

  /// 放手同样过栅栏：光栅是独立队列，能落后 UI 一两秒。
  void _releaseHold() {
    final hold = _hold;
    _hold = null;
    if (hold != null) RasterFence.retire(hold.dispose);
  }

  @override
  void dispose() {
    _releaseHold();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    final item = widget.item;
    final peaks = item.peaks ?? item.audio?.bars;
    Widget? art;
    if (bytes != null) {
      art = Image.memory(
        bytes,
        fit: BoxFit.cover,
        cacheWidth: _cw,
        filterQuality: FilterQuality.low,
        gaplessPlayback: true,
      );
    } else if (peaks != null && peaks.isNotEmpty) {
      art = CustomPaint(
        painter: _PlainWave(peaks, Pal.inkSoft),
        child: const SizedBox.expand(),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(Radii.card),
      child: DecoratedBox(
        decoration: BoxDecoration(color: Pal.bg2),
        child:
            art == null ? const SizedBox.expand() : SizedBox.expand(child: art),
      ),
    );
  }
}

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

/// 一份算好的几何计划（见 [_VirtualGridState._planCache]）。
///
/// 除了几何本身，还要留住「条目顺序」与「分段」：这两样是拿 `sourceOrder`
/// 现算的（`List.generate` + 每段 `sublist`），十几万条的引用拷贝不能每次
/// 切宽度都重来一遍。`sourceItems` / `sourceSections` 用来证明这份计划对应
/// 的确实是当前这一份数据——`identityHashCode` 会撞，对象身份不会。
class _PlanCacheEntry {
  _PlanCacheEntry({
    required this.key,
    required this.sourceItems,
    required this.sourceSections,
    required this.geometry,
    required this.orderedItems,
    required this.sections,
  });

  final _GridPlanKey key;
  final List<MediaItem> sourceItems;
  final List<GallerySection>? sourceSections;
  final GalleryGeometry geometry;
  final List<MediaItem> orderedItems;
  final List<GallerySection> sections;
}
