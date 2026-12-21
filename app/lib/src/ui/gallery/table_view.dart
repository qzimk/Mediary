/// 表格视图：一行一个文件，一列一种信息，元数据可以直接在格子里改。
///
/// 参照的是 Notion / Flowus / Wolai 那种「真表格」：有表框、有表头、列与列
/// 之间有分隔线，每一格是独立的单元格。上一版是「一行文本排了几段」——缩略图
/// 挤在名称格子里、没有列线、表头只是几个灰字，看着像列表而不是表格。
///
/// 这一版的结构：
/// * **缩略图单独一列**（自己在表头里占一个格子），名称格里只有名字；
/// * 表头 + 表体共用同一套列宽，格子之间画竖线，行与行画横线，外面一圈表框；
/// * 表头可点：名称 / 类型 / 大小 / 修改时间 / 拍摄时间 按列排序，点第二次反向；
/// * 双击可改的格子进编辑（回车写入、Esc 取消、点别处也算写入），写入仍只走
///   [MetaEditController]（单文件锁、段级快照、索引回写）。
///
/// 元数据（标题 / 关键词）不在索引里，读一次要起一个 exiftool 进程，所以只读
/// 当前视口那几十行，串行排队、读完缓存；读失败显示「读不出」，与「没有值」
/// 区分开。
part of '../gallery.dart';

/// 单元格之间的线。比 [Pal.line] 淡一档：一屏几十条竖线，用分组标题那条线
/// 的强度会变成栅格纸。
const Color _kCellLine = Color(0x14FFFFFF);

const double _kTableRowH = 36;
const double _kTableHeadH = 32;
const double _kTableCheckW = 34;
const double _kTableThumbW = 62;
const double _kTableKindW = 78;
const double _kTableSizeW = 84;
const double _kTableModW = 102;
const double _kTableShotW = 134;

/// 可排序的列。标题 / 关键词不参与排序：它们要先读文件才知道值，按「还没读到」
/// 排序会得到一堆空值堆在顶上的假顺序。
enum _SortCol { name, kind, size, when, shotAt }

class TableView extends StatefulWidget {
  const TableView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    this.controller,
  });

  /// 取证通道：把可见行里第一个能改的单元格切到编辑态。
  ///
  /// 为什么需要它：双击进编辑是鼠标事件，测试环境里注入双击的坐标会随 DPI
  /// 与侧栏宽度漂移（PostMessage 那条路已经证明不可靠），而截图要证明的
  /// 恰恰是「格子里真的能改」。只在 trace 打开时由命令通道调用。
  static void Function(String fieldName)? debugBeginEdit;

  /// 取证通道：按列排序一次（等价于点一下表头）。
  ///
  /// 表头的位置随窗口宽度浮动（名称是弹性列），注入鼠标点击的坐标一换窗口
  /// 就点偏；这条通道只在这条命令下调用 [_sortBy]，走的是同一条路径。
  static void Function(String col)? debugSort;

  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final ScrollController? controller;

  @override
  State<TableView> createState() => _TableViewState();
}

class _TableViewState extends State<TableView> {
  final MetaEditController _ctl = MetaEditController.instance;

  /// 条目 cacheKey → 读到的字段值（null = 这个文件读不出来）。
  /// 「键不存在」与「值是 null」必须分开：前者是还没读，后者是读失败。
  final Map<String, Map<MetaField, Object?>?> _meta = {};
  final List<MediaItem> _queue = <MediaItem>[];
  final Set<String> _queued = <String>{};
  final Set<String> _reading = <String>{};
  Timer? _metaTimer;

  _TableEdit? _editing;
  final _DoubleTap _dbl = _DoubleTap();

  _SortCol? _sortCol;
  bool _asc = true;
  List<MediaItem>? _sorted;
  List<MediaItem>? _sortedSrc;
  _SortCol? _sortedFor;
  bool? _sortedAsc;

  /// 当前这一帧真正显示的行顺序。选中要按它算：排过序之后，按住 Shift
  /// 框选的范围必须跟眼睛看到的顺序一致，不能按原始未排序的下标算。
  List<MediaItem> _visibleRows = const <MediaItem>[];

