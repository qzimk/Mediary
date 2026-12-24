/// 表格视图：一行一个文件，一列一种信息，元数据可以直接在格子里改。
///
/// 骨架照 Figma「Mediary · 文件表格」8:319（表头 40 / 分组条 30 / 行 44 /
/// 外框 1px 圆角 12），**表内没有任何分隔线**：层次只靠四档底色
/// （分组条 / 表头 / 选中行号与选中列头 / 表体），不靠格线。
///
/// 两条硬规则，是这一版重做的原因：
/// * **列宽由列定义**：宽度写在 [_kCols] 里，表头、分组条、每一行读同一份，
///   格子固定宽、内容超长省略。上一版让容器按内容自适应，同一列在不同行里
///   能差出 40px（色彩空间列：表头 69 / 第 1 行 79 / 第 7 行 32），那就不是表格。
/// * **分组条宽度 = 该组列宽合计**：不再手抄一个数字，省得改列宽时忘一处。
///
/// 两套选择语义并存、不混：
/// * **勾选行**（行号格里的方框 / 表头的全选框）＝ 选中整个文件，进 [Library.selected]；
/// * **框选**（拖拽）＝ 选中单元格，只活在这张表里，驱动批量修改栏。
part of '../gallery.dart';

// ─────────────────────────── 骨架尺寸（全部来自 8:319） ───────────────────────────

const double _kRowH = 44;
const double _kHeadH = 40;
const double _kGroupH = 30;
/// 横向滚动位置那一行：滑块 6px + 上下各留一点。
const double _kStripH = 36;
/// 表格摘要那一行。
const double _kFootH = 44;
const double _kRowNoW = 36;
const double _kNameW = 300;

// ─────────────────────────── 四档底色 ───────────────────────────
//
// 稿子里是 #111113 / #141417 / #18181B / #232328 四级。主题只有 surface1–4
// 四档（#111111 / #181818 / #212121 / #272727），没有 1.5 那一档，所以按
// **明度高低**一一落位：分组条比表体亮一档、表头再亮一档、选区覆盖到的行号
// 与列头最亮。四档仍是四档，层次方向与稿子一致。
// 【缺口】稿子分组条那一级（#141417，介于 surface1 与 surface2 之间）主题里
// 没有对应标记，这里没有自造色值，落在 surface2 上。
Color get _cBody => Pal.bg1;
Color get _cGroupBar => Pal.bg2;
Color get _cHead => Pal.bg3;
Color get _cPick => Pal.bg4;
/// 只读格的底：比表体更沉一档，读作「这是背景板，不是输入位」。
Color get _cReadonly => Pal.bg;
/// 表框：稿子 1px #2B2B30，落在标记 `lineStrong` 上。
Color get _cFrame => Pal.lineStrong;

// ─────────────────────────── 列定义（唯一真源） ───────────────────────────

enum _ColKind { rowNo, name, meta }

class _TCol {
  const _TCol({
    required this.label,
    required this.width,
    required this.group,
    this.kind = _ColKind.meta,
    this.fields = const <MetaField>[],
    this.tint = false,
    this.sort,
    this.right = false,
  });

  final String label;
  final double width;
  final String group;
  final _ColKind kind;

  /// 这一列读哪个字段。同一列在不同容器里指向不同字段（标题：图片 XMP、
  /// 音频 ID3、视频 ItemList），按顺序取第一个这个格式支持的。
  final List<MetaField> fields;

  /// 只读底 + 表头弱字。表达的是「这一格永远不会有编辑态」——它与分组是
  /// 两个独立的轴：「格式」落在媒体元数据组里，但它是解码器验出来的真实
  /// 格式，只读。
  final bool tint;
  final _SortCol? sort;

  /// 数值列右对齐（体积）。
  final bool right;

  bool get frozen => kind != _ColKind.meta;
}

const String _gFile = '文件';
const String _gBasic = '基本信息';
const String _gMedia = '媒体元数据';
const String _gAttrs = '文件属性 · 只读';

/// 列的顺序即界面顺序；宽度一处声明，表头 / 分组条 / 每一行都读它。
const List<_TCol> _kCols = <_TCol>[
  // 冻结在左边、不参与横滚的两列
  _TCol(label: '', width: _kRowNoW, group: _gFile, kind: _ColKind.rowNo),
  _TCol(
    label: '文件名',
    width: _kNameW,
    group: _gFile,
    kind: _ColKind.name,
    sort: _SortCol.name,
  ),

  // 基本信息：能改的那几列
  _TCol(
    label: '标题',
    width: 200,
    group: _gBasic,
    fields: <MetaField>[MetaField.title, MetaField.audioTitle, MetaField.videoTitle],
  ),
  _TCol(label: '标签', width: 120, group: _gBasic, fields: <MetaField>[MetaField.keywords]),
  _TCol(
    label: '备注',
    width: 150,
    group: _gBasic,
    fields: <MetaField>[MetaField.caption, MetaField.audioComment],
  ),

  // 媒体元数据：解码 / 索引读出来的事实，多数只读
  _TCol(label: '分辨率', width: 108, group: _gMedia),
  _TCol(label: '时长', width: 72, group: _gMedia),
  _TCol(
    label: '拍摄时间',
    width: 140,
    group: _gMedia,
    fields: <MetaField>[MetaField.shotAt],
    sort: _SortCol.shotAt,
  ),
  _TCol(label: '相机', width: 120, group: _gMedia, fields: <MetaField>[MetaField.model]),
  _TCol(label: '镜头', width: 84, group: _gMedia, fields: <MetaField>[MetaField.lens]),
  _TCol(label: 'ISO', width: 64, group: _gMedia, fields: <MetaField>[MetaField.iso]),
  _TCol(label: '光圈', width: 72, group: _gMedia, fields: <MetaField>[MetaField.aperture]),
  _TCol(label: '快门', width: 80, group: _gMedia, fields: <MetaField>[MetaField.shutter]),
  _TCol(label: '焦距', width: 72, group: _gMedia, fields: <MetaField>[MetaField.focal]),
  _TCol(label: '视频编码', width: 92, group: _gMedia, fields: <MetaField>[MetaField.videoCodec]),
  _TCol(label: '采样率', width: 84, group: _gMedia),
  _TCol(label: '声道', width: 72, group: _gMedia),
  _TCol(label: '页数', width: 64, group: _gMedia),
  // 格式 = 解码器验出来的真实格式（签名说了算，不看扩展名），只读。
  _TCol(label: '格式', width: 72, group: _gMedia, tint: true),

  // 文件属性：索引里的事实，只读
  _TCol(
    label: '大小',
    width: 90,
    group: _gAttrs,
    tint: true,
    sort: _SortCol.size,
    right: true,
  ),
  _TCol(label: '修改时间', width: 150, group: _gAttrs, tint: true, sort: _SortCol.when),
  _TCol(label: '来源', width: 120, group: _gAttrs, tint: true),
];

/// 冻结列的合计宽度：行号 + 文件名。横滚只发生在它右边。
const double _kFrozenW = _kRowNoW + _kNameW;

/// 每列左缘在全表坐标系里的偏移（第 0 列从 0 开始）。
/// 表头、分组条、每一行、选区的边框与填充柄全按这一份算，绝不各算一份。
final List<double> _kColX = () {
  final out = <double>[];
  var x = 0.0;
  for (final c in _kCols) {
    out.add(x);
    x += c.width;
  }
  return out;
}();

/// 右侧滚动区的总宽（不含冻结列）。
final double _kMetaW = _kColX.last + _kCols.last.width - _kFrozenW;

/// 分组条上的一格：宽度 = 组内列宽合计。
class _TGroup {
  const _TGroup(this.name, this.width, {required this.frozen});
  final String name;
  final double width;
  final bool frozen;
  bool get lock => name == _gAttrs;
}

