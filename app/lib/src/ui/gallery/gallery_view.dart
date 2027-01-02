// MED-IARY CONTRACT
// 职责：走道视图：骨架、分组筛选条
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 走道视图：骨架、分组筛选条
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

/// 上一帧的「页面 | 视图 | 条数」签名，只用来避免同一条 PAGE 日志被刷屏。
String _pageSig = '';

class GalleryView extends StatelessWidget {
  const GalleryView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    required this.selectionController,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem item) onOpen;
  final TableSelectionController selectionController;

  @override
  Widget build(BuildContext context) {
    // 取证：画廊这一帧到底在渲染哪个页面、拿到多少条。排查「切了页面但画面
    // 没变」时，先看这一行就知道是没切过去、还是切了但条数是 0。
    if (traceEnabled) {
      final sig = '${lib.page}|${lib.view.name}|${items.length}';
      if (sig != _pageSig) {
        _pageSig = sig;
        traceLog('PAGE $sig');
      }
    }
    final sw = traceEnabled ? (Stopwatch()..start()) : null;
    final out = _build(context);
    if (sw != null) {
      sw.stop();
      final micros = sw.elapsedMicroseconds;
      BuildBeat.add('gallery', micros);
      if (micros >= 8000) {
        traceLog('VIEWBUILD ${lib.page}/${lib.view.name} ms=${micros ~/ 1000}');
      }
    }
    return out;
  }

  Widget _build(BuildContext context) {
    switch (lib.page) {
      case 'recap':
        return _PageIn(
          pageKey: 'recap',
          child: HomeFeed(lib: lib, thumbs: thumbs, onOpen: onOpen),
        );
      case 'collections':
        return _PageIn(
          pageKey: 'collections',
          child: CollectionsPage(lib: lib, thumbs: thumbs, onOpen: onOpen),
        );
      case 'settings':
        return _PageIn(
          pageKey: 'settings',
          child: SettingsPage(lib: lib, thumbs: thumbs),
        );
      case 'dups':
        return _PageIn(
          pageKey: 'dups',
          child: DupsPage(lib: lib, thumbs: thumbs, onOpen: onOpen),
        );
    }
    // 中心页始终保留类型入口，包括该类为空时——否则用户选了空类型
    // 就再也点不回去。
    final onCentre = lib.page.startsWith('center:');
    Widget wrap(Widget body) => onCentre
        ? Column(children: [GroupFilterBar(lib: lib), Expanded(child: body)])
        : body;

    // 只管理缩略图调度。本地全量索引不再因滚动而扩大数据列表；
    // 可见卡片由 VirtualGrid 按坐标实体化，内容总高度从计划完成起固定。
    Widget reveal(Widget body) => NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n is ScrollStartNotification) {
              thumbs.beginScroll();
            } else if (n is ScrollEndNotification) {
              if (ThumbEngine.scrubbing) {
                ThumbEngine.noteScrubLoadMore();
                return false;
              }
              thumbs.endScroll();
            }
            return false;
          },
          child: body,
        );

    // 首次进入或数据版本刚变化：先画骨架，后台分批算完再替换。
    // 骨架形态跟视图走（日历给月格骨，列表给行骨），否则「整理中」和
    // 「整理完」之间会跳一下。
    final spec = specOfView(lib.view);
    if ((lib.viewLoading || lib.indexLoading) && items.isEmpty) {
      return wrap(GallerySkeleton(
        lib: lib,
        kind: spec.skeleton,
        header: lib.view == LibraryView.list,
      ));
    }

    if (items.isEmpty) {
      return wrap(EmptyLibrary(lib: lib, hasLibrary: lib.items.isNotEmpty));
    }

    // 时间轴不进「分页 + 滚动记忆」那条线：它的范围由年月选择器决定，
    // 滚到底没有「下一批」可放。硬套 reveal 只会白算一批 items，
    // 还会让「这个月有多少个」在加载前后对不上。见 view_spec.dart。
    if (!spec.paged) {
      // 仍然要问一次 `filtered()`（结果丢掉）：它是「这份数据还认不认」
      // 的唯一入口——索引是流式进来的，每灌一批、每条筛选条件变化，都得
      // 让它把 key 重新对一遍，构视图任务才会重算按日聚合。不调这一下，
      // 时间轴会停在上一次算到的那批条目上（实测开机后只剩最近 8000 条）。
      lib.filtered();
      return wrap(TimelineView(
        lib: lib,
        thumbs: thumbs,
        onOpen: onOpen,
      ));
    }

    // 滚动位置仍按「页面 × 视图」记忆，但滚动不再触发渐进补批。
    // 时间刻度只属于虚拟网格（它按当前排序发刻度）；列表/表格不发，
    // 挂上只会读到上一视图的旧坐标串台。
    Widget scrolled(Widget Function(BuildContext, ScrollController) builder,
            {bool bar = true, bool ticks = false}) =>
        wrap(reveal(ScrollMemory(
            lib: lib,
            progressive: false,
            bar: bar,
            timeTicks: ticks,
            builder: builder)));

    // 全量列表只是 MediaItem 引用，不等于全量 Widget。各视图只实体化
    // 视口附近的内容，预览与多选也能直接使用完整的本地结果集。
    final allItems = lib.filteredForSelection();
    if (lib.view == LibraryView.table) {
      // 竖向滚动条由表格自己画在右缘窄槽里（见 table_view.dart 的 build），
      // 外层这条 24px 轨道不画：它会压在表格最右那一列上。
      return scrolled(
          (context, c) => TableView(
                lib: lib,
                thumbs: thumbs,
                items: allItems,
                onOpen: onOpen,
                selectionController: selectionController,
                controller: c,
              ),
          bar: false);
    }
    if (lib.view == LibraryView.list) {
      return scrolled((context, c) => _ListView(
          lib: lib,
          thumbs: thumbs,
          items: allItems,
          onOpen: onOpen,
          controller: c));
    }

    final directGrouping = lib.page.startsWith('center:')
        ? null
        : switch (lib.groupId) {
            'none' => galleryGroupingNone,
            'day' => galleryGroupingDay,
            'month' => galleryGroupingMonth,
            _ => null,
          };
    final List<GallerySection>? sections;
    if (directGrouping == null) {
      final sectionsWatch = Stopwatch()..start();
      sections = lib.sections(allItems);
      if (traceEnabled && sectionsWatch.elapsedMilliseconds >= 8) {
        traceLog('SECTIONS items=${allItems.length} '
            'ms=${sectionsWatch.elapsedMilliseconds} group=${lib.groupId}');
      }
    } else {
      sections = null;
    }
    return scrolled(
        ticks: true,
        (context, c) => VirtualGrid(
              lib: lib,
              thumbs: thumbs,
              sections: sections,
              grouping: directGrouping,
              items: allItems,
              onOpen: onOpen,
              mode: lib.view == LibraryView.grid
                  ? GridMode.square
                  : lib.view == LibraryView.waterfall
                      ? GridMode.cols
                      : GridMode.rows,
              controller: c,
            ));
  }
}