  @override
  void initState() {
    super.initState();
    TableView.debugBeginEdit = _debugBeginEdit;
    TableView.debugSort = _debugSort;
  }

  @override
  void dispose() {
    TableView.debugBeginEdit = null;
    TableView.debugSort = null;
    _metaTimer?.cancel();
    _queue.clear();
    _editing?.controller.dispose();
    _editing?.focus.dispose();
    super.dispose();
  }

  // ---------------- 排序 ----------------

  void _sortBy(_SortCol col) {
    setState(() {
      if (_sortCol == col) {
        _asc = !_asc;
      } else {
        _sortCol = col;
        _asc = true;
      }
      _sorted = null;
    });
  }

  /// 排过序的行。源 items 与排序状态任一变就重算一次，其余时间复用——
  /// 每次 build 都排 2500 条会把滚动帧拖垮。
  List<MediaItem> get _rows {
    final col = _sortCol;
    if (col == null) return widget.items;
    if (_sorted != null &&
        identical(_sortedSrc, widget.items) &&
        _sortedFor == col &&
        _sortedAsc == _asc) {
      return _sorted!;
    }
    final list = List<MediaItem>.of(widget.items);
    final dir = _asc ? 1 : -1;
    int byName(MediaItem a, MediaItem b) =>
        dir * a.name.toLowerCase().compareTo(b.name.toLowerCase());
    switch (col) {
      case _SortCol.name:
        list.sort(byName);
      case _SortCol.kind:
        list.sort((a, b) {
          final c = a.kind.index.compareTo(b.kind.index);
          return c != 0 ? dir * c : byName(a, b);
        });
      case _SortCol.size:
        list.sort((a, b) {
          final c = a.size.compareTo(b.size);
          return c != 0 ? dir * c : byName(a, b);
        });
      case _SortCol.when:
        list.sort((a, b) {
          final c = a.when.compareTo(b.when);
          return c != 0 ? dir * c : byName(a, b);
        });
      case _SortCol.shotAt:
        list.sort((a, b) {
          final x = a.shotAt;
          final y = b.shotAt;
          // 没有拍摄时间的永远沉底，不跟着升降序翻上去：它们是「缺值」，
          // 不是「最早的」。
          if (x == null && y == null) return byName(a, b);
          if (x == null) return 1;
          if (y == null) return -1;
          final c = x.compareTo(y);
          return c != 0 ? dir * c : byName(a, b);
        });
    }
    _sorted = list;
    _sortedSrc = widget.items;
    _sortedFor = col;
    _sortedAsc = _asc;
    return list;
  }

  // ---------------- 元数据读取 ----------------

  /// 把「这一行要读」排进队列。合并 260ms 内的重复请求：
  /// 滚动时一帧会掠过十几行，不合并就是十几条 exiftool 一起被拉起来。
  void _wantMeta(MediaItem item) {
    final key = item.cacheKey;
    if (_meta.containsKey(key) || _reading.contains(key) || _queued.contains(key)) {
      return;
    }
    if (!formatOfName(item.name).writable) {
      // 不能写的格式连读都不用读：结论是确定的（不支持），记下来就行。
      _meta[key] = null;
      return;
    }
    _queued.add(key);
    _queue.add(item);
    // 快速滚动时一帧换一屏，队列会一直长。只留最近的那几十行：留在前头的
    // 早就滚出视口了，读它们只是在白起 exiftool 进程。
    while (_queue.length > 30) {
      _queued.remove(_queue.removeAt(0).cacheKey);
    }
    _metaTimer ??= Timer(const Duration(milliseconds: 260), _pumpMeta);
  }

  Future<void> _pumpMeta() async {
    _metaTimer = null;
    while (_queue.isNotEmpty && mounted) {
      final item = _queue.removeAt(0);
      final key = item.cacheKey;
      _queued.remove(key);
      _reading.add(key);
      Map<MetaField, Object?>? values;
      try {
        values = await _ctl.readCurrent(item);
      } on Object {
        values = null;
      }
      _reading.remove(key);
      if (!mounted) return;
      setState(() => _meta[key] = values);
    }
  }

  // ---------------- 字段与列 ----------------