/// 连续同组的列拼成一格。列定义改了，分组条自己跟着变，不会有第二个真值。
final List<_TGroup> _kGroups = () {
  final out = <_TGroup>[];
  for (final c in _kCols) {
    if (out.isNotEmpty && out.last.name == c.group) {
      final last = out.removeLast();
      out.add(_TGroup(last.name, last.width + c.width, frozen: last.frozen));
    } else {
      out.add(_TGroup(c.group, c.width, frozen: c.frozen));
    }
  }
  return out;
}();

final List<_TGroup> _kFrozenGroups = [for (final g in _kGroups) if (g.frozen) g];
final List<_TGroup> _kMetaGroups = [for (final g in _kGroups) if (!g.frozen) g];

/// 可排序的列。标题 / 标签 / 备注不参与排序：它们的值要读完文件才知道，
/// 按「还没读到」排会得到一堆空值堆在顶上的假顺序。
enum _SortCol { name, size, when, shotAt }

/// `yyyy-MM-dd HH:mm`。与 `MetaEditController.displayValue` 同一口径（横线），
/// 不在同一张表里混两种日期写法。
String _ymdHm(DateTime d) =>
    '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';

/// 一个矩形选区。归一化：`r0<=r1`、`c0<=c1`。
///
/// `ar/ac` 是起点，也就是**活动单元格**：它用更强的高亮单独标出来，键盘删除
/// 只作用于它——不然用户不知道删的是哪一格。
class _CellSel {
  _CellSel(this.ar, this.ac)
      : r0 = ar,
        r1 = ar,
        c0 = ac,
        c1 = ac;

  final int ar;
  final int ac;
  int r0, r1, c0, c1;

  void extendTo(int r, int c) {
    r0 = math.min(ar, r);
    r1 = math.max(ar, r);
    c0 = math.min(ac, c);
    c1 = math.max(ac, c);
  }