/// 载入骨架：切 scope / 首次索引时立刻出现。
///
/// 两条硬要求（用户拍定）：
/// 1. **立刻出**——它挂在 build 路径上，不等任何异步；
/// 2. **占位尺寸与最终一致**——列宽、行高、间距全部按 `geometry_engine` 的
///    同一套常数算，而且**不画「正在整理 x / y」那一行**：那一行存在与否会
///    把下面的网格整体上下推一次，正是「骨架跳一下」的来源。进度改在状态栏
///    与许可横条里说。
class GallerySkeleton extends StatelessWidget {
  const GallerySkeleton({
    super.key,
    required this.lib,
    this.header = false,
    this.kind = SkeletonKind.grid,
  });
  final Library lib;
  final bool header;
  final SkeletonKind kind;

  @override
  Widget build(BuildContext context) {
    return Padding(
      // 与 VirtualGrid 的内容内边距完全一致：骨架和真内容从同一个 y 开始。
      // 滚动条在视口外占独立轨道，内容右缘只留页面留白，不再让位。
      // 表格骨与真表格同留白（2027-01-01 圆角避让：延长后仍居中，
      // 左右各让半个圆角半径），骨架和真内容同位，不跳。
      padding: kind == SkeletonKind.table
          ? const EdgeInsets.fromLTRB(Insets.xl - Radii.panel / 2, 0,
              Insets.xl - Radii.panel / 2, Insets.xl)
          : const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, Insets.x5l),
      child: LayoutBuilder(builder: (context, c) {
        if (kind == SkeletonKind.calendar) return _calendarBones(c.maxWidth);
        if (kind == SkeletonKind.table) return _tableBones(c);
        if (header) return _listBones(c);
        return _gridBones(c.maxWidth);
      }),
    );
  }

  /// 网格骨：列数与行高取自 `gallery_engine` 的同一套算法。
  /// - 整齐网格：列宽 = 172 × 密度，行高 = 列宽（正方形）；
  /// - 列宽瀑布流：列宽 = 208 × 密度，高度按竖图比例拉长；
  /// - 行式瀑布流：行高 = 260 × 密度，宽度随比例（取 4:3 作为代表值）。
  Widget _gridBones(double maxWidth) {
    const gap = galleryLayoutGap;
    final density = lib.densityScale;
    var mode = lib.view == LibraryView.grid
        ? galleryLayoutSquare
        : lib.view == LibraryView.waterfall
            ? galleryLayoutCols
            : galleryLayoutRows;
    if (mode == galleryLayoutRows && lib.audioContext) mode = galleryLayoutCols;
    double cardW;
    double cardH;
    int maxCols;
    if (mode == galleryLayoutSquare) {
      final target = 172 * density;
      cardW = target;
      cardH = target;
      maxCols = 12;
    } else if (mode == galleryLayoutCols) {
      final target = 208 * density;
      cardW = target;
      cardH = target / 0.78; // 常见竖图比例
      maxCols = 7;
    } else {
      final targetH = 260 * density;
      cardH = targetH;
      cardW = targetH * 1.33;
      maxCols = 12;
    }
    final columns =
        (((maxWidth + gap) / (cardW + gap)).floor()).clamp(2, maxCols);
    final w = (maxWidth - gap * (columns - 1)) / columns;
    final h = mode == galleryLayoutSquare ? w : cardH;
    final rows = ((600 + h) / (h + gap)).ceil().clamp(2, 8);
    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (var i = 0; i < columns * rows; i++)
            SizedBox(
              width: w,
              height: h,
              child: _bone(double.infinity, double.infinity, radius: 10),
            ),
        ],
      ),
    );
  }

  /// 列表骨：行高与真实列表一致（42 缩略图 + 12 行距）。
  Widget _listBones(BoxConstraints c) {
    // 行数按可用高算：写死 10 行在矮视口溢出（439 高溢 81px 实测）。
    final rows =
        c.maxHeight.isFinite ? (c.maxHeight / 52).floor().clamp(1, 10) : 10;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < rows; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                _bone(42, 42, radius: 6),
                const SizedBox(width: 12),
                Expanded(child: _bone(double.infinity, 12)),
                const SizedBox(width: 12),
                _bone(80, 10),
              ],
            ),
          ),
      ],
    );
  }

  /// 表格骨：外框 + 分组条 30 + 表头 40 + 行 44 + 底部横滚条 36。
  ///
  /// 尺寸和列宽直接读 `table_schema` 的常数与 `_kCols`（同一个 library 的
  /// part），所以骨架里每根柱子的 x 坐标就是真表头、真格子将要落下的位置——
  /// 数据到位时只是把灰块换成文字，不是整页重排。
  Widget _tableBones(BoxConstraints c) {
    final h = c.maxHeight.isFinite ? c.maxHeight : 620.0;
    final rows =
        ((h - _kGroupH - _kHeadH - _kStripH) / _kRowH).floor().clamp(3, 24);
    // 骨架与真表同口径整个居中（2027-01-01 业主定）。
    final contentW = _kFrozenW + _kMetaW + _kBarW;
    final frameW = c.maxWidth < contentW ? c.maxWidth : contentW;
    final metaW = (frameW - _kBarW - _kFrozenW).clamp(0.0, double.infinity);

    Widget bar(double w, double hh) => Container(
          width: w,
          height: hh,
          decoration: BoxDecoration(
            color: Pal.veil,
            borderRadius: BorderRadius.circular(3),
          ),
        );

    /// 右侧元数据列：按真列宽铺，放不下的列直接不建（骨架不需要滚）。
    Widget metaRow(double cellH, double barH, {double inset = 10}) {
      final cells = <Widget>[];
      var x = 0.0;
      for (var i = 2; i < _kCols.length; i++) {
        final col = _kCols[i];
        if (x + col.width > metaW) break;
        cells.add(Container(
          width: col.width,
          height: cellH,
          padding: EdgeInsets.symmetric(horizontal: inset),
          alignment: Alignment.centerLeft,
          child: bar(col.width * 0.42, barH),
        ));
        x += col.width;
      }
      return Expanded(child: Row(children: cells));
    }

    return Center(
      child: SizedBox(
        width: frameW,
        child: Container(
          decoration: BoxDecoration(
            color: _cBody,
            borderRadius: BorderRadius.circular(Radii.panel),
            border: Border.all(color: _cFrame),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(Radii.panel),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  height: _kGroupH,
                  color: _cGroupBar,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      bar(30, 8),
                      const SizedBox(width: 34),
                      bar(38, 8),
                      const SizedBox(width: 34),
                      bar(24, 8),
                    ],
                  ),
                ),
                Container(
                  height: _kHeadH,
                  color: _cHead,
                  child: Row(
                    children: [
                      SizedBox(
                          width: _kRowNoW, child: Center(child: bar(10, 10))),
                      Container(
                        width: _kNameW,
                        padding: const EdgeInsets.only(left: 12, right: 10),
                        alignment: Alignment.centerLeft,
                        child: bar(56, 10),
                      ),
                      metaRow(_kHeadH, 10),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    physics: const NeverScrollableScrollPhysics(),
                    itemExtent: _kRowH,
                    itemCount: rows,
                    itemBuilder: (context, i) => Row(
                      children: [
                        SizedBox(
                            width: _kRowNoW, child: Center(child: bar(9, 9))),
                        Container(
                          width: _kNameW,
                          padding: const EdgeInsets.only(left: 12, right: 10),
                          child: Row(
                            children: [
                              Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  color: Pal.veil,
                                  borderRadius:
                                      BorderRadius.circular(Radii.chip),
                                ),
                              ),
                              const SizedBox(width: 10),
                              bar(_kNameW * 0.42, 11),
                            ],
                          ),
                        ),
                        metaRow(_kRowH, 9),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  height: _kStripH,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Insets.lg),
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            height: 6,
                            decoration: BoxDecoration(
                              color: Pal.veil,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                        const SizedBox(width: Insets.md),
                        bar(44, 9),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 月历骨：7 列 × 6 行，格高和真月格一致（144），行距也一致。
  /// 这样「正在整理」那一屏和整理完之后的一屏是同一个骨架，不会跳。
  Widget _calendarBones(double maxWidth) {
    const gap = 6.0;
    final cell = (maxWidth > 44) ? (maxWidth - gap * 6) / 7 : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 工具条：模式段 + 月份标题 + 右侧计数
        Row(
          children: [
            _bone(56, 24, radius: 12),
            const SizedBox(width: 6),
            _bone(56, 24, radius: 12),
            const SizedBox(width: 14),
            _bone(96, 14),
            const Spacer(),
            _bone(40, 10),
          ],
        ),
        const SizedBox(height: 14),
        // 星期行
        Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: i == 6 ? 0 : gap),
                  child: _bone(double.infinity, 10),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        for (var row = 0; row < 6; row++)
          Padding(
            padding: const EdgeInsets.only(bottom: gap),
            child: Row(
              children: [
                for (var col = 0; col < 7; col++)
                  Padding(
                    padding: EdgeInsets.only(right: col == 6 ? 0 : gap),
                    child: SizedBox(
                      width: cell,
                      height: 144,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Pal.veilSoft,
                          borderRadius: BorderRadius.circular(Radii.control),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _bone(double width, double height, {double radius = 5}) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Pal.veil,
          borderRadius: BorderRadius.circular(radius),
        ),
      );
}

/// 中心内部的类型入口。计数来自全库，不受当前类型选择影响，
/// 这样用户随时知道别的类型还有多少内容。
class GroupFilterBar extends StatelessWidget {
  const GroupFilterBar({super.key, required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final center = switch (lib.page) {
      'center:visual' => MediaCenter.visual,
      'center:audio' => MediaCenter.audio,
      'center:other' => MediaCenter.other,
      _ => null,
    };
    if (center == null) return const SizedBox.shrink();
    final counts = lib.groupCounts(center);
    final groups = center == MediaCenter.audio
        ? groupsOfCenter(center)
        : groupsOfCenter(center).where((g) => (counts[g] ?? 0) > 0).toList();
    if (center != MediaCenter.audio && groups.length < 2) {
      return const SizedBox.shrink();
    }
    final active = lib.filterGroup;
    return Container(
      width: double.infinity,
      // 边界退让（设计系统 §3）：上边不带边距——上面是筛选条件行时
      // 它底边已退让 12，上面是工具栏时其底边距 8 即行距，不叠双倍；
      // 下边贴内容边界退让 boundaryRetreat(12)，不许胶囊与第一行
      // 卡片只隔一线。
      padding: const EdgeInsets.fromLTRB(
          Insets.xl, 0, Insets.xl, Insets.boundaryRetreat),
      child: Wrap(
        spacing: 7,
        runSpacing: 7,
        children: [
          _chip(
            label: '全部',
            count: groups.fold<int>(0, (a, g) => a + (counts[g] ?? 0)),
            selected: active == null,
            onTap: () {
              if (active != null) lib.toggleGroupFilter(active);
            },
          ),
          for (final g in groups)
            _chip(
              label: g.label,
              count: counts[g] ?? 0,
              selected: active == g,
              onTap: () => lib.toggleGroupFilter(g),
            ),
        ],
      ),
    );
  }

  Widget _chip({
    required String label,
    required int count,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          // 选中态只用填充和字色两级表达，不再描边。
          // 之前每一颗都是「填充 + 1px 边」，一排胶囊先读成线框、再读成标签。
          color: selected ? Pal.accent.withValues(alpha: 0.16) : Pal.veilHover,
          borderRadius: BorderRadius.circular(Radii.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? Pal.accent : Pal.text2,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 10,
                color: selected ? Pal.accent.withValues(alpha: 0.8) : Pal.text4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// ------------------------------------------------------------
/// Virtualized grid.
///
/// The old layout built *every* card of a section eagerly inside a Wrap, so a
/// month with thousands of files constructed thousands of widgets and fired
/// thousands of thumbnail decodes at once — the main source of jank.
///
/// Here sections are flattened into header + row entries and handed to a
/// ListView.builder, so only the rows on screen are built, and only those ask
/// for thumbnails.
/// ------------------------------------------------------------
/// 网格的三种铺法：行式瀑布流（每行等比铺满）、列式瀑布流（宽度一致）、整齐网格。

/// 页面级入场：首页 / 集合 / 设置之间切换时给一次 160ms 淡入 + 6px 上浮。
///
/// 采用成熟媒体库的共同做法：换页是「同一块工作区的重排」，不是
/// 导航堆栈，所以不给左右滑动的方向感，只做一次很短的出现动画。只挂在三个
/// 非画廊页面上——画廊本身有几千张卡，整棵树包 AnimatedSwitcher 会在过渡
/// 期间把旧树也保活，白白多解一轮缩略图。
class _PageIn extends StatefulWidget {
  const _PageIn({required this.pageKey, required this.child});

  final String pageKey;
  final Widget child;

  @override
  State<_PageIn> createState() => _PageInState();
}

class _PageInState extends State<_PageIn> {
  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
      return widget.child;
    return TweenAnimationBuilder<double>(
      key: ValueKey(widget.pageKey),
      // 不从 0 起：Opacity(0) 会把整页语义摘掉，但页内 Tooltip /
      // MenuAnchor / Slider 的浮层语义节点是嫁接的，框架漏发移除更新，
      // Windows 无障碍桥报 AXTree 错误（2026-12-29）。0.01 肉眼等于
      // 没出现，语义树却始终完整。
      tween: Tween(begin: 0.01, end: 1),
      duration: Motion.reveal,
      curve: Motion.decelerate,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child:
            Transform.translate(offset: Offset(0, (1 - t) * 6), child: child),
      ),
      child: widget.child,
    );
  }
}