  /// 「标题」这一列对不同格式指向不同字段：图片是 XMP:Title，音频是 ID3 Title。
  /// 界面上是同一种信息，写到文件里必须是各自容器认可的那个 tag。
  MetaFieldSpec? _titleSpec(MetaFormat f) {
    final spec = switch (f) {
      MetaFormat.jpeg || MetaFormat.png || MetaFormat.heic => specOf(MetaField.title),
      MetaFormat.mp3 || MetaFormat.flac || MetaFormat.m4a => specOf(MetaField.audioTitle),
      _ => null,
    };
    if (spec == null || !f.writable || !spec.supports(f)) return null;
    return spec;
  }

  MetaFieldSpec? _keywordsSpec(MetaFormat f) {
    final spec = specOf(MetaField.keywords);
    if (!f.writable || !spec.supports(f)) return null;
    return spec;
  }

  MetaFieldSpec? _shotSpec(MetaFormat f) {
    final spec = specOf(MetaField.shotAt);
    if (!f.writable || !spec.supports(f)) return null;
    return spec;
  }

  /// 单元格要显示的字。null = 还没读（显示「…」），'' = 读到但没有值。
  String? _loadedText(MediaItem item, MetaFieldSpec spec) {
    final key = item.cacheKey;
    if (!_meta.containsKey(key)) return null;
    final values = _meta[key];
    if (values == null) return null;
    final v = values[spec.field];
    return v == null ? '' : MetaEditController.displayValue(spec, v);
  }

  // ---------------- 编辑 ----------------

  void _beginEdit(MediaItem item, MetaFieldSpec spec, String initial) {
    final old = _editing;
    if (old != null) {
      old.controller.dispose();
      old.focus.dispose();
    }
    final ctrl = TextEditingController(text: initial)
      ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
    setState(() {
      _editing = _TableEdit(item: item, spec: spec, controller: ctrl, focus: FocusNode());
    });
  }

  void _cancelEdit() {
    final e = _editing;
    if (e == null) return;
    setState(() => _editing = null);
    e.controller.dispose();
    e.focus.dispose();
  }

  Future<void> _commitEdit() async {
    final e = _editing;
    if (e == null || e.saving) return;
    final raw = e.controller.text;
    final value = MetaEditController.parseValue(e.spec, raw);
    // 空 = 清空这一项；非空但解析不了 = 写法不对，整条不提交，也不悄悄截断。
    if (raw.trim().isNotEmpty && value == null) {
      widget.lib.toast('「${e.spec.label}」写法不对：${_hintFor(e.spec)}');
      return;
    }
    setState(() => e.saving = true);
    final r = await _ctl.apply(e.item, {e.spec.field: value});
    if (!mounted) return;
    if (!r.ok) {
      setState(() => e.saving = false);
      widget.lib.toast(r.error ?? '写入失败');
      return;
    }
    _meta.remove(e.item.cacheKey);
    _cancelEdit();
    widget.lib.refreshSelection();
    widget.lib.notifyItemsChanged();
    widget.lib.toast(r.note ?? '已写入「${e.spec.label}」');
    // 写完再读一遍：写进去的值就是文件里的真值，界面不该靠猜。
    if (e.spec.field != MetaField.shotAt) _wantMeta(e.item);
  }

  String _hintFor(MetaFieldSpec spec) => switch (spec.type) {
        MetaFieldType.dateTime => '要写成 2023-08-15 14:22:00',
        MetaFieldType.integer => '要填整数',
        MetaFieldType.coordinate => '要写成 23.5N 或 112.4E',
        MetaFieldType.multiText => '多个值用顿号或逗号分开',
        MetaFieldType.text => '这一项里有写不进去的字符',
      };

  void _tapCell(MediaItem item, MetaFieldSpec spec, String initial) {
    final dbl = _dbl.register('${item.id}|${spec.field.name}');
    widget.lib.select(item,
        list: _visibleRows,
        toggle: HardwareKeyboard.instance.isControlPressed);
    if (!dbl) return;
    // 双击才进编辑。单击永远是「选中」，跟列表视图一个手感。
    _beginEdit(item, spec, initial);
  }

  void _debugSort(String col) {
    final target = switch (col) {
      'name' => _SortCol.name,
      'kind' => _SortCol.kind,
      'size' => _SortCol.size,
      'when' => _SortCol.when,
      'shotAt' => _SortCol.shotAt,
      _ => null,
    };
    if (target == null) return;
    _sortBy(target);
  }