  bool has(int r, int c) => r >= r0 && r <= r1 && c >= c0 && c <= c1;
  int get rows => r1 - r0 + 1;
  int get cols => c1 - c0 + 1;
  int get cells => rows * cols;
}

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
  /// 与侧栏宽度漂移，而截图要证明的恰恰是「格子里真的能改」。
  static void Function(String fieldName)? debugBeginEdit;

  /// 取证通道：按列排序一次（等价于点一下表头）。
  static void Function(String col)? debugSort;

  /// 取证通道：把右侧元数据列横向滚到某个位移（负数 = 滚到最右）。
  static void Function(double px)? debugHScroll;

  /// 取证通道：把正在编辑的单元格改成这段文字并提交（等价于「打字 + 回车」）。
  static void Function(String text)? debugCommitEdit;

  /// 取证通道：按 `行0,列0,行1,列1` 框选一个矩形（列下标见 [_kCols]）。
  ///
  /// 拖拽是鼠标手势，坐标随窗口与 DPI 漂移；截图要证明的是「框选长什么样、
  /// 批量栏生成了哪几个输入框」，所以给一条走同一条赋值路径的通道。
  static void Function(String range)? debugSelectCell;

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

  /// 是否已经有一条泵在跑（见 [_pumpMeta] 里的说明）。
  bool _pumpRunning = false;

  /// 右侧元数据列的横向滚动。表头是唯一挂在这个控制器上的滚动体，表体每一行
  /// 按它的位移做同样的平移——表头与表体因此永远同步，不会「表头走了、格子没走」。
  final ScrollController _h = ScrollController();

  /// 表体的竖向位移。行是虚拟化的，选区边框要按它算屏幕坐标，所以单独记一份。
  final ValueNotifier<double> _vOff = ValueNotifier<double>(0);

  /// 当前悬停在哪一格：行号格换勾选框、格子底色与光标。
  int? _hoverRow;
  int? _hoverCol;

  /// 框选状态。null = 没有选中任何单元格。
  _CellSel? _sel;

  /// 正在拖：填充柄跟着手走，不固定在右下角。
  bool _dragging = false;
  int _dragRow = 0;
  int _dragCol = 0;

  /// 双击判定（与列表视图同一个：第一下当单击，不等到 300ms 之后才响应）。
  final _DoubleTap _dbl = _DoubleTap();

  /// 单元格编辑态。
  _TableEdit? _edit;

  /// 键盘焦点：Delete 清空活动单元格、Esc 收起选区。
  final FocusNode _focus = FocusNode(debugLabel: 'table');

  /// 批量修改栏的输入框：列下标 → 控制器。选区变了就重建（见 [_syncBar]）。
  final Map<int, TextEditingController> _barCtrl = <int, TextEditingController>{};

  /// 用户手动改过的列：只有这几列会真正写盘，预填的「原值」不算改动。
  final Set<int> _barDirty = <int>{};

  /// 这一列在选中的几行里是不是「多个值」。
  final Map<int, bool> _barMixed = <int, bool>{};

  /// 输入解析失败的直出原因：列下标 → 人话。
  final Map<int, String> _barError = <int, String>{};

  bool _applying = false;

  _SortCol? _sortCol;
  bool _asc = true;
  List<MediaItem>? _sorted;
  List<MediaItem>? _sortedSrc;
  _SortCol? _sortedFor;
  bool? _sortedAsc;

  /// 当前这一帧真正显示的行顺序。框选与勾选都按它算：排过序之后，眼睛看到的
  /// 第 3 行就是第 3 行，不能按原始未排序的下标算。
  List<MediaItem> _visibleRows = const <MediaItem>[];

  /// 表体可视区高度（底部摘要算「显示第几到第几项」用）。
  double _bodyH = 0;

  @override
  void initState() {
    super.initState();
    TableView.debugBeginEdit = _debugBeginEdit;
    TableView.debugSort = _debugSort;
    TableView.debugHScroll = _debugHScroll;
    TableView.debugCommitEdit = _debugCommitEdit;
    TableView.debugSelectCell = _debugSelectCell;
    _h.addListener(_onHScroll);
    // 先把读取引擎叫起来：第一次读要付一次冷启动（约 450ms），别让它落在
    // 第一屏那几行上。
    unawaited(_ctl.warmUp());
  }

  @override
  void didUpdateWidget(covariant TableView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 数据换了一份（换筛选 / 换页面）：下标已经指向别的文件，选区必须作废，
    // 否则「应用到 N 行」会写到用户根本没选的那几行上。
    if (!identical(oldWidget.items, widget.items) && _sel != null) {
      _dropCellSel();
    }
  }

  /// 横向滚动时表体要跟着横移，这一下只能靠重建：行里的平移量是 build 期读的。
  void _onHScroll() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    TableView.debugBeginEdit = null;
    TableView.debugSort = null;
    TableView.debugHScroll = null;
    TableView.debugCommitEdit = null;
    TableView.debugSelectCell = null;
    _h.dispose();
    _vOff.dispose();
    _focus.dispose();
    _metaTimer?.cancel();
    _queue.clear();
    for (final c in _barCtrl.values) {
      c.dispose();
    }
    _edit?.controller.dispose();
    _edit?.focus.dispose();
    super.dispose();
  }

  // ───────────────────────────── 排序 ─────────────────────────────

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
    // 行顺序变了，行下标对应的文件也变了：选区作废，不把框选平移到别的行上。
    _dropCellSel();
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

  // ─────────────────────────── 元数据读取 ───────────────────────────

  /// 把「这一行要读」排进队列。合并 220ms 内的重复请求：滚动时一帧会掠过
  /// 十几行，不合并就是十几条 exiftool 一起被拉起来。
  void _wantMeta(MediaItem item) {
    final key = item.cacheKey;
    if (_meta.containsKey(key) || _reading.contains(key) || _queued.contains(key)) {
      return;
    }
    if (specsFor(formatOfName(item.name)).isEmpty) {
      // 这个容器没有可读的字段（未知格式）：结论是确定的，记下来就行，
      // 不必为它起一次 exiftool。
      _meta[key] = null;
      return;
    }
    _queued.add(key);
    _queue.add(item);
    traceLog('METAQ ${item.name}');
    // 快速滚动时一帧换一屏，队列会一直长。只留最近的那几十行。
    while (_queue.length > 30) {
      _queued.remove(_queue.removeAt(0).cacheKey);
    }
    _metaTimer ??= Timer(
        Duration(milliseconds: _meta.isEmpty ? 60 : 220), _pumpMeta);
  }

  Future<void> _pumpMeta() async {
    _metaTimer = null;
    // 同一时刻只允许一条泵在跑，否则两条泵会并发读同一条 exiftool 管道。
    if (_pumpRunning) return;
    _pumpRunning = true;
    try {
      while (_queue.isNotEmpty && mounted) {
        final batch = <MediaItem>[];
        while (_queue.isNotEmpty && batch.length < 24) {
          final item = _queue.removeAt(0);
          _queued.remove(item.cacheKey);
          _reading.add(item.cacheKey);
          batch.add(item);
        }
        final t0 = DateTime.now();
        Map<String, Map<MetaField, Object?>?> got;
        try {
          got = await _ctl.readMany(batch);
        } on Object {
          got = {for (final i in batch) i.cacheKey: null};
        }
        for (final item in batch) {
          _reading.remove(item.cacheKey);
        }
        traceLog('METAREAD n=${batch.length} '
            'ms=${DateTime.now().difference(t0).inMilliseconds} '
            'fallback=${_ctl.lastReadFellBack ? 1 : 0} '
            'names=${batch.map((e) => e.name).join(',')}');
        if (!mounted) return;
        setState(() {
          _meta.addAll(got);
          // 读到值之后批量栏的「原值 / 多个值」才算得出来。
          _syncBar(reset: false);
        });
      }
    } finally {
      _pumpRunning = false;
    }
    if (mounted && _queue.isNotEmpty) {
      _metaTimer ??= Timer(const Duration(milliseconds: 60), _pumpMeta);
    }
  }

  // ─────────────────────────── 字段与取值 ───────────────────────────

  /// 这一列在这个格式上该读哪个字段：按声明顺序取第一个支持的。
  MetaFieldSpec? _specFor(_TCol col, MetaFormat f) {
    for (final field in col.fields) {
      final spec = specOf(field);
      if (spec.supports(f)) return spec;
    }
    return null;
  }

  /// 这一行的这一格能不能双击进编辑。返回 null 表示只读（冻结列、拍摄参数、
  /// 格式、派生列）。
  MetaFieldSpec? _editSpec(MediaItem item, _TCol col) {
    if (col.frozen) return null;
    final spec = _specFor(col, formatOfName(item.name));
    if (spec == null || !spec.writable) return null;
    return spec;
  }

  /// 一个格子要显示的字。三态跟仓库口径一致：`…` 还没读到 / `读不出` 读失败 /
  /// `—` 读到但没有值。
  String _valueOf(MediaItem item, _TCol col) {
    if (col.kind == _ColKind.rowNo) return '';
    if (col.kind == _ColKind.name) return item.name;
    final fact = _factOf(item, col.label);
    if (fact != null) return fact;
    // 元数据列：按格式取字段，再按「读没读到」分三态。
    final spec = _specFor(col, formatOfName(item.name));
    if (spec == null) return '—'; // 这个格式没有这个字段
    if (spec.field == MetaField.shotAt && item.shotAt != null) {
      return _ymdHm(item.shotAt!);
    }
    if (!_meta.containsKey(item.cacheKey)) return '…';
    final values = _meta[item.cacheKey];
    if (values == null) return '读不出';
    final v = values[spec.field];
    if (v == null) return '—';
    final s = MetaEditController.displayValue(spec, v);
    return s.isEmpty ? '—' : s;
  }

  /// 不用读文件就能给的几列（索引 / 解码结果）。null = 这一列不在这，
  /// 继续走元数据那条路。
  String? _factOf(MediaItem item, String label) {
    switch (label) {
      case '分辨率':
        final w = item.pixelWidth;
        final h = item.pixelHeight;
        if (w == null || h == null || w <= 0 || h <= 0) return '—';
        return '$w × $h';
      case '时长':
        final d = item.duration ??
            (item.audio?.durationMs == null ? null : item.audio!.durationMs! / 1000);
        if (d == null || d <= 0) return '—';
        return fmtDur(d);
      case '采样率':
        final r = item.audio?.sampleRate;
        if (r == null || r <= 0) return '—';
        return '${(r / 1000).round()} kHz';
      case '声道':
        final c = item.audio?.channels;
        if (c == null || c <= 0) return '—';
        return switch (c) {
          1 => '单声道',
          2 => '立体声',
          _ => '$c 声道',
        };
      case '页数':
        final p = item.pages;
        return p == null || p <= 0 ? '—' : '$p';
      case '格式':
        // 签名说了算：`.png` 里装 GIF 时这里显示 GIF，跟文件名无关。
        return item.formatExt.toUpperCase();
      case '大小':
        return humanSize(item.size);
      case '修改时间':
        return _ymdHm(item.modified);
      case '来源':
        final seg = item.dir.split('/').where((s) => s.isNotEmpty).toList();
        return seg.isEmpty ? '—' : seg.last;
    }
    return null;
  }

  /// 格子文字的颜色：空值 / 读不出最弱，只读列次之，正常值最亮。
  Color _toneOf(String text, _TCol col) {
    if (text == '—' || text == '…' || text == '读不出') return Pal.text4;
    return col.tint ? Pal.text3 : Pal.text;
  }

  // ─────────────────────────── 选区 ───────────────────────────

  void _dropCellSel() {
    if (_sel == null && _barCtrl.isEmpty) return;
    setState(() {
      _sel = null;
      _dragging = false;
      _clearBar();
    });
  }

  void _clearBar() {
    for (final c in _barCtrl.values) {
      c.dispose();
    }
    _barCtrl.clear();
    _barDirty.clear();
    _barMixed.clear();
    _barError.clear();
  }

  /// 选中的列下标（升序，去掉冻结列）。冻结列能选中、能被高亮，但没有输入框：
  /// 它们是文件的身份，不是可批改的字段。
  List<int> _selCols() {
    final s = _sel;
    if (s == null) return const <int>[];
    return [
      for (var c = s.c0; c <= s.c1; c++)
        if (!_kCols[c].frozen) c,
    ];
  }

  List<MediaItem> _selItems() {
    final s = _sel;
    if (s == null) return const <MediaItem>[];
    final rows = _visibleRows;
    if (rows.isEmpty) return const <MediaItem>[];
    final last = math.min(s.r1, rows.length - 1);
    if (s.r0 > last) return const <MediaItem>[];
    return [for (var r = s.r0; r <= last; r++) rows[r]];
  }

  /// 按当前选区重建 / 刷新批量栏的输入框。
  ///
  /// [reset]=true 用于选区变化（列集合可能变了）；false 用于元数据刚读回来
  /// （只把还没被用户改过的框换成算得出来的原值）。
  void _syncBar({required bool reset}) {
    final cols = _selCols().toSet();
    if (reset) {
      for (final k in _barCtrl.keys.toList()) {
        if (cols.contains(k)) {
          _barCtrl[k]!.text = '';
        } else {
          _barCtrl.remove(k)!.dispose();
          _barDirty.remove(k);
          _barError.remove(k);
        }
      }
      _barMixed.removeWhere((k, _) => !cols.contains(k));
    }
    for (final c in cols) {
      _barCtrl.putIfAbsent(c, TextEditingController.new);
      final values = [for (final i in _selItems()) _valueOf(i, _kCols[c])];
      final known = values.every((v) => v != '…' && v != '读不出' && v != '—');
      final mixed = values.toSet().length > 1;
      _barMixed[c] = mixed;
      if (_barDirty.contains(c)) continue;
      _barCtrl[c]!.text = (known && !mixed) ? values.first : '';
    }
  }

  /// 选中的这一列在 [item] 上对应哪个可写字段（同一列在不同容器里可能不同名）。
  MetaFieldSpec? _barSpec(_TCol col, MediaItem item) {
    final spec = _specFor(col, formatOfName(item.name));
    if (spec == null || !spec.writable) return null;
    return spec;
  }

  void _pressAt(Offset p, List<MediaItem> rows, double hx) {
    final r = _rowAt(p.dy, rows.length);
    final c = _colAt(p.dx, hx);
    if (r == null || c == null) return;
    // 行号格中间的勾选框自己接手势（「勾选行 = 选中整个文件」），这里不要
    // 把它当成「选中这一格」；框外那一圈仍可选中整格。
    // 让开的范围必须与 [_TriCheck] 的命中区一样大（[_TriCheck.hit]）：只让开
    // 方框本身的话，点它外圈会「勾上这一行 + 又选中这一格」，两个动作一起发生。
    if (c == 0 && (p.dx - _kRowNoW / 2).abs() <= _TriCheck.hit / 2) return;
    _focus.requestFocus();
    if (_dbl.register('$r|$c')) {
      _beginEdit(r, c, rows);
      return;
    }
    setState(() {
      _sel = _CellSel(r, c);
      _dragging = true;
      _dragRow = r;
      _dragCol = c;
    });
    _syncBar(reset: true);
  }

  void _dragAt(Offset p, List<MediaItem> rows, double hx) {
    if (!_dragging) return;
    final s = _sel;
    if (s == null) return;
    final r = _rowAt(p.dy, rows.length);
    final c = _colAt(p.dx, hx);
    if (r == null || c == null) return;
    if (r == _dragRow && c == _dragCol) return;
    setState(() {
      _dragRow = r;
      _dragCol = c;
      s.extendTo(r, c);
    });
    _syncBar(reset: true);
  }

  void _releaseAt() {
    if (!_dragging) return;
    setState(() => _dragging = false);
  }

  /// 屏幕 y（表体局部坐标）落到第几行。
  int? _rowAt(double y, int rowCount) {
    if (rowCount == 0) return null;
    final i = ((y + _vOff.value) / _kRowH).floor();
    if (i < 0 || i >= rowCount) return null;
    return i;
  }

  /// 屏幕 x 落到第几列。冻结列固定在左边，滚动区的列按横滚位移平移；
  /// 两边都换算到「全表坐标」再查 [_kColX]。
  int? _colAt(double x, double hx) {
    if (x < 0) return null;
    if (x < _kRowNoW) return 0;
    if (x < _kFrozenW) return 1;
    final abs = x + hx;
    for (var i = 2; i < _kCols.length; i++) {
      if (abs >= _kColX[i] && abs < _kColX[i] + _kCols[i].width) return i;
    }
    return null;
  }

  /// 第 i 列在当前横滚位移下的屏幕左缘（表体局部坐标）。
  double _xOf(int i, double hx) => i < 2 ? _kColX[i] : _kColX[i] - hx;

  // ─────────────────────────── 编辑 ───────────────────────────

  bool _isEditing(MediaItem item, int col) {
    final e = _edit;
    return e != null && e.col == col && e.item.id == item.id;
  }

  void _beginEdit(int row, int col, List<MediaItem> rows) {
    final item = rows[row];
    final c = _kCols[col];
    if (c.frozen) {
      // 行号与文件名是文件的身份，不可编辑；双击在这里就是「打开这个文件」。
      widget.onOpen(item);
      return;
    }
    final spec = _editSpec(item, c);
    if (spec == null) return; // 只读格：双击不进编辑态（格式、拍摄参数、派生列）
    final blocked = _ctl.blockReason(item);
    if (blocked != null) {
      // 写不进去是做不到、不是点错了：原因直出，不藏进 i 标。
      widget.lib.toast(blocked);
      return;
    }
    final initial = _editText(item, spec);
    traceLog('DBG tedit item=${item.name} field=${spec.field.name}');
    final old = _edit;
    if (old != null) {
      old.controller.dispose();
      old.focus.dispose();
    }
    final ctrl = TextEditingController(text: initial)
      ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
    setState(() {
      _edit = _TableEdit(
        col: col,
        item: item,
        spec: spec,
        controller: ctrl,
        focus: FocusNode(debugLabel: 'table-cell'),
      );
    });
  }

  String _editText(MediaItem item, MetaFieldSpec spec) {
    if (spec.field == MetaField.shotAt) {
      final v = item.shotAt;
      return v == null
          ? ''
          : MetaEditController.displayValue(specOf(MetaField.shotAt), v);
    }
    final values = _meta[item.cacheKey];
    final v = values?[spec.field];
    return v == null ? '' : MetaEditController.displayValue(spec, v);
  }

  void _cancelEdit() {
    final e = _edit;
    if (e == null) return;
    setState(() => _edit = null);
    e.controller.dispose();
    e.focus.dispose();
  }

  Future<void> _commitEdit() async {
    final e = _edit;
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
    if (_sel != null) _syncBar(reset: true);
  }

  /// 键盘删除只作用于活动单元格——这与「活动格比选区更亮」是同一件事的两半：
  /// 用户看得见是哪一格，才敢按删除。
  Future<void> _clearActiveCell() async {
    final s = _sel;
    if (s == null) return;
    final rows = _visibleRows;
    if (rows.isEmpty || s.ar >= rows.length) return;
    final item = rows[s.ar];
    final col = _kCols[s.ac];
    final spec = _editSpec(item, col);
    if (spec == null) return; // 只读格：删不掉，也不必弹一句解释
    final blocked = _ctl.blockReason(item);
    if (blocked != null) {
      widget.lib.toast(blocked);
      return;
    }
    final r = await _ctl.apply(item, {spec.field: null});
    if (!mounted) return;
    if (!r.ok) {
      widget.lib.toast(r.error ?? '写入失败');
      return;
    }
    _meta.remove(item.cacheKey);
    widget.lib.refreshSelection();
    widget.lib.notifyItemsChanged();
    widget.lib.toast(r.note ?? '已清空「${col.label}」');
    _wantMeta(item);
    if (_sel != null) _syncBar(reset: true);
  }

  String _hintFor(MetaFieldSpec spec) => switch (spec.type) {
        MetaFieldType.dateTime => '要写成 2023-08-15 14:22:00',
        MetaFieldType.integer => '要填整数',
        MetaFieldType.coordinate => '要写成 23.5N 或 112.4E',
        MetaFieldType.seconds => '要填秒数',
        MetaFieldType.multiText => '多个值用顿号或逗号分开',
        MetaFieldType.text => '这一项里有写不进去的字符',
      };

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.delete ||
        event.logicalKey == LogicalKeyboardKey.backspace) {
      unawaited(_clearActiveCell());
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _dropCellSel();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ─────────────────────────── 批量写入 ───────────────────────────

  /// 「应用到 N 行」：把用户真改过的那几列写进选中的行。
  ///
  /// 写盘只走 [MetaEditController.apply]（经 [runMetaBatch] 的父子任务包装），
  /// 页面不自己起 exiftool、不自己动文件。
  Future<void> _applyBar() async {
    if (_applying) return;
    _barError.clear();
    final dirty = _barDirty.toList()..sort();
    if (dirty.isEmpty) return;
    final items = _selItems();
    if (items.isEmpty) return;

    // 字段 → 这一批行。同一列在不同容器里对应的 tag 不同（标题：JPG 是
    // XMP:Title、MP3 是 ID3:Title），必须分成两条写命令，不能混成一条。
    final jobs = <MetaField, ({String label, Object? value, List<MediaItem> items})>{};
    final skipped = <MetaSkip>[];
    for (final c in dirty) {
      final col = _kCols[c];
      final raw = _barCtrl[c]?.text ?? '';
      final groups = <MetaField, List<MediaItem>>{};
      MetaFieldSpec? any;
      for (final item in items) {
        final spec = _barSpec(col, item);
        if (spec == null) {
          skipped.add(MetaSkip(
            id: item.id,
            name: item.name,
            reason: '「${col.label}」这个格式没有可写的字段',
          ));
          continue;
        }
        any ??= spec;
        groups.putIfAbsent(spec.field, () => <MediaItem>[]).add(item);
      }
      if (any == null) {
        _barError[c] = '「${col.label}」在选中的这些文件上写不进去';
        continue;
      }
      final value = MetaEditController.parseValue(any, raw);
      if (raw.trim().isNotEmpty && value == null) {
        _barError[c] = _hintFor(any);
        continue;
      }
      for (final g in groups.entries) {
        jobs[g.key] = (label: col.label, value: value, items: g.value);
      }
    }
    if (_barError.isNotEmpty) {
      setState(() {});
      return;
    }
    if (jobs.isEmpty) return;

    setState(() => _applying = true);
    var ok = 0;
    var failed = 0;
    for (final job in jobs.entries) {
      final out = await runMetaBatch(
        label: '写入：${job.value.label}',
        items: job.value.items,
        changes: {job.key: job.value.value},
        skipped: skipped,
        controller: _ctl,
      );
      ok += out.ok;
      failed += out.failed;
    }
    if (!mounted) return;
    for (final i in items) {
      _meta.remove(i.cacheKey);
      _wantMeta(i);
    }
    setState(() {
      _applying = false;
      _barDirty.clear();
      _syncBar(reset: true);
    });
    widget.lib.refreshSelection();
    widget.lib.notifyItemsChanged();
    if (failed > 0) {
      // 失败属 R25 的例外：原因要直出，动作是去任务面板看逐项明细。
      widget.lib.toast('写入 $ok 项 · 失败 $failed 项（逐项原因见任务面板）');
    } else {
      widget.lib.toast('已写入 $ok 项');
    }
  }

  // ─────────────────────────── 取证通道 ───────────────────────────

  void _debugSort(String col) {
    final target = switch (col) {
      'name' => _SortCol.name,
      'size' => _SortCol.size,
      'when' => _SortCol.when,
      'shotAt' => _SortCol.shotAt,
      _ => null,
    };
    if (target == null) return;
    _sortBy(target);
  }

  void _debugHScroll(double px) {
    if (!_h.hasClients) return;
    final max = _h.position.maxScrollExtent;
    _h.jumpTo(px < 0 ? max : px.clamp(0.0, max));
    traceLog('DBG thscroll px=${_h.offset.round()} max=${max.round()} '
        'metaW=${_kMetaW.round()}');
  }

  void _debugCommitEdit(String text) {
    final e = _edit;
    if (e == null) {
      traceLog('DBG tcommit skipped: not editing');
      return;
    }
    e.controller.text = text;
    _barDirty.add(e.col);
    traceLog('DBG tcommit field=${e.spec.field.name} text=$text');
    unawaited(_commitEdit());
  }

  void _debugSelectCell(String range) {
    final parts = range.split(',').map((s) => int.tryParse(s.trim())).toList();
    if (parts.length != 4 || parts.any((p) => p == null)) return;
    final rows = _visibleRows.isEmpty ? widget.items : _visibleRows;
    if (rows.isEmpty) return;
    setState(() {
      _sel = _CellSel(
        parts[0]!.clamp(0, rows.length - 1),
        parts[1]!.clamp(0, _kCols.length - 1),
      )..extendTo(
          parts[2]!.clamp(0, rows.length - 1),
          parts[3]!.clamp(0, _kCols.length - 1),
        );
      _dragging = false;
    });
    _syncBar(reset: true);
    traceLog('DBG tcell r${_sel!.r0}-${_sel!.r1} c${_sel!.c0}-${_sel!.c1}');
  }

  void _debugBeginEdit(String fieldName) {
    final src = _visibleRows.isEmpty ? widget.items : _visibleRows;
    final limit = src.length < 12 ? src.length : 12;
    final want = switch (fieldName) {
      'auto' => const <MetaField>[MetaField.shotAt, MetaField.title, MetaField.keywords],
      'shotAt' => const <MetaField>[MetaField.shotAt],
      'title' => const <MetaField>[MetaField.title],
      'keywords' => const <MetaField>[MetaField.keywords],
      _ => const <MetaField>[],
    };
    if (want.isEmpty) return;
    // 先记下第一个能改的格子，遇到带内容的就立刻用它：有值的格子比空格子更
    // 能证明「真的进了编辑态」。全都没有值时仍用第一个——以前会退到最后一行
    // （第 12 行），那一行在视口外，截图上根本看不到编辑框。
    (int, int)? first;
    for (var i = 0; i < limit; i++) {
      final item = src[i];
      for (var c = 0; c < _kCols.length; c++) {
        final col = _kCols[c];
        if (!want.any(col.fields.contains)) continue;
        final spec = _editSpec(item, col);
        if (spec == null) continue;
        if (_specFor(col, formatOfName(item.name)) == null) continue;
        first ??= (i, c);
        if (_editText(item, spec).isEmpty) continue;
        setState(() => _sel = _CellSel(i, c));
        _syncBar(reset: true);
        _beginEdit(i, c, src);
        return;
      }
    }
    final pick = first;
    if (pick == null) return;
    setState(() => _sel = _CellSel(pick.$1, pick.$2));
    _syncBar(reset: true);
    _beginEdit(pick.$1, pick.$2, src);
  }

  // ─────────────────────────── 渲染 ───────────────────────────

  /// 表头全选框的三态。行数多时每次 build 都要数一遍已选，但 Set 查表是
  /// 常数时间，2500 条约 50µs，够便宜。
  _Tri _allState(List<MediaItem> rows) {
    if (rows.isEmpty) return _Tri.off;
    var n = 0;
    for (final r in rows) {
      if (widget.lib.selected.contains(r.id)) n++;
    }
    if (n == 0) return _Tri.off;
    return n == rows.length ? _Tri.on : _Tri.mixed;
  }

  void _toggleAll(List<MediaItem> rows) {
    if (rows.isEmpty) return;
    if (_allState(rows) == _Tri.on) {
      widget.lib.clearSelection();
    } else {
      widget.lib.selectAll(rows);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: widget.lib.selectionRev,
      builder: (context, _, __) {
        final rows = _rows;
        _visibleRows = rows;
        // 行数变少了（筛掉一批）：越界的选区作废，别把「应用到 N 行」写偏。
        // 输入框要等这一帧画完再收：build 里 dispose 掉还挂在树上的控制器，
        // 下一帧就会被「用到已经销毁的对象」炸掉。
        final s = _sel;
        if (s != null && (rows.isEmpty || s.r1 >= rows.length)) {
          _sel = null;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _sel == null) _clearBar();
          });
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_sel != null && _selCols().isNotEmpty) _batchBar(),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                    Insets.xl, 0, Insets.xl + ScrollGutter.visual, Insets.xl),
                child: LayoutBuilder(
                  builder: (context, lc) {
                    final viewport =
                        (lc.maxWidth - _kFrozenW).clamp(0.0, double.infinity);
                    return _frame(rows, viewport, _hOffset(viewport));
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 横向滚动的当前位移。列没溢出时固定为 0。
  double _hOffset(double viewport) {
    if (!_h.hasClients) return 0;
    final maxHx = (_kMetaW - viewport).clamp(0.0, double.infinity);
    return _h.offset.clamp(0.0, maxHx);
  }

  /// 表的骨架：外框 → 分组条 / 表头 / 表体 / 横滚条 / 摘要。
  Widget _frame(List<MediaItem> rows, double viewport, double hx) {
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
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
              _groupBar(hx),
              _header(rows, viewport),
              Expanded(child: _body(rows, viewport, hx)),
              _scrollStrip(),
              _footStrip(rows),
            ],
          ),
        ),
      ),
    );
  }

  /// 分组条：宽度 = 组内列宽合计，跟着横滚一起平移。
  Widget _groupBar(double hx) {
    Widget cell(_TGroup g) => Container(
          width: g.width,
          height: _kGroupH,
          color: _cGroupBar,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (g.lock) ...[
                Icon(Icons.lock_outline, size: 12, color: Pal.text3),
                const SizedBox(width: Insets.inline),
              ],
              Text(
                g.name,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: Pal.text2,
                  height: 17 / 11,
                ),
              ),
            ],
          ),
        );

    return SizedBox(
      height: _kGroupH,
      child: Row(
        children: [
          for (final g in _kFrozenGroups) cell(g),
          Expanded(
            child: ClipRect(
              child: Transform.translate(
                offset: Offset(-hx, 0),
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: 0,
                  maxWidth: _kMetaW,
                  child: SizedBox(
                    width: _kMetaW,
                    child: Row(children: [for (final g in _kMetaGroups) cell(g)]),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 表头：40 高，与表体同一份列宽；可排序的列点一下改排序，箭头只出现在
  /// 当前排序列上（8×8）。
  Widget _header(List<MediaItem> rows, double viewport) {
    final sel = _sel;
    Widget cell(int i) {
      final col = _kCols[i];
      final inSel = sel != null && i >= sel.c0 && i <= sel.c1;
      final active = col.sort != null && _sortCol == col.sort;
      final color = active ? Pal.text : (col.tint ? Pal.text3 : Pal.text2);
      Widget label = Text(
        col.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: color,
          height: 18 / 12,
        ),
      );
      if (active) {
        // 排序方向只画在当前列上，8×8；其余列不出现箭头。
        label = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: label),
            const SizedBox(width: Insets.xxs),
            Icon(
              _asc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
              size: 8,
              color: Pal.text2,
            ),
          ],
        );
      }
      final first = i == 0;
      final box = Container(
        width: col.width,
        height: _kHeadH,
        color: inSel ? _cPick : _cHead,
        padding: first
            ? EdgeInsets.zero
            : EdgeInsets.symmetric(horizontal: col.kind == _ColKind.name ? 12 : 10),
        alignment: first
            ? Alignment.center
            : (col.right ? Alignment.centerRight : Alignment.centerLeft),
        child: first
            ? _TriCheck(state: _allState(rows), onTap: () => _toggleAll(rows))
            : label,
      );
      if (col.sort == null) return box;
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _sortBy(col.sort!),
          child: box,
        ),
      );
    }

    return SizedBox(
      height: _kHeadH,
      child: Row(
        children: [
          cell(0),
          cell(1),
          Expanded(
            child: viewport <= 0
                ? const SizedBox.shrink()
                // 表头这一半就是真正的滚动体：横向滚动由它驱动（滚动条也只认它），
                // 表体那半边按同一个位移平移，两边因此不会错列。
                : SizedBox(
                    width: viewport,
                    child: SingleChildScrollView(
                      controller: _h,
                      scrollDirection: Axis.horizontal,
                      // 只让滚动条和代码驱动它：在表头上横向拖动既不像文件
                      // 管理器，也会跟「点表头排序」抢手势。
                      physics: const NeverScrollableScrollPhysics(),
                      child: SizedBox(
                        width: _kMetaW,
                        child: Row(
                          children: [
                            for (var i = 2; i < _kCols.length; i++) cell(i),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 表体：虚拟化行 + 选区浮层。浮层要用指针坐标，所以整块只有一个 MouseRegion
  /// 与一个 Listener，不给每一格各挂一层手势（一屏十几个状态对象就是纯浪费）。
  Widget _body(List<MediaItem> rows, double viewport, double hx) {
    return LayoutBuilder(
      builder: (context, bc) {
        _bodyH = bc.maxHeight;
        return MouseRegion(
          cursor: _cursor(rows),
          onHover: (e) {
            final r = _rowAt(e.localPosition.dy, rows.length);
            final c = _colAt(e.localPosition.dx, hx);
            if (r == _hoverRow && c == _hoverCol) return;
            setState(() {
              _hoverRow = r;
              _hoverCol = c;
            });
          },
          onExit: (_) => setState(() {
            _hoverRow = null;
            _hoverCol = null;
          }),
          child: Listener(
            onPointerDown: (e) => _pressAt(e.localPosition, rows, hx),
            onPointerMove: (e) => _dragAt(e.localPosition, rows, hx),
            onPointerUp: (_) => _releaseAt(),
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n.metrics.axis == Axis.vertical) {
                        _vOff.value = n.metrics.pixels;
                      }
                      return false;
                    },
                    child: ListView.builder(
                      controller: widget.controller,
                      itemExtent: _kRowH,
                      itemCount: rows.length,
                      itemBuilder: (context, index) =>
                          _row(rows[index], index, viewport, hx),
                    ),
                  ),
                  // 选区边框与填充柄压在最上层：它要跨过冻结列的边界连续画。
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ValueListenableBuilder<double>(
                        valueListenable: _vOff,
                        builder: (context, off, __) =>
                            CustomPaint(painter: _selPainter(off, hx)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  MouseCursor _cursor(List<MediaItem> rows) {
    final r = _hoverRow;
    final c = _hoverCol;
    if (r == null || c == null || r >= rows.length) return SystemMouseCursors.basic;
    return _editSpec(rows[r], _kCols[c]) != null
        ? SystemMouseCursors.text
        : SystemMouseCursors.basic;
  }

  /// 选区浮层：四条边分开画（选区可能横跨冻结列与滚动列，整框会在分界处
  /// 画出一条假竖线），填充柄跟手。
  _SelPainter _selPainter(double vOff, double hx) {
    final s = _sel;
    if (s == null) return const _SelPainter();
    final x0 = _xOf(s.c0, hx);
    final x1 = _xOf(s.c1, hx) + _kCols[s.c1].width;
    final y0 = s.r0 * _kRowH - vOff;
    final y1 = (s.r1 + 1) * _kRowH - vOff;
    // 1px 内缩：2px 的边压在格子内缘，不压到隔壁那一列的第一个字。
    final rect = Rect.fromLTRB(x0, y0, x1, y1).deflate(Strokes.hairline);
    // 拖拽时填充柄贴着指针所在的那个角（反向拖也跟手）；松手后回到右下角。
    final hxEdge = _dragging ? (_dragCol == s.c1 ? rect.right : rect.left) : rect.right;
    final hyEdge = _dragging ? (_dragRow == s.r1 ? rect.bottom : rect.top) : rect.bottom;
    return _SelPainter(rect: rect, handle: Offset(hxEdge, hyEdge));
  }

  Widget _row(MediaItem item, int index, double viewport, double hx) {
    // 每一行只在这里请求一次读取：以前是每个元数据格各叫一次。
    _wantMeta(item);
    final s = _sel;
    final hoverRow = _hoverRow == index;
    final inSelRows = s != null && index >= s.r0 && index <= s.r1;
    // 活动格落在冻结列上（行号 / 文件名）时也要有自己那一圈亮边：冻结列能选中、
    // 却不能编辑，用户更要看得清「现在按 Del 作用在哪一格」。
    final activeCol = (s != null && s.ar == index) ? s.ac : -1;

    // 横滚出去的列只留占位宽度：二十多列 × 每屏十几行全建，单帧 build 会到
    // 150ms 以上（压测 S5 抓到的尖峰）。
    final visL = hx - 120;
    final visR = hx + viewport + 120;

    return SizedBox(
      height: _kRowH,
      child: Row(
        children: [
          _rowNoCell(item, index, inSelRows, hot: hoverRow, active: activeCol == 0),
          _nameCell(item, inSelRows, active: activeCol == 1),
          Expanded(
            child: viewport <= 0
                ? const SizedBox.shrink()
                : ClipRect(
                    child: Transform.translate(
                      offset: Offset(-hx, 0),
                      child: OverflowBox(
                        alignment: Alignment.centerLeft,
                        minWidth: 0,
                        maxWidth: _kMetaW,
                        child: SizedBox(
                          width: _kMetaW,
                          child: Row(
                            children: [
                              for (var i = 2; i < _kCols.length; i++)
                                (_kColX[i] + _kCols[i].width < visL || _kColX[i] > visR)
                                    ? SizedBox(width: _kCols[i].width, height: _kRowH)
                                    : _dataCell(item, index, i, hoverRow),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 行号格：平时是序号，悬停或已勾选时换成勾选框——「勾选行 = 选中整个文件」。
  Widget _rowNoCell(
    MediaItem item,
    int index,
    bool inSel, {
    required bool hot,
    bool active = false,
  }) {
    final checked = widget.lib.selected.contains(item.id);
    final showCheck = hot || checked;
    return Container(
      width: _kRowNoW,
      height: _kRowH,
      decoration: BoxDecoration(
        color: active ? Pal.veilStrong : (inSel ? _cPick : _cBody),
        border: active ? Border.all(color: Pal.accentLine) : null,
      ),
      alignment: Alignment.center,
      child: showCheck
          ? _TriCheck(
              state: checked ? _Tri.on : _Tri.off,
              onTap: () {
                traceLog('DBG tcheck id=${item.id} sel=${widget.lib.selected.length}');
                widget.lib.select(item, list: _visibleRows, toggle: true);
              },
            )
          : Text(
              '${index + 1}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                height: 17 / 11,
                color: inSel ? Pal.text : Pal.text3,
              ),
            ),
    );
  }

  Widget _nameCell(MediaItem item, bool inSel, {bool active = false}) {
    return Container(
      width: _kNameW,
      height: _kRowH,
      decoration: BoxDecoration(
        color: active
            ? Pal.veilStrong
            : (inSel ? Pal.veilSoft : Colors.transparent),
        border: active ? Border.all(color: Pal.accentLine) : null,
      ),
      padding: const EdgeInsets.only(left: 12, right: 10),
      child: Row(
        children: [
          // 28×28 的小方：图片给缩略图，其余给类型图标垫一块托板——深色的图
          // 直接贴在深色行底上，会读成「这一列是空的」。
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: Pal.bg3,
              borderRadius: BorderRadius.circular(Radii.chip),
            ),
            clipBehavior: Clip.antiAlias,
            child: item.hasFrameThumb
                ? ContentThumb(item: item, thumbs: widget.thumbs, dense: true)
                : Icon(item.kind.icon, size: 15, color: Pal.text3),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 20 / 13,
                color: Pal.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 一个元数据格子。四种底：只读底 / 选区底 / 活动格（更亮 + 1px 亮边）/
  /// 悬停底；正在编辑的那一格换成撑满格子的输入框。
  Widget _dataCell(MediaItem item, int index, int colIdx, bool hoverRow) {
    final col = _kCols[colIdx];
    final s = _sel;
    final inSel = s != null && s.has(index, colIdx);
    final active = s != null && s.ar == index && s.ac == colIdx;
    final hover = hoverRow && _hoverCol == colIdx;
    final editing = _isEditing(item, colIdx);

    var bg = col.tint ? _cReadonly : Colors.transparent;
    if (inSel) bg = active ? Pal.veilStrong : Pal.veilSoft;
    if (hover && !inSel && !editing) bg = Pal.veilFaint;

    if (editing) {
      final e = _edit!;
      return Container(
        width: col.width,
        height: _kRowH,
        decoration: BoxDecoration(
          color: Pal.bg2,
          border: Border.all(color: e.saving ? Pal.line : Pal.accentLine),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.centerLeft,
        child: Focus(
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent &&
                event.logicalKey == LogicalKeyboardKey.escape) {
              _cancelEdit();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: TextField(
            controller: e.controller,
            focusNode: e.focus,
            autofocus: true,
            readOnly: e.saving,
            style: TextStyle(fontSize: 12, height: 18 / 12, color: Pal.text),
            cursorColor: Pal.accent,
            textAlignVertical: TextAlignVertical.center,
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              hintText: e.saving ? '写入中…' : null,
              hintStyle: TextStyle(fontSize: 11, color: Pal.text4),
            ),
            onSubmitted: (_) => _commitEdit(),
            onTapOutside: (_) => _commitEdit(),
          ),
        ),
      );
    }

    final text = _valueOf(item, col);
    return Container(
      width: col.width,
      height: _kRowH,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: col.right ? Alignment.centerRight : Alignment.centerLeft,
      decoration: BoxDecoration(
        color: bg,
        // 活动格单独一圈 1px 亮边：选区是「一块」，活动格是「这一格」，
        // 键盘删除只作用在它上面。
        border: active ? Border.all(color: Pal.accentLine) : null,
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: col.right ? TextAlign.right : TextAlign.left,
        style: TextStyle(
          fontSize: 12,
          height: 18 / 12,
          color: _toneOf(text, col),
        ),
      ),
    );
  }

  /// 横滚条那一行：滑块 + 列数。滑块单独挂 [_h]，表头是它的滚动体。
  Widget _scrollStrip() {
    return SizedBox(
      height: _kStripH,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Insets.lg),
        child: Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 6,
                child: SlimScrollbar(controller: _h, axis: Axis.horizontal),
              ),
            ),
            const SizedBox(width: Insets.md),
            Text(
              '共 ${_kCols.length} 列',
              style: TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text3),
            ),
          ],
        ),
      ),
    );
  }

  /// 表格摘要：可视范围 + 选区口径。两处都是真实数字。
  Widget _footStrip(List<MediaItem> rows) {
    final s = _sel;
    return SizedBox(
      height: _kFootH,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Insets.lg),
        child: Row(
          children: [
            ValueListenableBuilder<double>(
              valueListenable: _vOff,
              builder: (context, off, __) {
                if (rows.isEmpty) {
                  return Text(
                    '共 0 项',
                    style: TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text2),
                  );
                }
                final first = (off / _kRowH).floor() + 1;
                final visible = _bodyH <= 0 ? rows.length : (_bodyH / _kRowH).ceil();
                final last = math.min(rows.length, first + visible - 1);
                return Text(
                  '显示 $first–$last 项，共 ${rows.length} 项',
                  style: TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text2),
                );
              },
            ),
            const Spacer(),
            if (s != null)
              Text(
                '已选 ${s.rows} 行 · ${s.cols} 列 · ${s.cells} 个单元格',
                style: TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text3),
              ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────── 批量修改栏 ───────────────────────────

  Widget _batchBar() {
    final s = _sel!;
    final items = _selItems();
    final cols = _selCols();
    final n = items.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          Insets.xl, 0, Insets.xl + ScrollGutter.visual, Insets.sm),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, Insets.sm, Insets.sm, Insets.sm),
        decoration: BoxDecoration(
          color: _cBody,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Pal.outline),
        ),
        child: Row(
          children: [
            Icon(Icons.select_all, size: 14, color: Pal.text2),
            const SizedBox(width: Insets.sm),
            Text(
              '已选 $n 行 × ${s.cols} 列',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                height: 18 / 12,
                color: Pal.text,
              ),
            ),
            const SizedBox(width: Insets.sm),
            Text(
              '${s.cells} 个单元格',
              style: TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text3),
            ),
            const SizedBox(width: 14),
            Container(width: 1, height: 20, color: Pal.outline),
            const SizedBox(width: 14),
            Flexible(
              flex: 3,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final c in cols) ...[
                      Text(
                        _kCols[c].label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          height: 18 / 12,
                          color: Pal.text2,
                        ),
                      ),
                      const SizedBox(width: Insets.sm),
                      _BarField(
                        key: ValueKey<int>(c),
                        controller: _barCtrl[c]!,
                        hint: _barMixed[c] == true ? '多个值' : '',
                        enabled: _barEnabled(c, items),
                        error: _barError[c],
                        onChanged: (_) => setState(() {
                          _barDirty.add(c);
                          _barError.remove(c);
                        }),
                      ),
                      const SizedBox(width: 14),
                    ],
                  ],
                ),
              ),
            ),
            Flexible(
              flex: 2,
              child: Text(
                '修改会写入选中的 $n 行 · Delete 清空单元格',
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text3),
              ),
            ),
            const SizedBox(width: 14),
            _BarButton(label: '取消', onTap: _dropCellSel),
            const SizedBox(width: Insets.sm),
            _BarButton(
              label: '应用到 $n 行',
              primary: true,
              onTap: (_applying || _barDirty.isEmpty) ? null : _applyBar,
            ),
          ],
        ),
      ),
    );
  }

  /// 这一列在选中的这些行上能不能写：每一行都要有一个可写字段。
  /// 只读列（格式、拍摄参数、索引事实）在批量栏里就是禁用输入框。
  bool _barEnabled(int colIdx, List<MediaItem> items) {
    if (items.isEmpty) return false;
    final col = _kCols[colIdx];
    for (final i in items) {
      if (_barSpec(col, i) == null) return false;
    }
    return true;
  }
}

/// 勾选框的三态。稿子里表头是一个空框，这里必须能表达「半选」——否则全选框
/// 只能表示「一个都没选」。
enum _Tri { on, off, mixed }

/// 14×14 的方框，命中区 28：用户是瞄着「左边那一列」点的，框外一圈也得算中。
class _TriCheck extends StatelessWidget {
  const _TriCheck({required this.state, required this.onTap});

  final _Tri state;
  final VoidCallback onTap;

  /// 命中方块的边长，方框永远居中在这块里。
  static const double hit = 28;

  @override
  Widget build(BuildContext context) {
    final on = state == _Tri.on;
    final mixed = state == _Tri.mixed;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: hit,
          height: hit,
          child: Center(
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                color: on || mixed ? Pal.accent : Colors.transparent,
                borderRadius: BorderRadius.circular(Radii.dot),
                border: Border.all(
                  color: on || mixed ? Pal.accent : Pal.outline,
                  width: Strokes.hairline,
                ),
              ),
              child: on
                  ? CustomPaint(painter: _CheckMarkPainter(Pal.onAccent))
                  : mixed
                      ? Center(
                          child: Container(width: 7, height: 1.5, color: Pal.onAccent),
                        )
                      : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// 批量栏里的一个输入框：30 高、168 宽、聚焦时描边提亮（照稿子）。
class _BarField extends StatefulWidget {
  const _BarField({
    super.key,
    required this.controller,
    required this.hint,
    required this.enabled,
    required this.onChanged,
    this.error,
  });

  /// 一行字的高度：字号 12 × 行高 1.5。输入框里的文字只占这一行，30 里剩下的
  /// 由外层均分——不是靠 padding 顶出来的。
  static const double lineHeight = 18;

  /// 输入层相对普通文字的整体位移。
  ///
  /// `RenderEditable` 把单行文字画在行盒底部：同一份 style、同一个 18 高的行盒，
  /// 它的墨迹比普通 `Text` 低 4px（截图逐像素量到的：普通文字 142–152，输入框
  /// 146–156）。把输入层整体上移同样的量，文字 / 光标 / 选区一起移，视觉上就和
  /// 这一行的普通文字共基线；不是单独去挪某段文字。
  static const double glyphShift = -4;

  final TextEditingController controller;
  final String hint;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final String? error;

  @override
  State<_BarField> createState() => _BarFieldState();
}

class _BarFieldState extends State<_BarField> {
  final FocusNode _node = FocusNode(debugLabel: 'bar-field');
  bool _focus = false;

  @override
  void initState() {
    super.initState();
    _node.addListener(() {
      if (_node.hasFocus != _focus) setState(() => _focus = _node.hasFocus);
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final border = widget.error != null
        ? Pal.danger
        : (_focus && widget.enabled ? Pal.text3 : Pal.outline);
    final hintStyle =
        TextStyle(fontSize: 12, height: 18 / 12, color: Pal.text3);
    final textStyle = TextStyle(
      fontSize: 12,
      height: 18 / 12,
      color: widget.enabled ? Pal.text : Pal.text3,
    );
    final showHint = widget.hint.isNotEmpty && widget.controller.text.isEmpty;
    return SizedBox(
      width: 168,
      height: 30,
      child: GestureDetector(
        // 输入层只有一行高、还上移了 4px，框底部那几像素点不到它；
        // 整框接一下 tap 拿焦点，保持「点框里任何地方都能编辑」。
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? () => _node.requestFocus() : null,
        child: Container(
        // 30 的定高、底色、描边都归这一层，里面只摆「一行字」。
        //
        // 排版不交给 InputDecorator：占位符是普通 `Text`，输入层是无边框的
        // `TextField`，两者叠在同一个行盒里。这样占位符、真正输入的字、以及
        // 同一行里的其他文字共用一条基线（decorator 把内容压在下半部，量到
        // 差 4px，见 [_BarField.glyphShift]）。
        decoration: BoxDecoration(
          color: _cBody,
          borderRadius: BorderRadius.circular(Radii.chip),
          border: Border.all(color: widget.enabled ? border : Pal.line),
        ),
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (showHint)
              IgnorePointer(
                child: Text(widget.hint, maxLines: 1, style: hintStyle),
              ),
            Transform.translate(
              offset: const Offset(0, _BarField.glyphShift),
              child: SizedBox(
                // 文字只占一行高，不跟着 30 一起被拉高。
                height: _BarField.lineHeight,
                child: TextField(
                  controller: widget.controller,
                  enabled: widget.enabled,
                  focusNode: _node,
                  style: textStyle,
                  cursorColor: Pal.accent,
                  textAlignVertical: TextAlignVertical.center,
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                  ),
                  onChanged: widget.onChanged,
                ),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

/// 批量栏上的按钮：主操作实填、次操作描边，都是 30 高。
class _BarButton extends StatefulWidget {
  const _BarButton({required this.label, this.onTap, this.primary = false});

  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  State<_BarButton> createState() => _BarButtonState();
}

class _BarButtonState extends State<_BarButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.onTap != null;
    final primary = widget.primary;
    final bg = primary
        ? (on ? (_hover ? Pal.accent2 : Pal.accent) : Pal.veilStrong)
        : Colors.transparent;
    final fg = primary
        ? (on ? Pal.onAccent : Pal.text4)
        : (on ? Pal.text2 : Pal.text4);
    return MouseRegion(
      cursor: on ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(Radii.chip),
            border: primary
                ? null
                : Border.all(color: _hover && on ? Pal.text3 : Pal.outline),
          ),
          alignment: Alignment.center,
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              height: 18 / 12,
              color: fg,
            ),
          ),
        ),
      ),
    );
  }
}

/// 选区边框 + 填充柄。四条边分别画：整框会在冻结列与滚动列的分界处留下一条
/// 假的竖线，而选区本来就该是「一块」。
class _SelPainter extends CustomPainter {
  const _SelPainter({this.rect, this.handle});

  final Rect? rect;
  final Offset? handle;

  @override
  void paint(Canvas canvas, Size size) {
    final r = rect;
    if (r == null) return;
    final stroke = Paint()
      ..color = Pal.accent2
      ..style = PaintingStyle.stroke
      ..strokeWidth = Strokes.state;
    canvas.drawLine(r.topLeft, r.topRight, stroke);
    canvas.drawLine(r.bottomLeft, r.bottomRight, stroke);
    canvas.drawLine(r.topLeft, r.bottomLeft, stroke);
    canvas.drawLine(r.topRight, r.bottomRight, stroke);
    final h = handle;
    if (h != null) {
      final box = Rect.fromCenter(center: h, width: 8, height: 8);
      canvas.drawRect(box, Paint()..color = Pal.accent2);
      canvas.drawRect(
        box.deflate(Strokes.hairline),
        Paint()
          ..color = _cBody
          ..style = PaintingStyle.stroke
          ..strokeWidth = Strokes.state,
      );
    }
  }

  @override
  bool shouldRepaint(_SelPainter old) => old.rect != rect || old.handle != handle;
}

class _TableEdit {
  _TableEdit({
    required this.col,
    required this.item,
    required this.spec,
    required this.controller,
    required this.focus,
  });

  final int col;
  final MediaItem item;
  final MetaFieldSpec spec;
  final TextEditingController controller;
  final FocusNode focus;
  bool saving = false;
}
