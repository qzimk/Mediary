// MED-IARY CONTRACT
// 职责：日期分组：头、行式对齐、双击判定
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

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
    var sumAspect = 0.0;

    void flush(double h) {
      if (row.isEmpty) return;
      rows.add(_JustifiedRow(row, h, [
        for (final it in row)
          h * (it.aspect ?? defaultAspect(it.kind, it.ext)).clamp(0.42, 2.1),
      ]));
      row = <MediaItem>[];
      sumAspect = 0;
    }

    for (final item in widget.section.items) {
      final aspect = (item.aspect ?? defaultAspect(item.kind, item.ext)).clamp(0.42, 2.1);
      final n = row.length + 1;
      final h = (width - gap * (n - 1)) / (sumAspect + aspect);
      row.add(item);
      sumAspect += aspect;
      if (h <= maxRowHeight) flush(h < minRowHeight ? minRowHeight : h);
    }
    if (row.isNotEmpty) {
      var h = (width - gap * (row.length - 1)) / sumAspect;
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
            sub: section.type == 'month' ? null : _folderSub(section),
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

/// 听觉页里卡片的**固定行高**。音频卡不做图片那种「按比例缩放到行高」，
/// 卡高统一，宽度才敢拿来当刻度——否则一张长播客会把整行顶到 300 高，
/// 「宽度 = 时长」就变成了「宽度和高度都在变」，读不出规律。
const double kAudioRowHeight = 124;

/// 音频卡的宽度刻度（像素，按 [kAudioRowHeight] 的行高算）：**宽度就是时长**。
///
/// 听觉内容没有画面比例可言，波形又是等高的，唯一天然「有长度」的信息就是
/// 时长：一句 10 秒的提示音、一首 3 分钟的歌、一段半小时的播客，宽度差一眼
/// 就能看出来。这是把最有用的一条信息编码进布局，而不是再挂个文字标签。
///
/// 曲线用 √ 而不是线性：真实音乐库里 90% 集中在 2–6 分钟，线性映射会让它们
/// 挤成一坨同宽的卡；开方把短视频和长播客都推开。
///
/// 刻度（宽 × 高 124）：1 秒≈194、10 秒≈233、1 分钟≈316、3 分钟≈418、
/// 10 分钟≈620 封顶。未知时长取 240（比平均值略窄，不抢注意力）。
double audioWidthOf(MediaItem item) {
  final d = item.duration;
  if (d == null || !d.isFinite || d <= 0) return 240;
  final s = math.sqrt(d.clamp(1.0, 3600.0) / 60.0);
  return (176 + 140 * s).clamp(176.0, 620.0);
}

/// 混排列表（「全部」页里歌和照片挨着）用的比例：横条，**不表达时长**。
/// 混排时时长不是主轴，把音频一律画成细横条就够了，让照片唱主角。
double audioAspectOf(MediaItem item) => 1.9;

/// aspect = 宽/高（w/h），与索引/ThumbResult/几何统一（2026-12-31）。
double defaultAspect(MediaKind kind, [String ext = '']) => ext == 'pdf'
    ? 0.76 // PDF 收入文档后默认比例仍是纸张竖版
    : switch (kind) {
        MediaKind.image => 1.39,
        MediaKind.svg => 1.25,
        MediaKind.video => 1.78,
        MediaKind.audio => 1.0,
      MediaKind.markdown ||
      MediaKind.text ||
      MediaKind.code ||
      MediaKind.html =>
        1.35,
      _ => 1.43,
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
      // 分组头：上 20 / 下 12。和页面 gutter、卡片内边距同一把尺子
      // （原来是 22 / 12，22 不在任何一档上）。
      padding: const EdgeInsets.fromLTRB(2, Insets.xl, 2, Insets.md),
      child: Row(
        children: [
          Text(label,
              style: TextStyle(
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
                color: Pal.veil,
                borderRadius: BorderRadius.circular(Radii.pill)),
            child: Text('$count', style: Tx.faint.copyWith(fontSize: 10)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Container(
              height: 1,
              decoration: BoxDecoration(
                // 渐隐到「同一颜色的透明」，不能用白色透明：浅色主题里
                // 半段会泛白，线看起来像被截断。
                gradient: LinearGradient(
                    colors: [Pal.line, Pal.line.withValues(alpha: 0)]),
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
      this.partial = false,
      this.collapsed = false,
      this.onToggle});
  final String label;
  final int count;
  final IconData icon;
  final String? sub;

  /// 当前只是已展开的一部分时，计数带「+」，避免把 119 误读成全部。
  final bool partial;

  /// 这一段是否是收起的。
  final bool collapsed;

  /// 点标题栏折叠 / 展开。为空表示这一段不支持折叠（日期、类型分组等）。
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(2, 20, 2, 10),
      child: Row(
        children: [
          // 折叠箭头放在最前：它是「这一行能点」的唯一提示，藏在名字后面
          // 就等于没有。收起时朝右、展开时朝下，和树控件一个方向。
          if (onToggle != null) ...[
            AnimatedRotation(
              turns: collapsed ? -0.25 : 0,
              duration: Motion.layout,
              curve: Motion.standard,
              child: Icon(Icons.keyboard_arrow_down_rounded,
                  size: 16, color: Pal.text3),
            ),
            const SizedBox(width: 2),
          ],
          Icon(icon, size: 14, color: Pal.accent),
          const SizedBox(width: 7),
          // 分组名可以是整条文件夹路径，不设上限就会把右侧的计数和横线
          // 挤出屏外（debug 里报 RenderFlex overflowed by 218px）。
          Flexible(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Pal.text2)),
          ),
          // 间距跟着副标题一起出现：月分组现在没有副标题（「按月份浏览」
          // 属于说明句，已清），那个 8 就成了一段谁也没占的横向空当。
          if (sub != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(sub!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.faint),
            ),
          ],
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
            decoration: BoxDecoration(
                color: Pal.veil,
                borderRadius: BorderRadius.circular(Radii.pill)),
            child: Text(partial ? '$count+' : '$count',
                style: Tx.faint.copyWith(fontSize: 10)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Container(height: 1, color: Pal.line)),
        ],
      ),
    );
    if (onToggle == null) return row;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onToggle,
        child: row,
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