  /// 取证入口：把可见行里第一个「这个字段能改」的单元格切到编辑态。
  ///
  /// `auto` 依次试 拍摄时间 → 标题 → 关键词：截图要证明的是「格子里能改」，
  /// 不挑字段；挑一个真能改的就行。
  void _debugBeginEdit(String fieldName) {
    final src = _visibleRows.isEmpty ? widget.items : _visibleRows;
    final limit = src.length < 12 ? src.length : 12;
    final fields =
        fieldName == 'auto' ? const ['shotAt', 'title', 'keywords'] : <String>[fieldName];
    MediaItem? pickItem;
    MetaFieldSpec? pickSpec;
    for (var i = 0; i < limit; i++) {
      final item = src[i];
      final fmt = formatOfName(item.name);
      for (final f in fields) {
        final spec = switch (f) {
          'shotAt' => _shotSpec(fmt),
          'title' => _titleSpec(fmt),
          'keywords' => _keywordsSpec(fmt),
          _ => null,
        };
        if (spec == null) continue;
        final initial = f == 'shotAt'
            ? (item.shotAt == null
                ? ''
                : MetaEditController.displayValue(spec, item.shotAt))
            : (_loadedText(item, spec) ?? '');
        // 截图要证明「格子里真的能改」，有值的格子比空格子更有说服力：
        // 先记下第一个能改的，遇到带内容的就立刻用它。
        pickItem ??= item;
        pickSpec ??= spec;
        if (initial.isNotEmpty) {
          _beginEdit(item, spec, initial);
          return;
        }
      }
    }
    if (pickItem != null && pickSpec != null) {
      _beginEdit(pickItem, pickSpec, '');
    }
  }

