/// 走道视图：骨架、分组筛选条
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

class GalleryView extends StatelessWidget {
  const GalleryView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem item) onOpen;

  @override
  Widget build(BuildContext context) {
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

    // 网格与瀑布流已经改成"视口窗口"：条目由 VirtualGrid 自己按滚动位置
    // 实体化，不再需要这里替它"滚到底再来一批"。列表也改成直接按全量列表
    // 懒建行（行高固定，本来就不需要预算高度）。只剩文件夹视图仍是前缀模型。
    final prefixPaged = lib.view == LibraryView.folder;
    Widget reveal(Widget body) => NotificationListener<ScrollNotification>(
          onNotification: (n) {
            // 滚动期间暂停冷解码，停下后只补还在屏上的卡片，避免为路过的
            // 每一张卡白算缩略图——这是“快速滑动”最大的一块无用功。
            if (n is ScrollStartNotification) {
              thumbs.beginScroll();
            } else if (n is ScrollUpdateNotification) {
              // 自动展开只认「真实的滚动位移」：滚轮、中键自动滚动、按住内容
              // 拖动。滚动条的 jumpTo 也会派发带 scrollDelta 的 ScrollUpdate，
              // 单看字段区分不开，所以用 scrollbarSeek 同步标志排除它——
              // 拖滚动条（无论跨度大小）永远不展开，整段拖动里列表长度冻结，
              // 用户拉到的每个位置都有提前备好的元素。
              // （loadMoreItems 自带 250ms 节流，滚动中连续触发也只落一批。）
              final d = n.scrollDelta;
              if (prefixPaged &&
                  !ThumbEngine.scrollbarSeek &&
                  d != null &&
                  d > 0 &&
                  n.metrics.axis == Axis.vertical &&
                  n.metrics.extentAfter < 900) {
                lib.loadMoreItems();
              }
            } else if (n is OverscrollNotification) {
              // 已经停在最底端时，滚轮/中键再往下滚不会产生位移（也就没有
              // ScrollUpdate），只有「越界尝试」的 overscroll。这同样是
              // 真实的滚动动作，要触发展开；滚动条的 jumpTo 是静默钳位，
              // 不产生 overscroll，所以「拖滚动条永不展开」依旧成立。
              if (prefixPaged &&
                  !ThumbEngine.scrollbarSeek &&
                  n.overscroll > 0 &&
                  n.metrics.axis == Axis.vertical &&
                  n.metrics.extentAfter < 900) {
                lib.loadMoreItems();
              }
            } else if (n is ScrollEndNotification) {
              // 拖动滚动条时每一次跳转都会配一对 start/end；拖动期间不能
              // 唤醒卡片重取缩略图，松手时由 endScrub 统一唤醒一次。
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
    if (lib.viewLoading && items.isEmpty) {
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

    // 滚动位置由 ScrollMemory 统一管理：换页 / 换视图各自记住，
    // 后台重算期间不再把整棵滚动视图换成骨架屏（那会销毁 ScrollPosition，
    // 用户就被弹回顶端）。竖条也换成自绘的那一条。
    Widget scrolled(Widget Function(BuildContext, ScrollController) builder) =>
        wrap(reveal(ScrollMemory(lib: lib, builder: builder)));

    if (lib.view == LibraryView.list) {
      // 行高是常量，直接按全量列表懒建：不需要"再来一批"，也不需要预算高度。
      final rows = lib.allFiltered;
      return scrolled((context, c) => _ListView(
          lib: lib,
          thumbs: thumbs,
          items: rows,
          onOpen: onOpen,
          controller: c));
    }
    if (lib.view == LibraryView.folder) {
      return scrolled((context, c) => FolderView(
          lib: lib,
          thumbs: thumbs,
          items: items,
          onOpen: onOpen,
          controller: c));
    }

    final sections = lib.sections(items);
    return scrolled((context, c) => VirtualGrid(
          lib: lib,
          thumbs: thumbs,
          sections: sections,
          items: items,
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

/// 载入骨架：点击后立刻出现，用占位块交代“正在整理”，
/// 而不是让用户对着上一屏静止画面等几秒。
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
    final progress = lib.viewProgress;
    final rows = header ? 10 : 5;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Insets.xl, Insets.lg, Insets.xl, Insets.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Pal.accentLine, width: 1.4),
                ),
                alignment: Alignment.center,
                child: Container(
                  width: 3,
                  height: 3,
                  decoration: const BoxDecoration(
                      color: Pal.accent, shape: BoxShape.circle),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '正在整理  ${lib.viewScanned} / ${lib.viewSourceTotal}',
                style: Tx.faint.copyWith(fontSize: 12),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.chip),
                  child: LinearProgressIndicator(
                    value: progress <= 0 ? null : progress,
                    minHeight: 2,
                    backgroundColor: const Color(0x0FFFFFFF),
                    valueColor: const AlwaysStoppedAnimation(Pal.accent),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: LayoutBuilder(builder: (context, c) {
              if (kind == SkeletonKind.calendar) {
                return _calendarBones(c.maxWidth);
              }
              if (header) {
                return ListView.builder(
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: rows,
                  itemBuilder: (context, index) => Padding(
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
                );
              }
              const gap = 8.0;
              final columns =
                  ((c.maxWidth + gap) / (188 + gap)).floor().clamp(2, 8);
              final w = (c.maxWidth - gap * (columns - 1)) / columns;
              return GridView.builder(
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: gap + 14,
                  crossAxisSpacing: gap,
                  childAspectRatio: w / (w * 0.78 + 30),
                ),
                itemCount: columns * rows,
                itemBuilder: (context, index) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                        child: _bone(double.infinity, double.infinity,
                            radius: 10)),
                    const SizedBox(height: 7),
                    _bone(w * 0.62, 9),
                    const SizedBox(height: 5),
                    _bone(w * 0.34, 8),
                  ],
                ),
              );
            }),
          ),
        ],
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
                          color: const Color(0x08FFFFFF),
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
          color: const Color(0x0DFFFFFF),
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
    final groups =
        groupsOfCenter(center).where((g) => (counts[g] ?? 0) > 0).toList();
    // 只有一类时不必占用一行。
    if (groups.length < 2) return const SizedBox.shrink();
    final active = lib.filterGroup;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(Insets.xl, Insets.md, Insets.xl, Insets.xs),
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
          color: selected
              ? Pal.accent.withValues(alpha: 0.16)
              : const Color(0x0FFFFFFF),
          borderRadius: BorderRadius.circular(Radii.pill),
          border: Border.all(
            color: selected
                ? Pal.accent.withValues(alpha: 0.55)
                : const Color(0x14FFFFFF),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? Pal.accent : const Color(0xB3FFFFFF),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 10,
                color: selected
                    ? Pal.accent.withValues(alpha: 0.8)
                    : const Color(0x66FFFFFF),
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
/// 借鉴 Immich 与 Pixtale 的共同做法：换页是「同一块工作区的重排」，不是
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
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return widget.child;
    return TweenAnimationBuilder<double>(
      key: ValueKey(widget.pageKey),
      tween: Tween(begin: 0, end: 1),
      duration: Motion.reveal,
      curve: Motion.decelerate,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, (1 - t) * 6), child: child),
      ),
      child: widget.child,
    );
  }
}

