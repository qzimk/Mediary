/// 全量虚拟网格：稳定几何计划 + 视口卡片实体化。
///
/// 不再让 SliverList 管理巨大占位带，也不在滚动监听里迁移数据窗口。
/// 全库只保存 typed data 坐标，Widget 只覆盖视口与少量预取范围。
part of '../gallery.dart';

enum GridMode { rows, cols, square }

typedef _GridPlanKey = (int, int, int, int, int, double);

/// 回归探针：用于证明跳到远处时实体卡片数仍有界、总高度不随滚动增长。
int debugGalleryVisibleCards = 0;
int debugGalleryCompletedPlans = 0;
int debugGalleryInputsStarted = 0;
int debugGalleryInputsCompleted = 0;
int debugGalleryInputsCancelled = 0;
int debugGalleryInputCacheHits = 0;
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
  });

  final Library lib;
  final ThumbEngine thumbs;
  final List<GallerySection>? sections;
  final int? grouping;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final GridMode mode;
  final ScrollController? controller;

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
  ({int index, double inner})? _anchor;

  Map<String, Object>? _cachedInput;
  List<MediaItem>? _cachedInputItems;
  List<GallerySection>? _cachedInputSections;
  int? _cachedInputGrouping;
  double? _cachedInputDensity;
  bool? _cachedInputWithTime;

  ScrollController? _ownedController;
  ScrollController? _listenedController;
  Timer? _resizeSettle;
  ScrollController get _controller =>
      widget.controller ?? (_ownedController ??= ScrollController());

  @override
  void initState() {
    super.initState();
    _syncControllerListener();
  }

  void _syncControllerListener() {
    final controller = _controller;
    if (identical(_listenedController, controller)) return;
    _listenedController?.removeListener(_onExternalScroll);
    _listenedController = controller;
    controller.addListener(_onExternalScroll);
  }

  void _onExternalScroll() {
    if (!_planning || _applyingRestore) return;
    // 用户、滚轮命令或 ScrollMemory 已经先落位时，旧计划不得再把它们拉回。
    _restorePending = false;
    _anchor = null;
  }

  @override
  void didUpdateWidget(covariant VirtualGrid old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (widget.controller == null) _ownedController ??= ScrollController();
      _syncControllerListener();
    }
  }

  @override
  void dispose() {
    _generation++;
    _resizeSettle?.cancel();
    _listenedController?.removeListener(_onExternalScroll);
    _ownedController?.dispose();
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
    for (var i = 0; i < count; i++) {
      final item = widget.items[i];
      final audio = item.kind == MediaKind.audio;
      audioFlags[i] = audio ? 1 : 0;
      rowAspects[i] = audio
          ? audioAspectOf(item).clamp(0.55, 4.2)
          : (item.aspect ?? defaultAspect(item.kind)).clamp(0.42, 2.1);
      colAspects[i] =
          (item.aspect ?? defaultAspect(item.kind)).clamp(0.42, 2.4);
      audioWidths[i] = audioWidthOf(item) * density;
      final when = item.when;
      yearMonths[i] = when.year * 12 + when.month - 1;
      if (groupMode == galleryGroupingDay ||
          groupMode == galleryGroupingMonth) {
        dateKeys[i] = groupMode == galleryGroupingMonth
            ? when.year * 100 + when.month
            : when.year * 10000 + when.month * 100 + when.day;
      } else if (groupMode == galleryGroupingFolder) {
        folderKeys[i] = item.dir.isEmpty ? '根目录' : item.dir;
      }
      if ((i & 4095) == 4095) {
        WidgetsBinding.instance.scheduleFrame();
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || generation != _generation || _requestedKey != key) {
          return null;
        }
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
      headers[s] = section.type == 'none' || section.items.isEmpty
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
      traceLog('GEOINPUT items=$count ms=${inputWatch.elapsedMilliseconds}');
    }
    debugGalleryInputsCompleted++;
    return result;
  }

  /// 拖面板 / 拖窗口时宽度每帧都变，每变一次就起一份后台排布，既追不上手
  /// 又互相取消——用户看到的是「边缘跟着移动，卡片在原地抽」。这里把只有
  /// 宽度变化的排布推迟到停手后 160ms：拖动期间维持旧布局（视口宽窄照变，
  /// 卡片位置不动），停手一次性排准，再按锚点把位置对回去。
  bool _deferPlanWhileResizing(_GridPlanKey key) {
    final last = _requestedKey;
    if (last == null || _geometry == null) return false;
    final sameContent = last.$1 == key.$1 &&
        last.$2 == key.$2 &&
        last.$3 == key.$3 &&
        last.$4 == key.$4 &&
        last.$5 == key.$5;
    if (!sameContent) return false;
    if (!widget.lib.resizing) return false;
    _resizeSettle?.cancel();
    _resizeSettle = Timer(const Duration(milliseconds: 160), () {
      if (!mounted) return;
      // 停手后重跑一次 build，让 key 比对落到 _startPlan 上去。
      setState(() {});
    });
    return true;
  }

  Future<void> _startPlan(double width, _GridPlanKey key) async {
    _requestedKey = key;
    final generation = ++_generation;
    _planning = true;
    _captureAnchor();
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
      setState(() {
        _geometry = geometry;
        _geometryItems = orderedItems;
        _planSourceItems = widget.items;
        _geometrySections = resolvedSections ?? const [];
        _planError = null;
        debugGalleryContentHeight = geometry.contentHeight;
        debugGalleryCompletedPlans++;
      });
      _publishTimeTicks(geometry);
      perfMark('geometryPlan', data: {
        'items': geometry.itemCount,
        'ms': stopwatch.elapsedMilliseconds,
        'mode': widget.mode.name,
      });
      if (traceEnabled) {
        traceLog('GEO plan items=${geometry.itemCount} '
            'ms=${stopwatch.elapsedMilliseconds} mode=${widget.mode.name} '
            'height=${geometry.contentHeight.round()}');
      }
      final anchor = _anchor;
      final restore = _restorePending;
      _restorePending = false;
      _anchor = null;
      if (anchor != null || restore) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              generation != _generation ||
              !_controller.hasClients) {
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
    } catch (error) {
      if (!mounted || generation != _generation) return;
      _planning = false;
      setState(() => _planError = error);
      if (traceEnabled) traceLog('GEO plan failed: $error');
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
        final width = constraints.maxWidth - 44;
        if (width <= 0) return const SizedBox.shrink();
        final key = _key(width);
        if (_requestedKey != key) {
          // 只启动后台工作，不在 build 中 setState；结果按 generation 归属。
          if (!_deferPlanWhileResizing(key)) _startPlan(width, key);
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
          padding:
              const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, Insets.x5l),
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
      BuildProbe.add(sw.elapsedMicroseconds);
    }
    return result;
  }

  Widget _visibleStack(
      GalleryGeometry geometry, double viewportHeight, bool scrubbing) {
    final offset = _controller.hasClients ? _controller.offset : 0.0;
    // 拖动滚动条期间只铺当前视口。轻量卡在快速位移里本来就看不清楚，
    // 少建几十个 Widget 就是少几十次布局与绘制，拖动帧才留得住；
    // 停手揭示真卡时恢复预取，滚动到边缘不会露白。
    final lead = scrubbing ? 96.0 : 320.0;
    final tail = scrubbing ? 160.0 : 480.0;
    final minY = math.max(0.0, offset - lead);
    final maxY = offset + math.max(viewportHeight, 1.0) + tail;
    final children = <Widget>[];
    for (final header in geometry.visibleHeaders(minY, maxY)) {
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
    for (final index in geometry.visibleIndices(minY, maxY)) {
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
    return Stack(clipBehavior: Clip.hardEdge, children: children);
  }

  Widget _cell(MediaItem item, bool scrubbing, {bool square = false}) {
    if (scrubbing) return _PlainCard(item, widget.thumbs);
    return MediaCard(
      key: ValueKey(item.cacheKey),
      lib: widget.lib,
      thumbs: widget.thumbs,
      item: item,
      items: _geometryItems,
      onOpen: widget.onOpen,
      square: square,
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
      partial: false,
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

/// 拖动滚动条期间的轻量卡片：只画缓存图、波形或底色，不启动新解码。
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
        decoration: const BoxDecoration(color: Pal.bg2),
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