  // ---------------- 渲染 ----------------

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: widget.lib.selectionRev,
      builder: (context, _, __) {
        final rows = _rows;
        _visibleRows = rows;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _hint(),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                    Insets.xl, 0, Insets.xl + ScrollGutter.visual, Insets.x4l),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(Radii.control),
                    border: Border.all(color: _kCellLine),
                  ),
                  child: Column(
                    children: [
                      _header(),
                      Expanded(
                        child: ListView.builder(
                          controller: widget.controller,
                          itemExtent: _kTableRowH,
                          padding: EdgeInsets.zero,
                          itemCount: rows.length,
                          itemBuilder: (context, index) {
                            final item = rows[index];
                            final selected =
                                widget.lib.selected.contains(item.id);
                            return HoverBuilder(
                              builder: (context, hover) =>
                                  _row(item, selected, hover),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _hint() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          Insets.xl, Insets.xs, Insets.xl + ScrollGutter.visual, Insets.sm),
      child: Row(
        children: [
          const Icon(Icons.edit_outlined, size: 12, color: Pal.text4),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
                '点表头排序 · 双击「拍摄时间 / 标题 / 关键词」就地改，回车写入、Esc 取消',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Tx.faint.copyWith(color: Pal.text4)),
          ),
        ],
      ),
    );
  }

  Widget _header() {
    return Container(
      height: _kTableHeadH,
      decoration: const BoxDecoration(
        color: Pal.bg1,
        // 表框是圆角，表头是第一个贴边的面：不给自己加圆角的话，表头的
        // 直角会盖在表框的圆角上，左上角看起来像「缺了一小块」。
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.control)),
        border: Border(bottom: BorderSide(color: _kCellLine)),
      ),
      child: Row(
        children: [
          _headCell(width: _kTableCheckW, child: const SizedBox.shrink()),
          _headCell(
            width: _kTableThumbW,
            alignment: Alignment.center,
            child: Text('缩略图',
                maxLines: 1, style: _headStyle(Pal.text4)),
          ),
          _headCell(
            flex: 3,
            label: '名称',
            col: _SortCol.name,
          ),
          _headCell(
            width: _kTableKindW,
            label: '类型',
            col: _SortCol.kind,
          ),
          _headCell(
            width: _kTableSizeW,
            label: '大小',
            col: _SortCol.size,
          ),
          _headCell(
            width: _kTableModW,
            label: '修改时间',
            col: _SortCol.when,
          ),
          _headCell(
            width: _kTableShotW,
            label: '拍摄时间',
            col: _SortCol.shotAt,
            editable: true,
          ),
          _headCell(flex: 2, label: '标题', editable: true),
          _headCell(flex: 2, label: '关键词', editable: true, last: true),
        ],
      ),
    );
  }

  TextStyle _headStyle(Color color) => Tx.faint.copyWith(
        fontSize: 10.5,
        letterSpacing: 0.4,
        color: color,
        fontWeight: FontWeight.w500,
      );

  Widget _headCell({
    String? label,
    double? width,
    int flex = 0,
    _SortCol? col,
    Widget? child,
    bool editable = false,
    bool last = false,
    Alignment alignment = Alignment.centerLeft,
  }) {
    final active = col != null && _sortCol == col;
    final widgetChild = child ??
        Row(
          children: [
            Flexible(
              child: Text(
                label!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _headStyle(
                    editable || active ? Pal.accent2 : Pal.text4),
              ),
            ),
            if (col != null) ...[
              const SizedBox(width: 2),
              Icon(
                active
                    ? (_asc
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded)
                    : Icons.unfold_more_rounded,
                size: 10,
                color: active ? Pal.accent : Pal.text4,
              ),
            ],
          ],
        );

    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: alignment,
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(right: BorderSide(color: _kCellLine)),
      ),
      child: widgetChild,
    );
    // 注意：Expanded 必须是 Row 的直接子节点，不能先包一层 MouseRegion
    // 再塞回 Row（「Expanded must be placed inside a Flex」）。所以交互层
    // 只能套在格子内容上，尺寸层留在最外面。
    Widget interactive = content;
    if (col != null) {
      interactive = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _sortBy(col),
          child: content,
        ),
      );
    }
    return flex > 0
        ? Expanded(flex: flex, child: interactive)
        : SizedBox(width: width, child: interactive);
  }

  Widget _row(MediaItem item, bool selected, bool hover) {
    final fmt = formatOfName(item.name);
    final shot = _shotSpec(fmt);
    final title = _titleSpec(fmt);
    final keywords = _keywordsSpec(fmt);
    final bg = selected
        ? Pal.accentSoft
        : (hover ? const Color(0x0AFFFFFF) : Colors.transparent);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        final dbl = _dbl.register(item.id);
        widget.lib.select(item,
            list: _visibleRows,
            toggle: HardwareKeyboard.instance.isControlPressed);
        if (dbl) widget.onOpen(item);
      },
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          border: const Border(bottom: BorderSide(color: _kCellLine)),
        ),
        child: Row(
          children: [
            _cell(
              width: _kTableCheckW,
              alignment: Alignment.center,
              child: _RowCheck(
                selected: selected,
                hot: hover || selected,
                onTap: () => widget.lib
                    .select(item, list: _visibleRows, toggle: true),
              ),
            ),
            _cell(
              width: _kTableThumbW,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              // 缩略图先垫一块浅一档的托板再裁画面：深色的图（比如一张深色
              // 截图）直接贴在深色行底上，会读成「这一列是空的」。托板让
              // 「一张图的边界」永远看得见，哪怕图本身几乎全黑。
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: Pal.bg2,
                  borderRadius: BorderRadius.circular(Radii.chip),
                  border: Border.all(color: _kCellLine),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.chip),
                  child: item.hasFrameThumb
                      ? ContentThumb(
                          item: item, thumbs: widget.thumbs, dense: true)
                      : KindArtwork(item: item, compact: true),
                ),
              ),
            ),
            _cell(
              flex: 3,
              child: Text(item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.body2.copyWith(color: Pal.text, fontSize: 12)),
            ),
            _cell(
              width: _kTableKindW,
              child: Text(item.kind.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.faint.copyWith(color: Pal.text3)),
            ),
            _cell(
              width: _kTableSizeW,
              child: Text(humanSize(item.size),
                  maxLines: 1,
                  style: Tx.dim.copyWith(fontSize: 11.5)),
            ),
            _cell(
              width: _kTableModW,
              child: Text(fmtDate(item.when),
                  maxLines: 1, style: Tx.dim.copyWith(fontSize: 11.5)),
            ),
            _cell(
              width: _kTableShotW,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: _metaCell(
                item: item,
                spec: shot,
                // 拍摄时间的初值不用读文件：索引里就有（EXIF 解析过的那一份）。
                initial: item.shotAt == null
                    ? ''
                    : MetaEditController.displayValue(
                        specOf(MetaField.shotAt), item.shotAt),
                display: item.shotAt == null ? '—' : fmtDateTime(item.shotAt!),
                emptyHint: '双击填入拍摄时间',
              ),
            ),
            _cell(
              flex: 2,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: _metaCellFor(item, title, '双击填入标题'),
            ),
            _cell(
              flex: 2,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              last: true,
              child: _metaCellFor(item, keywords, '双击填入关键词'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cell({
    Widget? child,
    double? width,
    int flex = 0,
    EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 10),
    Alignment alignment = Alignment.centerLeft,
    bool last = false,
  }) {
    final content = Container(
      padding: padding,
      alignment: alignment,
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(right: BorderSide(color: _kCellLine)),
      ),
      child: child,
    );
    if (flex > 0) return Expanded(flex: flex, child: content);
    return SizedBox(width: width, child: content);
  }

  /// 标题 / 关键词：值得等读完文件才有，读之前不假装知道。
  Widget _metaCellFor(MediaItem item, MetaFieldSpec? spec, String emptyHint) {
    if (spec == null) return _plainCell('—');
    _wantMeta(item);
    final text = _loadedText(item, spec);
    final key = item.cacheKey;
    final failed = _meta.containsKey(key) && _meta[key] == null;
    return _metaCell(
      item: item,
      spec: spec,
      initial: text ?? '',
      display: failed ? '读不出' : (text == null ? '…' : (text.isEmpty ? '—' : text)),
      emptyHint: emptyHint,
      dim: failed,
    );
  }

  Widget _plainCell(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Tx.faint.copyWith(color: Pal.text4)),
      );

  Widget _metaCell({
    required MediaItem item,
    required MetaFieldSpec? spec,
    required String initial,
    required String display,
    required String emptyHint,
    bool dim = false,
  }) {
    final editing = _editing;
    final isEditing = editing != null &&
        editing.item.id == item.id &&
        (spec != null && editing.spec.field == spec.field);

    if (isEditing) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Focus(
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent &&
                event.logicalKey == LogicalKeyboardKey.escape) {
              _cancelEdit();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: Pal.bg2,
              borderRadius: BorderRadius.circular(Radii.chip),
              border: Border.all(
                  color: editing.saving ? Pal.line : Pal.accentLine),
            ),
            child: TextField(
              controller: editing.controller,
              focusNode: editing.focus,
              autofocus: true,
              readOnly: editing.saving,
              style: Tx.body2.copyWith(color: Pal.text, fontSize: 12),
              cursorColor: Pal.accent,
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: editing.saving ? '写入中…' : emptyHint,
                hintStyle: const TextStyle(fontSize: 10, color: Pal.text4),
              ),
              onSubmitted: (_) => _commitEdit(),
              onTapOutside: (_) => _commitEdit(),
            ),
          ),
        ),
      );
    }

    final editable = spec != null;
    return MouseRegion(
      cursor: editable ? SystemMouseCursors.text : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: editable ? () => _tapCell(item, spec, initial) : null,
        child: HoverBuilder(
          builder: (context, hover) => Container(
            margin: const EdgeInsets.symmetric(vertical: 5),
            padding: const EdgeInsets.symmetric(horizontal: 5),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.chip),
              color: editable && hover ? const Color(0x0DFFFFFF) : null,
              border: Border.all(
                color: editable && hover ? const Color(0x1FFFFFFF) : Colors.transparent,
              ),
            ),
            child: Text(
              display,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Tx.faint.copyWith(
                fontSize: 11,
                color: dim || !editable ? Pal.text4 : Pal.text2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TableEdit {
  _TableEdit({
    required this.item,
    required this.spec,
    required this.controller,
    required this.focus,
  });

  final MediaItem item;
  final MetaFieldSpec spec;
  final TextEditingController controller;
  final FocusNode focus;
  bool saving = false;
}
