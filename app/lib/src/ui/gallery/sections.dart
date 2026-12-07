/// 日期分组：头、行式对齐、双击判定
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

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
            weekday: weekdayOf(section.items.first.when),
            year: section.items.first.when.year,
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
                borderRadius: BorderRadius.circular(Radii.pill)),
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
          // 分组名可以是整条文件夹路径，不设上限就会把右侧的计数和横线
          // 挤出屏外（debug 里报 RenderFlex overflowed by 218px）。
          Flexible(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Pal.text2)),
          ),
          const SizedBox(width: 8),
          if (sub != null)
            Flexible(
              child: Text(sub!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.faint),
            ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
            decoration: BoxDecoration(
                color: const Color(0x0DFFFFFF),
                borderRadius: BorderRadius.circular(Radii.pill)),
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

