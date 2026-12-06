import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';

import '../centers.dart';
import '../library.dart';
import '../models.dart';
import '../perf.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'collections.dart';
import 'common.dart';
import 'content_thumb.dart';
import 'home.dart';
import 'scroll_memory.dart';
import 'settings.dart';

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
        return HomeFeed(lib: lib, thumbs: thumbs, onOpen: onOpen);
      case 'collections':
        return CollectionsPage(lib: lib, thumbs: thumbs, onOpen: onOpen);
      case 'settings':
        return SettingsPage(lib: lib, thumbs: thumbs);
    }
    // 中心页始终保留类型入口，包括该类为空时——否则用户选了空类型
    // 就再也点不回去。
    final onCentre = lib.page.startsWith('center:');
    Widget wrap(Widget body) => onCentre
        ? Column(children: [GroupFilterBar(lib: lib), Expanded(child: body)])
        : body;

    // 滚动到接近底部就展开下一批。数据仍在本机索引里，这不是联网分页，
    // 但能把「一次构建上万张卡片 + 同时解码缩略图」摊到用户真正滚到的位置。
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
              if (!ThumbEngine.scrollbarSeek &&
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
              if (!ThumbEngine.scrollbarSeek &&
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
    if (lib.viewLoading && items.isEmpty) {
      return wrap(GallerySkeleton(
        lib: lib,
        header: lib.view == LibraryView.list,
      ));
    }

    if (items.isEmpty) {
      return wrap(EmptyLibrary(lib: lib, hasLibrary: lib.items.isNotEmpty));
    }

    // 滚动位置由 ScrollMemory 统一管理：换页 / 换视图各自记住，
    // 后台重算期间不再把整棵滚动视图换成骨架屏（那会销毁 ScrollPosition，
    // 用户就被弹回顶端）。竖条也换成自绘的那一条。
    Widget scrolled(Widget Function(BuildContext, ScrollController) builder) =>
        wrap(
          reveal(ScrollMemory(lib: lib, builder: builder)),
        );

    if (lib.view == LibraryView.list) {
      return scrolled((context, c) => _ListView(
          lib: lib,
          thumbs: thumbs,
          items: items,
          onOpen: onOpen,
          controller: c));
    }
    if (lib.view == LibraryView.timeline) {
      return scrolled((context, c) => TimelineView(
          lib: lib,
          thumbs: thumbs,
          items: items,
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
  const GallerySkeleton({super.key, required this.lib, this.header = false});
  final Library lib;
  final bool header;

  @override
  Widget build(BuildContext context) {
    final progress = lib.viewProgress;
    final rows = header ? 10 : 5;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 6, 22, 20),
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
                style: Tx.faint.copyWith(fontSize: 11),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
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
              const gap = 10.0;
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

  Widget _bone(double width, double height, {double radius = 5}) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: const Color(0x0DFFFFFF),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: const Color(0x08FFFFFF)),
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
      padding: const EdgeInsets.fromLTRB(22, 10, 22, 4),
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
          borderRadius: BorderRadius.circular(20),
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
                fontSize: 11.5,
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
/// 网格的三种铺法：行式瀑布流（高度一致）、列式瀑布流（宽度一致）、整齐网格。
enum GridMode { rows, cols, square }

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
  static const double _gap = 12;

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

  /// 新展开的一批卡片：cacheKey → 入场窗口的截止时间。
  ///
  /// 只有「刚加进来、随即就被构建到」的卡才播入场动画。用户之后才滚到
  /// 的旧卡不播——否则滚动全程每张新出现的卡都在淡入，比不播更吵。
  final Map<String, DateTime> _revealDeadline = {};

  @override
  void didUpdateWidget(covariant VirtualGrid old) {
    super.didUpdateWidget(old);
    final before = old.items.length;
    final after = widget.items.length;
    if (after <= before || before < 0) return;
    final until = DateTime.now().add(const Duration(milliseconds: 380));
    for (var i = before; i < after; i++) {
      _revealDeadline[widget.items[i].cacheKey] = until;
    }
  }

  /// 布局规则（对齐主流相册 / 文件管理器）：行计划只随「内容 + 宽度 + 铺法」
  /// 重建，缩略图陆续到达绝不重排。卡片先占格位、图来了只填充画面，不推挤
  /// 邻居；item.aspect 只在下次布局重建时被采纳。计划本身是 O(n) 纯算术，
  /// ListView.builder 按需实例化条目，滚动条直接读 controller 的实际布局
  /// 高度——三层各管各的，重排不会传导成滚动卡顿。
  Object _token() {
    // Identity + length is enough: Library hands out a fresh list per change.
    return Object.hash(identityHashCode(widget.sections), widget.items.length,
        widget.sections.length, widget.mode.index);
  }

  void _buildPlan(double width) {
    final entries = <_GridEntry>[];
    for (final section in widget.sections) {
      if (section.type != 'none' && section.items.isNotEmpty) {
        entries.add(_HeaderEntry(section));
      }
      switch (widget.mode) {
        case GridMode.square:
          final columns = ((width + _gap) / (172 + _gap)).floor().clamp(2, 12);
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
    if (widget.lib.hasMoreItems) entries.add(const _MoreEntry());
    _entries = entries;
    var total = 0.0;
    for (final e in entries) {
      total += _heightOf(e);
    }
    _contentHeight = total;
    _planWidth = width;
    _planMode = widget.mode;
    _planToken = _token();
  }

  /// 单条目的确切高度（含与下一条之间的间距）。渲染时用同一个值撑开，
  /// 所以布局结果和计划不会有两套数字。
  double _heightOf(_GridEntry e) {
    if (e is _RowEntry) return e.height + _gap;
    if (e is _BandEntry) return e.height + _gap;
    if (e is _HeaderEntry) {
      return e.section.type == 'day' ? _dayHeaderH : _groupHeaderH;
    }
    return _moreH;
  }

  /// 行式瀑布流（高度一致）：行高固定，卡片宽 = 行高 ÷ aspect（aspect = 高/宽），
  /// 也就是图片按行高等比缩放后的**自然宽度**。行不再解方程拉伸到刚好填满
  /// 屏宽——填满必然意味着某张图被拉宽裁切。图片始终完整展示；
  /// 单卡宽度封顶为「半宽 - 一个间距」，保证任何图都能与另一张同行。
  /// 行满时自然占满宽度；不满的行（含末行）从左往右排，不居中。
  List<_GridEntry> _justified(List<MediaItem> list, double width) {
    const rowHeight = 280.0;
    final cap = (width - _gap) / 2;
    final out = <_GridEntry>[];
    var row = <MediaItem>[];
    var widths = <double>[];
    var used = -_gap; // 首张不计前置 gap

    void flush() {
      if (row.isEmpty) return;
      out.add(_RowEntry(row, rowHeight, widths));
      row = <MediaItem>[];
      widths = <double>[];
      used = -_gap;
    }

    for (final item in list) {
      final aspect = (item.aspect ?? defaultAspect(item.kind)).clamp(0.42, 2.1);
      var w = rowHeight / aspect;
      if (w > cap) w = cap;
      if (row.isNotEmpty && used + _gap + w > width) flush();
      row.add(item);
      widths.add(w);
      used += _gap + w;
    }
    flush();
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
    const targetColW = 208.0;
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - 44;
        if (width <= 0) return const SizedBox.shrink();
        if (_planWidth != width ||
            _planMode != widget.mode ||
            _planToken != _token()) {
          _buildPlan(width);
        }
        return ValueListenableBuilder<bool>(
          valueListenable: ThumbEngine.scrubSignal,
          builder: (context, scrubbing, _) => ListView.custom(
            controller: widget.controller,
            padding: const EdgeInsets.fromLTRB(22, 2, 22, 48),
            // 视口外预取一屏多，滚动时下一批卡片的解码已经开跑（相册主流做法）。
            scrollCacheExtent: const ScrollCacheExtent.pixels(420),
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

  Widget _entry(BuildContext context, int index, bool scrubbing) {
    final entry = _entries[index];
    if (entry is _MoreEntry) {
      return SizedBox(height: _moreH, child: _loadMoreFooter());
    }
    if (entry is _HeaderEntry) {
      return SizedBox(
        height: _heightOf(entry),
        child: _sectionHeader(entry.section),
      );
    }
    if (entry is _BandEntry) {
      final b = entry;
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
                          SizedBox(
                            height: b.cellHeights[c][i],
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
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: SizedBox(
        height: r.height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          // 行满时自然占满宽度；不满的行从左往右排，不居中。
          children: [
            for (var i = 0; i < r.items.length; i++)
              Padding(
                padding:
                    EdgeInsets.only(right: i == r.items.length - 1 ? 0 : _gap),
                child: SizedBox(
                  width: r.widths[i],
                  height: r.heights?[i] ?? r.height,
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
      seed: key.hashCode,
      onDone: () {
        if (_revealDeadline.remove(key) == null) return;
        if (mounted) setState(() {});
      },
      child: card,
    );
  }

  Widget _loadMoreFooter() {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 12),
      child: Center(
        child: GestureDetector(
          onTap: widget.lib.loadMoreItems,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0x0DFFFFFF),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: const Color(0x12FFFFFF)),
            ),
            child: Text(
              '继续滚动载入更多 · 已显示 ${widget.items.length} / ${widget.lib.filteredTotal}',
              style: Tx.faint.copyWith(fontSize: 11),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader(GallerySection section) {
    if (section.type == 'day') {
      return _DayHeader(
        label: section.label,
        weekday: weekdayOf(section.items.first.modified),
        year: section.items.first.modified.year,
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
    final hue = hueOf(item.name + item.ext);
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
        painter: _PlainWave(peaks, tintFor(hue, saturation: 0.45, lightness: 0.62)),
        child: const SizedBox.expand(),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Pal.bg3, tintFor(hue, saturation: 0.2, lightness: 0.12)],
          ),
        ),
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

/// 新一批卡片的入场：淡入 + 上浮，错峰几十毫秒，像内容从底部涌上来。
///
/// 时长 240ms、位移 14px，刻意不做弹跳——加载是「有份量」，不是「活泼」。
class _RevealIn extends StatefulWidget {
  const _RevealIn({
    super.key,
    required this.child,
    required this.seed,
    this.onDone,
  });

  final Widget child;

  /// 用来错峰（同一个 key 稳定，动画不会重播）。
  final int seed;
  final VoidCallback? onDone;

  @override
  State<_RevealIn> createState() => _RevealInState();
}

class _RevealInState extends State<_RevealIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  late final Animation<double> _t =
      CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);

  @override
  void initState() {
    super.initState();
    final delay = Duration(milliseconds: (widget.seed.abs() % 5) * 16);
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
    return AnimatedBuilder(
      animation: _t,
      child: widget.child,
      builder: (context, child) => Opacity(
        opacity: _t.value,
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - _t.value)),
          child: child,
        ),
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

/// 增量展示的尾巴：告诉用户还有多少没展开，并给一个明确的载入入口。
class _MoreEntry extends _GridEntry {
  const _MoreEntry();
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

/// ------------------------------------------------------------
/// one day group: header + masonry / uniform grid
/// ------------------------------------------------------------
class SectionBlock extends StatefulWidget {
  const SectionBlock({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.section,
    required this.items,
    required this.onOpen,
    required this.grid,
    this.square = false,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final GallerySection section;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final bool grid;
  final bool square;

  @override
  State<SectionBlock> createState() => _SectionBlockState();
}

class _SectionBlockState extends State<SectionBlock> {
  double _rowsWidth = -1;
  int _rowsToken = -1;
  List<_JustifiedRow> _rows = const [];

  /// 行计划缓存（与 VirtualGrid 同规则）：只随「内容 + 宽度」重建，缩略图
  /// aspect 到达绝不重排，时间轴 / 文件夹视图不再边加载边漂移。
  void _planRows(double width) {
    const maxRowHeight = 302.0;
    const minRowHeight = 150.0;
    const gap = 12.0;
    final rows = <_JustifiedRow>[];
    var row = <MediaItem>[];
    var sumInv = 0.0;

    void flush(double h) {
      if (row.isEmpty) return;
      rows.add(_JustifiedRow(row, h, [
        for (final it in row)
          h / (it.aspect ?? defaultAspect(it.kind)).clamp(0.42, 2.1),
      ]));
      row = <MediaItem>[];
      sumInv = 0;
    }

    for (final item in widget.section.items) {
      final aspect = (item.aspect ?? defaultAspect(item.kind)).clamp(0.42, 2.1);
      final n = row.length + 1;
      final h = (width - gap * (n - 1)) / (sumInv + 1 / aspect);
      row.add(item);
      sumInv += 1 / aspect;
      if (h <= maxRowHeight) flush(h < minRowHeight ? minRowHeight : h);
    }
    if (row.isNotEmpty) {
      var h = (width - gap * (row.length - 1)) / sumInv;
      if (h > maxRowHeight) h = maxRowHeight;
      flush(h);
    }
    _rows = rows;
    _rowsWidth = width;
    _rowsToken =
        widget.section.items.length ^ identityHashCode(widget.section.items);
  }

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    final square = widget.grid || widget.square;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (section.type == 'day')
          _DayHeader(
            label: section.label,
            weekday: weekdayOf(section.items.first.modified),
            year: section.items.first.modified.year,
            count: section.items.length,
            grouped: widget.lib.groupByDay,
            onToggleGroup: widget.lib.toggleGroup,
          )
        else if (section.type == 'month' || section.type == 'folder')
          _GroupHeader(
            label: section.label,
            count: section.items.length,
            icon: section.type == 'folder'
                ? Icons.folder_rounded
                : Icons.calendar_month_rounded,
            sub: section.type == 'month' ? '按月份浏览' : _folderSub(section),
          ),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            if (width <= 0) return const SizedBox.shrink();
            final gap = 12.0;
            if (square) {
              final target = 172.0;
              final columns =
                  ((width + gap) / (target + gap)).floor().clamp(2, 12);
              final tileWidth = (width - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final item in section.items)
                    SizedBox(
                      width: tileWidth,
                      height: tileWidth,
                      child: RepaintBoundary(
                        child: MediaCard(
                          lib: widget.lib,
                          thumbs: widget.thumbs,
                          item: item,
                          items: widget.items,
                          square: true,
                          onOpen: widget.onOpen,
                        ),
                      ),
                    ),
                ],
              );
            }

            if (_rowsWidth != width ||
                _rowsToken !=
                    widget.section.items.length ^
                        identityHashCode(widget.section.items)) {
              _planRows(width);
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final r in _rows)
                  Padding(
                    padding: EdgeInsets.only(bottom: gap),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.start,
                      children: [
                        for (var i = 0; i < r.items.length; i++)
                          Padding(
                            padding: EdgeInsets.only(
                                right: i == r.items.length - 1 ? 0 : gap),
                            child: SizedBox(
                              width: r.widths[i],
                              height: r.height,
                              child: RepaintBoundary(
                                child: MediaCard(
                                  lib: widget.lib,
                                  thumbs: widget.thumbs,
                                  item: r.items[i],
                                  items: widget.items,
                                  onOpen: widget.onOpen,
                                  square: square,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 6),
      ],
    );
  }

  String _folderSub(GallerySection section) {
    final bytes = section.items.fold(0, (s, i) => s + i.size);
    return '${humanSize(bytes)} · ${section.items.map((e) => e.ext).toSet().take(4).join(' / ')}';
  }
}

double defaultAspect(MediaKind kind) => switch (kind) {
      MediaKind.image => 0.72,
      MediaKind.svg => 0.8,
      MediaKind.video => 0.5625,
      MediaKind.audio => 1.0,
      MediaKind.pdf => 1.32,
      MediaKind.markdown ||
      MediaKind.text ||
      MediaKind.code ||
      MediaKind.html =>
        0.74,
      _ => 0.7,
    };

class _JustifiedRow {
  _JustifiedRow(this.items, this.height, this.widths);
  final List<MediaItem> items;
  final double height;

  /// 计划期一次性算好的格位宽度：即使缩略图 aspect 后到，格位也不变。
  final List<double> widths;
}

class _DayHeader extends StatelessWidget {
  const _DayHeader({
    required this.label,
    required this.weekday,
    required this.year,
    required this.count,
    required this.grouped,
    required this.onToggleGroup,
  });

  final String label;
  final String weekday;
  final int year;
  final int count;
  final bool grouped;
  final VoidCallback onToggleGroup;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 22, 2, 12),
      child: Row(
        children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Pal.text2,
                  letterSpacing: 0.2)),
          const SizedBox(width: 8),
          Text(year == DateTime.now().year ? weekday : '$weekday · $year',
              style: Tx.faint),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
            decoration: BoxDecoration(
                color: const Color(0x0DFFFFFF),
                borderRadius: BorderRadius.circular(10)),
            child: Text('$count', style: Tx.faint.copyWith(fontSize: 10)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Container(
              height: 1,
              decoration: const BoxDecoration(
                gradient: LinearGradient(colors: [Pal.line, Color(0x00FFFFFF)]),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Tooltip(
            message: grouped ? '按日期分组：开' : '按日期分组：关',
            child: SoftIconButton(
              icon: grouped ? Icons.calendar_view_day : Icons.view_day,
              size: 24,
              onTap: onToggleGroup,
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader(
      {required this.label,
      required this.count,
      required this.icon,
      this.sub,
      this.partial = false});
  final String label;
  final int count;
  final IconData icon;
  final String? sub;

  /// 当前只是已展开的一部分时，计数带「+」，避免把 119 误读成全部。
  final bool partial;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 20, 2, 10),
      child: Row(
        children: [
          Icon(icon, size: 14, color: Pal.accent),
          const SizedBox(width: 7),
          Text(label,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: Pal.text2)),
          const SizedBox(width: 8),
          if (sub != null) Text(sub!, style: Tx.faint),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
            decoration: BoxDecoration(
                color: const Color(0x0DFFFFFF),
                borderRadius: BorderRadius.circular(10)),
            child: Text(partial ? '$count+' : '$count',
                style: Tx.faint.copyWith(fontSize: 10)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Container(height: 1, color: Pal.line)),
        ],
      ),
    );
  }
}

/// ------------------------------------------------------------
/// card
/// ------------------------------------------------------------
/// 自己认双击，换来「单击立刻响应」。
///
/// `GestureDetector.onDoubleTap` 会让单击一直等到双击窗口结束（约 300ms）才
/// 触发；在相册类界面里，点卡片选中的反馈必须当帧出现，所以第一下按单击
/// 处理，把「是否双击」交给时间戳判断。
class _DoubleTap {
  static const int windowMs = 280;
  int _last = 0;
  String? _key;

  /// 返回 true 表示这一下是双击的第二下。带 key 时只认同一行/同一张卡片，
  /// 避免「点完 A 立刻点 B」被误判成双击而打开错的文件。
  bool register([String? key]) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final hit =
        _last != 0 && now - _last <= windowMs && (key == null || key == _key);
    _last = hit ? 0 : now;
    _key = key;
    return hit;
  }
}

/// 列表视图的行共用一个判定器（行本身是无状态的）。
final _DoubleTap _rowDbl = _DoubleTap();

class MediaCard extends StatefulWidget {
  const MediaCard({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.item,
    required this.items,
    required this.onOpen,
    this.onAspect,
    this.square = false,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final MediaItem item;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final VoidCallback? onAspect;
  final bool square;

  @override
  State<MediaCard> createState() => _MediaCardState();
}

class _MediaCardState extends State<MediaCard> {
  bool _hover = false;
  bool _favHover = false;
  final _DoubleTap _dbl = _DoubleTap();

  /// 记住上一次画出来的选中态：只有真的变了才重建自己。
  /// 一次点选最多影响两张卡片（旧的取消、新的选中），而不是整片网格。
  late bool _selected = widget.lib.selected.contains(widget.item.id);

  @override
  void initState() {
    super.initState();
    widget.lib.selectionRev.addListener(_onSelectionChanged);
  }

  @override
  void dispose() {
    widget.lib.selectionRev.removeListener(_onSelectionChanged);
    super.dispose();
  }

  void _onSelectionChanged() {
    final now = widget.lib.selected.contains(widget.item.id);
    if (now == _selected) return;
    if (mounted) setState(() => _selected = now);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    // 卡片可能被复用到另一个文件上（滚动回收），同步一次真实选中态。
    _selected = widget.lib.selected.contains(item.id);
    final selected = _selected;
    final fav = widget.lib.isFav(item);

    return perfSpan('card', () => _buildCard(item, selected, fav));
  }

  Widget _buildCard(MediaItem item, bool selected, bool fav) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Listener(
        onPointerDown: (_) => perfDown(),
        child: GestureDetector(
          // 单击不等双击窗口：手势竞技场里的 onDoubleTap 会把单击判定推迟到
          // kDoubleTapTimeout（约 300ms），点下去迟迟没有反馈。这里自己认
          // 双击：第一下立刻选中，280ms 内的第二下再打开预览。
          onTap: () {
            perfTap();
            final keys = HardwareKeyboard.instance;
            final double = _dbl.register();
            perfSelect(() {
              widget.lib.select(
                item,
                list: widget.items,
                toggle: keys.isControlPressed || keys.isMetaPressed,
                range: keys.isShiftPressed,
              );
            });
            perfTapFrame();
            if (double) widget.onOpen(item);
          },
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: _hover ? 1 : 0),
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            builder: (context, t, child) => Transform.translate(
              offset: Offset(0, -2 * t),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  boxShadow: t <= 0
                      ? const []
                      : [
                          BoxShadow(
                              color:
                                  Color(0x8C000000).withValues(alpha: 0.55 * t),
                              blurRadius: 14,
                              offset: const Offset(0, 8))
                        ],
                ),
                child: child,
              ),
            ),
            // 选中框不加动画：点下去这一帧就该出现，渐变会被读成「卡」。
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(13),
                border: Border.all(
                  color: selected
                      ? Pal.accent
                      : (_hover ? Pal.lineStrong : Colors.transparent),
                  width: selected ? 2 : 1,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(selected ? 11 : 12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _visual(),

                    if (item.kind == MediaKind.video)
                      Center(
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: const Color(0x99080A0D),
                            shape: BoxShape.circle,
                            border: Border.all(color: const Color(0x26FFFFFF)),
                          ),
                          child: const Icon(Icons.play_arrow_rounded,
                              size: 22, color: Color(0xE6FFFFFF)),
                        ),
                      ),

                    if (item.duration != null && item.duration! > 0)
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xB30A0C0F),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: const Color(0x1AFFFFFF)),
                          ),
                          child: Text(
                            fmtDur(item.duration!),
                            style: const TextStyle(
                                fontSize: 9.5,
                                color: Color(0xE6FFFFFF),
                                height: 1.2),
                          ),
                        ),
                      ),

                    // 叹号不做绝对定位：它属于信息行的行首，随名字一起
                    // 淡入上浮，所以文字块不必为它整体缩进。

                    Positioned.fill(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 180),
                        // 视觉中心靠画面辨识，名称悬停即可；听觉中心与其它可预览
                        // 文件的文件名必须常显，悬停不是唯一入口。
                        opacity: _hover || nameAlwaysVisible(item) ? 1 : 0,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                stops: [0.45, 1.0],
                                colors: [Color(0x00000000), Color(0xD9000000)],
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(10, 0, 10, 9),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.end,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // 其它可预览文件的卡片已经把文件名放在首位，
                                  // 这里不再重复名字，只补充体积与时间。
                                  if (!isOther(item)) ...[
                                    Text(
                                      item.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 11.5,
                                          color: Colors.white,
                                          height: 1.3,
                                          fontWeight: FontWeight.w500),
                                    ),
                                    const SizedBox(height: 2),
                                  ],
                                  Row(
                                    children: [
                                      // content capability badge (PRD 2.0 §7.2)：
                                      // 行内元素，跟着信息行一起上浮，不再靠绝对
                                      // 定位压在左下角（那样会遮住文字，或者逼着
                                      // 整块文字为它让出 24px 缩进）。
                                      if (item.mismatch != null) ...[
                                        Container(
                                          width: 13,
                                          height: 13,
                                          margin: const EdgeInsets.only(right: 4),
                                          decoration: const BoxDecoration(
                                              color: Color(0xCC3A2A16),
                                              shape: BoxShape.circle),
                                          child: const Icon(
                                              Icons.report_gmailerrorred,
                                              size: 9,
                                              color: Pal.accent2),
                                        ),
                                      ],
                                      Expanded(
                                        child: Text(
                                          isOther(item)
                                              ? '${humanSize(item.size)} · ${fmtDate(item.modified)}'
                                              : '${item.kind.label} · ${humanSize(item.size)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 9.5,
                                              color: Color(0x99FFFFFF)),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    // content capability badge 已并入信息行，见上。

                    Positioned(
                      top: 6,
                      left: 6,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: selected || _hover ? 1 : 0,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => widget.lib
                                .select(item, list: widget.items, toggle: true),
                            child: Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: selected
                                    ? Pal.accent
                                    : const Color(0x800A0C0F),
                                shape: BoxShape.circle,
                                border: Border.all(
                                    color: selected
                                        ? Pal.accent
                                        : const Color(0x33FFFFFF)),
                              ),
                              child: Icon(
                                Icons.check_rounded,
                                size: 13,
                                color: selected
                                    ? const Color(0xFF1A1206)
                                    : const Color(0x66FFFFFF),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    Positioned(
                      top: 6,
                      right: 6,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: fav || _hover || _favHover ? 1 : 0,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          onEnter: (_) => setState(() => _favHover = true),
                          onExit: (_) => setState(() => _favHover = false),
                          child: GestureDetector(
                            onTap: () => widget.lib.toggleFav(item),
                            child: Container(
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(
                                color: const Color(0x800A0C0F),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Icon(
                                fav
                                    ? Icons.star_rounded
                                    : Icons.star_border_rounded,
                                size: 14,
                                color:
                                    fav ? Pal.accent : const Color(0xCCFFFFFF),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _visual() {
    final item = widget.item;
    // 听觉中心：波形不是封面，卡片给的是「点一下就听到辨识片段」。
    if (isAudio(item)) {
      return ContentThumb(
          item: item, thumbs: widget.thumbs, dense: widget.square);
    }
    // 其它可预览文件：名字与描述为主，内容透视为辅。
    if (isOther(item)) {
      return DescriptionCard(
          item: item, thumbs: widget.thumbs, dense: widget.square);
    }
    if (item.hasFrameThumb || item.kind == MediaKind.pdf) {
      return MiniThumb(
        item: item,
        thumbs: widget.thumbs,
        onLoaded: (result) {
          if (result.bytes == null) return;
          final before = item.aspect;
          item.aspect = result.aspect;
          if ((before == null || (before - result.aspect).abs() > 0.03) &&
              !widget.square) {
            widget.onAspect?.call();
          }
        },
      );
    }
    return ContentThumb(
        item: item, thumbs: widget.thumbs, dense: widget.square);
  }
}

/// ------------------------------------------------------------
/// list view
/// ------------------------------------------------------------
class _ListView extends StatelessWidget {
  const _ListView({
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    this.controller,
  });
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    // 列表行没有自己的 State，选中高亮靠这条轻量通道刷新（不再是整壳重建）。
    return ValueListenableBuilder<int>(
      valueListenable: lib.selectionRev,
      builder: (context, _, __) => ListView.builder(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 40),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          final selected = lib.selected.contains(item.id);
          return HoverBuilder(
            builder: (context, hover) {
              return GestureDetector(
                onTap: () {
                  final double = _rowDbl.register(item.id);
                  lib.select(item,
                      list: items,
                      toggle: HardwareKeyboard.instance.isControlPressed);
                  if (double) onOpen(item);
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: selected
                        ? Pal.accentSoft
                        : (hover
                            ? const Color(0x0AFFFFFF)
                            : Colors.transparent),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                        color: selected ? Pal.accentLine : Colors.transparent),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 42,
                          height: 42,
                          child: item.hasFrameThumb ||
                                  item.isTextLike ||
                                  item.kind == MediaKind.pdf
                              ? ContentThumb(
                                  item: item, thumbs: thumbs, dense: true)
                              : KindArtwork(item: item, compact: true),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 4,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Tx.body2.copyWith(color: Pal.text)),
                            Text(item.dir.isEmpty ? '根目录' : item.dir,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Tx.faint),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 120,
                        child: item.language != null
                            ? Text(item.language!, style: Tx.faint)
                            : Text(item.ext.toUpperCase(),
                                style: Tx.faint.copyWith(letterSpacing: 0.6)),
                      ),
                      SizedBox(
                          width: 92,
                          child: Text(humanSize(item.size), style: Tx.dim)),
                      SizedBox(
                          width: 96,
                          child: Text(fmtDate(item.modified), style: Tx.dim)),
                      const SizedBox(width: 8),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// ------------------------------------------------------------
/// timeline: 月历 + 单日时间轴（参照 Notion 的 Calendar / Timeline）
/// 旧版只是「按月分组的方形网格」，和网格视图几乎没有区别；
/// 现在改成真正的日历：整月格子 + 每天数量，点某天进当天的小时轴。
/// ------------------------------------------------------------
class TimelineView extends StatefulWidget {
  const TimelineView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    this.controller,
  });
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final ScrollController? controller;

  @override
  State<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends State<TimelineView> {
  bool _monthMode = true;
  DateTime? _day;
  final Set<int> _openHours = {};

  // 月历和单日时间轴共用一条滚动条，但两者内容长度差一个数量级，
  // 各记一份偏移，切回来时不会从顶上重新开始。
  double _monthOffset = 0;
  double _dayOffset = 0;

  void _switchMode(bool month) {
    final c = widget.controller;
    if (c != null && c.hasClients) {
      if (_monthMode) {
        _monthOffset = c.offset;
      } else {
        _dayOffset = c.offset;
      }
    }
    setState(() => _monthMode = month);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctrl = widget.controller;
      if (!mounted || ctrl == null || !ctrl.hasClients) return;
      final target = (month ? _monthOffset : _dayOffset)
          .clamp(0.0, ctrl.position.maxScrollExtent);
      if ((ctrl.offset - target).abs() > 2) ctrl.jumpTo(target);
    });
  }

  @override
  Widget build(BuildContext context) {
    final buckets = widget.lib.daysByDate;
    if (buckets.isEmpty) {
      if (widget.lib.viewLoading) return const SizedBox.shrink();
      return Center(child: Text('这段时间里还没有文件', style: Tx.dim));
    }
    final sortedDays = buckets.keys.toList()..sort((a, b) => b.compareTo(a));
    _day ??= sortedDays.first;

    final months = <DateTime>{};
    for (final d in sortedDays) {
      months.add(DateTime(d.year, d.month, 1));
    }
    final monthList = months.toList()..sort((a, b) => b.compareTo(a));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _toolbar(buckets, monthList),
        Expanded(
          child:
              _monthMode ? _monthList(monthList, buckets) : _dayPane(buckets),
        ),
      ],
    );
  }

  Widget _toolbar(
      Map<DateTime, List<MediaItem>> buckets, List<DateTime> months) {
    final total = buckets.values.fold<int>(0, (a, b) => a + b.length);
    final span = months.isEmpty
        ? ''
        : '${months.last.year}/${months.last.month} — ${months.first.year}/${months.first.month} · 共 $total 个';
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 2, 22, 10),
      child: Row(
        children: [
          _seg('月历', _monthMode, () => _switchMode(true)),
          const SizedBox(width: 6),
          _seg('时间轴', !_monthMode, () => _switchMode(false)),
          const SizedBox(width: 12),
          if (!_monthMode && _day != null)
            GestureDetector(
              onTap: () => _switchMode(true),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child:
                    Text('‹ 回到月历', style: Tx.faint.copyWith(color: Pal.text3)),
              ),
            ),
          const Spacer(),
          Text(span, style: Tx.faint),
        ],
      ),
    );
  }

  Widget _seg(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: active ? Pal.accentSoft : const Color(0x0AFFFFFF),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: active ? Pal.accentLine : Pal.line),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: Tx.family,
            fontSize: 11.5,
            color: active ? Pal.accent2 : Pal.text3,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _monthList(
      List<DateTime> months, Map<DateTime, List<MediaItem>> buckets) {
    return ListView.builder(
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 40),
      itemCount: months.length,
      itemBuilder: (context, index) {
        final month = months[index];
        return _MonthBlock(
          month: month,
          buckets: buckets,
          thumbs: widget.thumbs,
          onPick: (day) => setState(() {
            _day = day;
            _dayOffset = 0;
            _monthMode = false;
            _openHours.clear();
          }),
        );
      },
    );
  }

  Widget _dayPane(Map<DateTime, List<MediaItem>> buckets) {
    final day = _day ?? DateTime.now();
    final list = List<MediaItem>.from(buckets[day] ?? const <MediaItem>[])
      ..sort((a, b) => b.modified.compareTo(a.modified));
    if (list.isEmpty) {
      return Center(child: Text('这一天没有文件', style: Tx.dim));
    }
    final byHour = <int, List<MediaItem>>{};
    for (final item in list) {
      byHour.putIfAbsent(item.modified.hour, () => <MediaItem>[]).add(item);
    }
    final hours = byHour.keys.toList()..sort((a, b) => b.compareTo(a));
    return ListView.builder(
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 40),
      itemCount: hours.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${day.year} 年 ${day.month} 月 ${day.day} 日', style: Tx.h2),
                const SizedBox(width: 10),
                Text('${_weekdayName(day.weekday)} · ${list.length} 个文件',
                    style: Tx.faint.copyWith(fontSize: 11)),
              ],
            ),
          );
        }
        final hour = hours[index - 1];
        final group = byHour[hour]!;
        final last = index == hours.length;
        const cap = 12;
        final expanded = _openHours.contains(hour);
        final shown =
            (!expanded && group.length > cap) ? group.sublist(0, cap) : group;
        final hidden = group.length - shown.length;
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 46,
                child: Padding(
                  padding: const EdgeInsets.only(top: 1, right: 2),
                  child: Text('${two(hour)}:00',
                      style: Tx.faint, textAlign: TextAlign.right),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 10,
                child: Column(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      margin: const EdgeInsets.only(top: 4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Pal.accent,
                        boxShadow: const [
                          BoxShadow(
                              color: Pal.accentSoft,
                              blurRadius: 6,
                              spreadRadius: 1)
                        ],
                      ),
                    ),
                    if (!last)
                      Expanded(child: Container(width: 1, color: Pal.line)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final item in shown)
                        _DayThumb(
                            item: item,
                            thumbs: widget.thumbs,
                            onOpen: widget.onOpen),
                      GestureDetector(
                        onTap: () => setState(() {
                          if (!_openHours.remove(hour)) _openHours.add(hour);
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0x0AFFFFFF),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Pal.line),
                          ),
                          child: Text(
                            hidden > 0
                                ? '还有 $hidden 个 · 展开'
                                : (expanded
                                    ? '收起 · ${group.length} 个'
                                    : '${group.length} 个'),
                            style: Tx.faint.copyWith(fontSize: 10),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

String _weekdayName(int weekday) {
  const names = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return names[(weekday - 1).clamp(0, 6)];
}

class _DayThumb extends StatelessWidget {
  const _DayThumb(
      {required this.item, required this.thumbs, required this.onOpen});
  final MediaItem item;
  final ThumbEngine thumbs;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message:
          '${item.name}\n${two(item.modified.hour)}:${two(item.modified.minute)}',
      waitDuration: const Duration(milliseconds: 380),
      child: GestureDetector(
        onTap: () => onOpen(item),
        child: Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Pal.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: MiniThumb(item: item, thumbs: thumbs),
        ),
      ),
    );
  }
}

/// 一个月的日历格：7 列，格子里是日期 + 当天前 3 张缩略图。
class _MonthBlock extends StatelessWidget {
  const _MonthBlock(
      {required this.month,
      required this.buckets,
      required this.thumbs,
      required this.onPick});
  final DateTime month;
  final Map<DateTime, List<MediaItem>> buckets;
  final ThumbEngine thumbs;
  final void Function(DateTime day) onPick;

  @override
  Widget build(BuildContext context) {
    final first = DateTime(month.year, month.month, 1);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final leading = (first.weekday + 6) % 7; // 周一为第一列
    final rows = ((leading + daysInMonth) / 7).ceil();
    final monthCount = buckets.entries
        .where((e) => e.key.year == month.year && e.key.month == month.month)
        .fold<int>(0, (a, e) => a + e.value.length);
    final now = DateTime.now();

    return Padding(
      padding: const EdgeInsets.only(bottom: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('${month.year} 年 ${month.month} 月',
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Pal.text)),
              const SizedBox(width: 10),
              Text('$monthCount 个', style: Tx.faint),
              const SizedBox(width: 12),
              Expanded(child: Container(height: 1, color: Pal.line)),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final label in const ['一', '二', '三', '四', '五', '六', '日'])
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4, left: 2),
                    child: Text(label, style: Tx.label),
                  ),
                ),
            ],
          ),
          LayoutBuilder(builder: (context, c) {
            const gap = 6.0;
            final cell = (c.maxWidth - gap * 6) / 7;
            return Column(
              children: [
                for (var row = 0; row < rows; row++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: gap),
                    child: Row(
                      children: [
                        for (var col = 0; col < 7; col++)
                          Builder(builder: (context) {
                            final index = row * 7 + col - leading;
                            final inMonth = index >= 0 && index < daysInMonth;
                            final date = inMonth
                                ? DateTime(month.year, month.month, index + 1)
                                : null;
                            final items = date == null ? null : buckets[date];
                            return Padding(
                              padding:
                                  EdgeInsets.only(right: col == 6 ? 0 : gap),
                              child: SizedBox(
                                width: cell,
                                height: 84,
                                child: inMonth
                                    ? _cell(date!, items, now)
                                    : const SizedBox.shrink(),
                              ),
                            );
                          }),
                      ],
                    ),
                  ),
              ],
            );
          }),
        ],
      ),
    );
  }

  Widget _cell(DateTime date, List<MediaItem>? items, DateTime now) {
    final n = items?.length ?? 0;
    final isToday =
        date.year == now.year && date.month == now.month && date.day == now.day;
    final preview =
        items == null ? const <MediaItem>[] : items.take(3).toList();
    return GestureDetector(
      onTap: n == 0 ? null : () => onPick(date),
      child: MouseRegion(
        cursor: n == 0 ? SystemMouseCursors.basic : SystemMouseCursors.click,
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 5),
          decoration: BoxDecoration(
            color: isToday
                ? Pal.accentSoft
                : (n > 0 ? Pal.bg1 : const Color(0x06FFFFFF)),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: isToday ? Pal.accentLine : Pal.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '${date.day}',
                    style: TextStyle(
                      fontFamily: Tx.family,
                      fontSize: 11.5,
                      fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                      color: isToday
                          ? Pal.accent2
                          : (n > 0 ? Pal.text2 : Pal.text4),
                    ),
                  ),
                  const Spacer(),
                  if (n > 0) Text('$n', style: Tx.faint),
                ],
              ),
              const Spacer(),
              if (preview.isNotEmpty)
                Row(
                  children: [
                    for (final item in preview)
                      Padding(
                        padding: const EdgeInsets.only(right: 3),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: MiniThumb(item: item, thumbs: thumbs),
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// ------------------------------------------------------------
/// folder: group by directory
/// ------------------------------------------------------------
class FolderView extends StatelessWidget {
  const FolderView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    this.controller,
  });
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<MediaItem>>{};
    for (final item in items) {
      groups
          .putIfAbsent(item.dir.isEmpty ? '根目录' : item.dir, () => [])
          .add(item);
    }
    final keys = groups.keys.toList()..sort((a, b) => a.compareTo(b));
    return VirtualGrid(
      lib: lib,
      thumbs: thumbs,
      sections: [
        for (final key in keys) GallerySection('folder', key, groups[key]!),
      ],
      items: items,
      onOpen: onOpen,
      mode: GridMode.rows,
      controller: controller,
    );
  }
}

/// ------------------------------------------------------------
/// empty state
/// ------------------------------------------------------------
class EmptyLibrary extends StatelessWidget {
  const EmptyLibrary({super.key, required this.lib, required this.hasLibrary});
  final Library lib;
  final bool hasLibrary;

  @override
  Widget build(BuildContext context) {
    final noFiles = !hasLibrary;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                border:
                    Border.all(color: Pal.accentLine.withValues(alpha: 0.35)),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF1B2029), Color(0xFF101318)],
                ),
                boxShadow: const [
                  BoxShadow(
                      color: Color(0x66000000),
                      blurRadius: 40,
                      offset: Offset(0, 16))
                ],
              ),
              child: Icon(noFiles ? Icons.layers_outlined : Icons.search,
                  size: 38, color: Pal.accent.withValues(alpha: 0.85)),
            ),
            const SizedBox(height: 22),
            Text(noFiles ? '把任意文件夹变成你的媒体库' : '这里还没有内容', style: Tx.h1),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Text(
                noFiles
                    ? '选一个目录，Mediary 会索引其中的图片、视频、音频、文档、代码与网页，直接以相册的方式铺开。原始文件不动、不复制，随时可以退出。'
                    : '当前「${lib.pageTitle}」下没有可展示的文件。可以换个分类、清空筛选，或者为媒体库添加更多目录。',
                textAlign: TextAlign.center,
                style: Tx.dim.copyWith(height: 1.9, color: Pal.text3),
              ),
            ),
            if (!noFiles && lib.hiddenTypes.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  '已按设置隐藏 .${lib.hiddenTypes.join(' .')} 等类型，可在「设置 → 文件类型」里逐个打开。',
                  textAlign: TextAlign.center,
                  style: Tx.faint.copyWith(color: Pal.text4),
                ),
              ),
            const SizedBox(height: 22),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                _PrimaryButton(
                  icon: Icons.folder_open,
                  label: '添加文件夹',
                  onTap: lib.scanning ? null : () => lib.importFolder(),
                ),
                _GhostButton(
                  icon: Icons.auto_awesome,
                  label: '载入示例库',
                  onTap: lib.scanning ? null : () => lib.loadDemo(),
                ),
                if (!noFiles)
                  _GhostButton(
                    icon: Icons.filter_alt_off,
                    label: '清空筛选',
                    onTap: lib.clearFilters,
                  ),
                if (!noFiles && lib.hiddenTypes.isNotEmpty)
                  _GhostButton(
                    icon: Icons.visibility_outlined,
                    label: '显示被隐藏的类型',
                    onTap: lib.showAllTypes,
                  ),
              ],
            ),
            const SizedBox(height: 30),
            const Wrap(
              spacing: 22,
              children: [
                _Hint(icon: Icons.image, text: '图片 / GIF / SVG'),
                _Hint(icon: Icons.movie, text: '视频 / 音频'),
                _Hint(icon: Icons.picture_as_pdf, text: 'PDF / Markdown / 代码'),
                _Hint(icon: Icons.public, text: '网页可运行'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: hover ? const Color(0x2EE8B473) : const Color(0x1FE8B473),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: hover ? Pal.accent : Pal.accentLine),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: Pal.accent2),
              const SizedBox(width: 7),
              Text(label,
                  style: const TextStyle(fontSize: 12, color: Pal.accent2)),
            ],
          ),
        ),
      );
    });
  }
}

class _GhostButton extends StatelessWidget {
  const _GhostButton({required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: hover ? Pal.bg3 : Pal.bg2,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: Pal.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: Pal.text3),
              const SizedBox(width: 7),
              Text(label, style: Tx.dim.copyWith(color: Pal.text2)),
            ],
          ),
        ),
      );
    });
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: Pal.text4),
        const SizedBox(width: 5),
        Text(text, style: Tx.faint),
      ],
    );
  }
}
