// MED-IARY CONTRACT
// 职责：表格视图：一行一个文件，一列一种信息，元数据可以直接在格子里改。
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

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

class TableView extends StatefulWidget {
  const TableView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    required this.selectionController,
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
  final TableSelectionController selectionController;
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

  /// 竖向滚动悬停/拖动广播：滚动杆形态位置线由 ScrollLineIndicator 画、
  /// 经典形态比例滑块由 SlimScrollbar 画（自适应判据 scrollBarForm，与其它视图同一套）。
  final ValueNotifier<bool> _sbHot = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _sbDrag = ValueNotifier<bool>(false);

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
  final Map<int, TextEditingController> _barCtrl =
      <int, TextEditingController>{};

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

  /// 表体可视区高度（外部 Dock 的空态算「显示第几到第几项」用）。
  double _bodyH = 0;
  bool _dockPublishQueued = false;
  int _dockContentVersion = 0;

  @override
  void initState() {
    super.initState();
    TableView.debugBeginEdit = _debugBeginEdit;
    TableView.debugSort = _debugSort;
    TableView.debugHScroll = _debugHScroll;
    TableView.debugCommitEdit = _debugCommitEdit;
    TableView.debugSelectCell = _debugSelectCell;
    widget.selectionController.attach(this, _cellDockActions);
    _h.addListener(_onHScroll);
    // 先把读取引擎叫起来：第一次读要付一次冷启动（约 450ms），别让它落在
    // 第一屏那几行上。
    unawaited(_ctl.warmUp());
  }

  @override
  void didUpdateWidget(covariant TableView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.selectionController, widget.selectionController)) {
      oldWidget.selectionController.detach(this);
      widget.selectionController.attach(this, _cellDockActions);
    }
    // 数据换了一份（换筛选 / 换页面）：下标已经指向别的文件，选区必须作废，
    // 否则「应用到 N 行」会写到用户根本没选的那几行上。
    if (!identical(oldWidget.items, widget.items) && _sel != null) {
      _dropCellSel();
    }
  }

  @override
  void dispose() {
    widget.selectionController.detach(this);
    TableView.debugBeginEdit = null;
    TableView.debugSort = null;
    TableView.debugHScroll = null;
    TableView.debugCommitEdit = null;
    TableView.debugSelectCell = null;
    _h.dispose();
    _sbHot.dispose();
    _sbDrag.dispose();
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

  /// 统一在帧后发布，避免 TableView build 期间让兄弟 Dock 同步重建。
  void _queueDockPublish() {
    if (_dockPublishQueued) return;
    _dockPublishQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _dockPublishQueued = false;
      if (!mounted) return;
      final rows = _visibleRows;
      final first = rows.isEmpty
          ? 0
          : ((_vOff.value / _kRowH).floor() + 1).clamp(1, rows.length);
      final visible = _bodyH <= 0 ? rows.length : (_bodyH / _kRowH).ceil();
      final last =
          rows.isEmpty ? 0 : math.min(rows.length, first + visible - 1);
      final s = _sel;
      widget.selectionController.publish(
        this,
        TableDockSnapshot(
          itemCount: rows.length,
          firstVisible: first,
          lastVisible: last,
          selectedRows: s?.rows ?? 0,
          selectedCols: s?.cols ?? 0,
          selectedCells: s?.cells ?? 0,
          rangeKey: s == null
              ? null
              : '${s.ar}:${s.ac}:${s.r0}:${s.c0}:${s.r1}:${s.c1}',
          contentVersion: ++_dockContentVersion,
        ),
      );
    });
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
        _queueDockPublish();
        return Padding(
          // 右缘只留 20：竖向滚动条装在外框里面（见 table_render 的 _frame），
          // 外框因此整体向右多走了 12px，不再借外层 ScrollGutter 的轨道。
          // 2027-01-01 圆角避让（业主修正口径）：表格延长一个圆角
          // 半径后依然居中——左右留白各让半个半径，延长宽度全部
          // 贡献给滑轨槽加宽（见 _kBarW），内容视口宽度不变。
          padding: const EdgeInsets.fromLTRB(Insets.xl - Radii.panel / 2, 0,
              Insets.xl - Radii.panel / 2, Insets.xl),
          child: LayoutBuilder(
            builder: (context, lc) {
              // 表格整个居中（2027-01-01 业主定）：列总宽装得下时
              // 外框按内容宽收、整表在可用区居中，不贴左拉满留空；
              // 装不下才占满可用宽横滚。
              final contentW = _kFrozenW + _kMetaW + _kBarW;
              final frameW = lc.maxWidth < contentW ? lc.maxWidth : contentW;
              final viewport =
                  (frameW - _kBarW - _kFrozenW).clamp(0.0, double.infinity);
              return Center(
                child: SizedBox(
                  width: frameW,
                  child: _frame(rows, viewport, _hOffset(viewport)),
                ),
              );
            },
          ),
        );
      },
    );
  }
}
