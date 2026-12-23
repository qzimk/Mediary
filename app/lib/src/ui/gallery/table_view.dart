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
const double _kTableNameW = 240;
const double _kTableKindW = 78;
const double _kTableSizeW = 84;
const double _kTableModW = 102;

/// 一列元数据：列宽、表头文字、读哪个字段，全部写在声明里。
///
/// 表头与表体必须用同一份声明，不然每加一列就要在两处各改一次宽度，漏一处
/// 就是表头和格子错列——这次一次铺开二十多列，手抄两遍一定会错。
class _MetaColumn {
  const _MetaColumn({
    required this.width,
    required this.label,
    required this.fields,
    this.editable = false,
    this.sort,
    this.info,
  });

  final double width;
  final String label;

  /// 同一列在不同容器里指向不同字段：图片的标题是 XMP Title，音频是 ID3
  /// Title，视频是 ItemList Title。按顺序取第一个这个格式支持的。
  final List<MetaField> fields;

  /// 这一列允许双击进编辑。字段本身只读（拍摄参数、视频字段）时仍然不可改。
  final bool editable;
  final _SortCol? sort;

  /// 表头里的 ℹ：说明这个值是从文件里哪个 tag 读的。null 表示不必解释。
  final String? info;
}

/// 元数据列的顺序即界面顺序，跟 [metaSpecs] 的先后一致。
const List<_MetaColumn> _kMetaColumns = [
  _MetaColumn(
    width: 134,
    label: '拍摄时间',
    fields: [MetaField.shotAt],
    editable: true,
    sort: _SortCol.shotAt,
    info: '优先用文件里的 EXIF 拍摄时间，没有才退到索引里的时间。',
  ),
  _MetaColumn(
    width: 200,
    label: '标题',
    fields: [MetaField.title, MetaField.audioTitle, MetaField.videoTitle],
    editable: true,
    info: '图片读 XMP:Title，音频读 ID3/ItemList:Title，视频读 ItemList:Title。',
  ),
  _MetaColumn(
    width: 200,
    label: '关键词',
    fields: [MetaField.keywords],
    editable: true,
    info: 'XMP:Subject。写入时与文件里已有的关键词取并集，不覆盖。',
  ),
  _MetaColumn(width: 110, label: '相机厂商', fields: [MetaField.make]),
  _MetaColumn(width: 110, label: '相机型号', fields: [MetaField.model]),
  _MetaColumn(width: 120, label: '镜头', fields: [MetaField.lens]),
  _MetaColumn(
    width: 72,
    label: 'ISO',
    fields: [MetaField.iso],
    info: 'EXIF:ISO，相机记录的感光度。',
  ),
  _MetaColumn(
    width: 78,
    label: '光圈',
    fields: [MetaField.aperture],
    info: 'EXIF:FNumber，镜头的 F 值。',
  ),
  _MetaColumn(
    width: 88,
    label: '快门',
    fields: [MetaField.shutter],
    info: 'EXIF:ExposureTime，曝光时间，形如 1/250。',
  ),
  _MetaColumn(
    width: 78,
    label: '焦距',
    fields: [MetaField.focal],
    info: 'EXIF:FocalLength，单位毫米。',
  ),
  _MetaColumn(
    width: 68,
    label: '方向',
    fields: [MetaField.orientation],
    info: 'EXIF:Orientation，1=正常 6=顺时针90° 8=逆时针90°。',
  ),
  _MetaColumn(width: 96, label: '纬度', fields: [MetaField.gpsLat]),
  _MetaColumn(width: 96, label: '经度', fields: [MetaField.gpsLon]),
  _MetaColumn(width: 76, label: '海拔', fields: [MetaField.gpsAlt]),
  _MetaColumn(width: 200, label: '说明', fields: [MetaField.caption]),
  _MetaColumn(width: 110, label: '作者', fields: [MetaField.creator]),
  _MetaColumn(width: 120, label: '版权', fields: [MetaField.copyright]),
  _MetaColumn(
    width: 68,
    label: '评级',
    fields: [MetaField.rating],
    info: 'XMP:Rating，0–5 星，与 Eagle 同一口径。',
  ),
  _MetaColumn(width: 110, label: '艺人', fields: [MetaField.audioArtist]),
  _MetaColumn(width: 120, label: '专辑', fields: [MetaField.audioAlbum]),
  _MetaColumn(width: 100, label: '专辑艺人', fields: [MetaField.audioAlbumArtist]),
  _MetaColumn(width: 70, label: '年份', fields: [MetaField.audioYear]),
  _MetaColumn(width: 68, label: '曲目', fields: [MetaField.audioTrack]),
  _MetaColumn(width: 88, label: '流派', fields: [MetaField.audioGenre]),
  _MetaColumn(width: 160, label: '备注', fields: [MetaField.audioComment]),
  _MetaColumn(
    width: 134,
    label: '创建时间',
    fields: [MetaField.videoCreated],
    info: 'QuickTime:CreateDate，视频容器自带的时间。',
  ),
  _MetaColumn(
    width: 120,
    label: '编码',
    fields: [MetaField.videoCodec],
    info: 'QuickTime:CompressorID，如 avc1（H.264）。',
  ),
  _MetaColumn(width: 78, label: '时长', fields: [MetaField.videoDuration]),
];

/// 冻结在左边、不参与横向滚动的三列：勾选 / 缩略图 / 名称。
const double _kTableFixedW = _kTableCheckW + _kTableThumbW + _kTableNameW;

/// 右边这些元数据列的总宽。横向滚动的内容宽度就是它。
final double _kTableMetaW = _kTableKindW +
    _kTableSizeW +
    _kTableModW +
    _kMetaColumns.fold<double>(0, (sum, c) => sum + c.width);

/// 每列相对元数据区左缘的偏移（含前面的类型 / 大小 / 修改时间三列）。
/// 只用来算「这一列在不在可视窗里」——31 列 × 30 行每帧全建，单帧 build 会到
/// 150ms 以上（压测 S5 抓到的尖峰），所以横向滚出去的列只留占位宽度。
final List<double> _kMetaOffsets = () {
  final out = <double>[];
  var x = _kTableKindW + _kTableSizeW + _kTableModW;
  for (final c in _kMetaColumns) {
    out.add(x);
    x += c.width;
  }
  return out;
}();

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

  /// 取证通道：把右侧元数据列横向滚到某个位移（负数 = 滚到最右）。
  ///
  /// 横向滚动条只有 10px 高、thumb 位置随窗口变，鼠标注入点不准；截图要证明
  /// 的恰恰是「窄窗口下能一路横滚到最后一列」。
  static void Function(double px)? debugHScroll;

  /// 取证通道：把正在编辑的单元格改成这段文字并提交（等价于「打字 + 回车」）。
  ///
  /// 无人值守环境里没有能聚焦到 TextField 的键盘注入（应用是 NOACTIVATE 的），
  /// 而验收要证明的正是「格子里的改动真的写进了文件」。这条命令只做那两步
  /// 按键动作，后面走的是同一条 [_commitEdit] → 控制器 → exiftool。
  static void Function(String text)? debugCommitEdit;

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

  _TableEdit? _editing;
  final _DoubleTap _dbl = _DoubleTap();

  /// 右侧元数据列的横向滚动。表头是唯一挂在这个控制器上的滚动体（一个
  /// 控制器只能挂一个位置），表体每一行按它的位移做同样的平移——表头与
  /// 表体因此永远同步，不会出现「表头走了、格子没走」的错列。
  final ScrollController _h = ScrollController();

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
    TableView.debugHScroll = _debugHScroll;
    TableView.debugCommitEdit = _debugCommitEdit;
    _h.addListener(_onHScroll);
    // 先把读取引擎叫起来：第一次读要付一次冷启动（约 450ms），别让它落在
    // 第一屏那几行上。
    unawaited(_ctl.warmUp());
  }

  /// 横向滚动时表体要跟着横移，这一下只能靠重建：行里的平移量是 build 期
  /// 读的。滚的是一次只重建可见的那二三十行，代价就是一次普通布局。
  void _onHScroll() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    TableView.debugBeginEdit = null;
    TableView.debugSort = null;
    TableView.debugHScroll = null;
    TableView.debugCommitEdit = null;
    _h.dispose();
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
    if (specsFor(formatOfName(item.name)).isEmpty) {
      // 这个容器没有可读的字段（未知格式）：结论是确定的，记下来就行，
      // 不必为它起一次 exiftool。
      _meta[key] = null;
      return;
    }
    _queued.add(key);
    _queue.add(item);
    // 这一行什么时候出现在屏幕上：和 METAREAD 的完成时间相减，就是
    // 「行出现 → 值填上」的真实耗时（取证用，MEDIARY_TRACE 关掉时零开销）。
    traceLog('METAQ ${item.name}');
    // 快速滚动时一帧换一屏，队列会一直长。只留最近的那几十行：留在前头的
    // 早就滚出视口了，读它们只是在白起 exiftool 进程。
    while (_queue.length > 30) {
      _queued.remove(_queue.removeAt(0).cacheKey);
    }
    // 首次进来先快一拍（60ms）把第一屏送出去：这一屏空着等 260ms 再开始读，
    // 用户看到的就是「读不出来」。之后的批次才用 220ms 合并快速滚动。
    _metaTimer ??= Timer(
        Duration(milliseconds: _meta.isEmpty ? 60 : 220), _pumpMeta);
  }

  Future<void> _pumpMeta() async {
    _metaTimer = null;
    // 同一时刻只允许一条泵在跑。`_metaTimer` 只表示「定时器在不在」，
    // 不表示「上一批回来了没有」：第一批还在 await 时新入队的行会再起一个
    // 定时器，于是两条泵并发读同一条 exiftool 管道——那次 20.4 秒的
    // 「整屏读不出」就是这么来的。真在跑就把收尾交给这一轮 while 的下一次循环。
    if (_pumpRunning) return;
    _pumpRunning = true;
    try {
      while (_queue.isNotEmpty && mounted) {
        // 一次读一整批：一屏 30 行逐行读 = 30 次 exiftool 起停，实测 4–8 秒；
        // 合成一条命令后是「1 次启动 + 30 次解析」。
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
        // fallback=1 表示这批不是常驻进程给的：常驻通道超时/坏掉，杀了重起
        // 之后走了一次性进程。正常批一律是 0，grep 这个字段就能捞出异常批。
        traceLog('METAREAD n=${batch.length} '
            'ms=${DateTime.now().difference(t0).inMilliseconds} '
            'fallback=${_ctl.lastReadFellBack ? 1 : 0} '
            'names=${batch.map((e) => e.name).join(',')}');
        if (!mounted) return;
        setState(() => _meta.addAll(got));
      }
    } finally {
      _pumpRunning = false;
    }
    // 收尾时队列又长了（这一轮最后一个 await 期间入队的行）：再排一拍，
    // 不然它们会一直挂在「读取中…」上等下一次滚动。
    if (mounted && _queue.isNotEmpty) {
      _metaTimer ??= Timer(const Duration(milliseconds: 60), _pumpMeta);
    }
  }

  // ---------------- 字段与列 ----------------

  /// 这一列在这个格式上该读哪个字段：按声明顺序取第一个支持的。
  /// 「标题」列因此对图片读 XMP、对音频读 ID3、对视频读 ItemList——
  /// 界面上是同一种信息，读到/写到文件里必须是各自容器认可的那个 tag。
  MetaFieldSpec? _specFor(_MetaColumn col, MetaFormat f) {
    for (final field in col.fields) {
      final spec = specOf(field);
      if (spec.supports(f)) return spec;
    }
    return null;
  }

  _MetaColumn _colOf(MetaField field) =>
      _kMetaColumns.firstWhere((c) => c.fields.first == field);

  MetaFieldSpec? _titleSpec(MetaFormat f) =>
      _specFor(_colOf(MetaField.title), f);

  MetaFieldSpec? _keywordsSpec(MetaFormat f) =>
      _specFor(_colOf(MetaField.keywords), f);

  MetaFieldSpec? _shotSpec(MetaFormat f) =>
      _specFor(_colOf(MetaField.shotAt), f);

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
    // 取证：真实双击进编辑时留一行，回归脚本据此断言「这一下真的切到编辑态」，
    // 而不是只看截图变了没变（选中行也会让截图变）。
    traceLog('DBG tedit item=${item.name} field=${spec.field.name}');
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
        MetaFieldType.seconds => '要填秒数',
        MetaFieldType.multiText => '多个值用顿号或逗号分开',
        MetaFieldType.text => '这一项里有写不进去的字符',
      };

  void _tapCell(MediaItem item, MetaFieldSpec spec, String initial) {
    final dbl = _dbl.register('${item.id}|${spec.field.name}');
    // 取证：双击的两下是否都到过格子。只看到一下说明第二次点击被平台吞了，
    // 那是输入层的事，不是双击判定的问题。
    traceLog('DBG ttap dbl=${dbl ? 1 : 0} field=${spec.field.name}');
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

  /// 取证入口：把右侧元数据列滚到指定位移，负数 = 最右。
  void _debugHScroll(double px) {
    if (!_h.hasClients) return;
    final max = _h.position.maxScrollExtent;
    _h.jumpTo(px < 0 ? max : px.clamp(0.0, max));
    traceLog('DBG thscroll px=${_h.offset.round()} max=${max.round()} '
        'metaW=${_kTableMetaW.round()}');
  }

  /// 取证入口：改写正在编辑的单元格并提交。
  void _debugCommitEdit(String text) {
    final e = _editing;
    if (e == null) {
      traceLog('DBG tcommit skipped: not editing');
      return;
    }
    e.controller.text = text;
    traceLog('DBG tcommit field=${e.spec.field.name} text=$text');
    unawaited(_commitEdit());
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
        if (spec == null || !spec.writable) continue;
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
                child: LayoutBuilder(
                  builder: (context, lc) {
                    // 左边三列冻结，右边这些元数据列在剩下的宽度里横滚。
                    final metaViewport =
                        (lc.maxWidth - _kTableFixedW).clamp(0.0, double.infinity);
                    final hx = _hOffset(metaViewport);
                    return Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(Radii.control),
                        border: Border.all(color: _kCellLine),
                      ),
                      child: Stack(
                        children: [
                          Column(
                            children: [
                              _header(metaViewport),
                              Expanded(
                                child: ListView.builder(
                                  controller: widget.controller,
                                  itemExtent: _kTableRowH,
                                  // 底部让出一点：横向滚动条压在最底，别盖住
                                  // 最后一行。
                                  padding: const EdgeInsets.only(bottom: 14),
                                  itemCount: rows.length,
                                  itemBuilder: (context, index) {
                                    final item = rows[index];
                                    final selected =
                                        widget.lib.selected.contains(item.id);
                                    return HoverBuilder(
                                      builder: (context, hover) => _row(item,
                                          selected, hover, metaViewport, hx),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                          // 横向滚动条：只在元数据列真的溢出时才画（组件自己
                          // 按 maxScrollExtent 判），右边留出竖向滚动条的净空。
                          Positioned(
                            left: _kTableFixedW,
                            right: 16,
                            bottom: 2,
                            height: 10,
                            child: SlimScrollbar(
                              controller: _h,
                              axis: Axis.horizontal,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _hint() {
    return const Padding(
      padding: EdgeInsets.fromLTRB(
          Insets.xl, Insets.xs, Insets.xl + ScrollGutter.visual, Insets.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          InfoDot(
              text:
                  '点表头排序；双击「拍摄时间 / 标题 / 关键词」就地改，回车写入、Esc 取消。'
                  '右边还有很多列，底部横条往右拖，或把鼠标停在表头 ℹ 上看这个值是从哪读的。'),
        ],
      ),
    );
  }

  Widget _header(double metaViewport) {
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
            width: _kTableNameW,
            label: '名称',
            col: _SortCol.name,
          ),
          // 表头这一半就是真正的滚动体：横向滚动由它驱动（滚动条也只认它），
          // 表体那半边按同一个位移平移，两边因此不会错列。
          SizedBox(
            width: metaViewport,
            child: SingleChildScrollView(
              controller: _h,
              scrollDirection: Axis.horizontal,
              // 只让滚动条和代码驱动它：鼠标在表头上横向拖动既不像
              // 文件管理器，也会跟点表头排序抢手势。
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: _kTableMetaW,
                child: Row(
                  children: [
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
                    for (var i = 0; i < _kMetaColumns.length; i++)
                      _headCell(
                        width: _kMetaColumns[i].width,
                        label: _kMetaColumns[i].label,
                        col: _kMetaColumns[i].sort,
                        editable: _kMetaColumns[i].editable,
                        info: _kMetaColumns[i].info,
                        last: i == _kMetaColumns.length - 1,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 横向滚动的当前位移。列没溢出时固定为 0（滚动体自己会隐藏）。
  double _hOffset(double metaViewport) {
    if (!_h.hasClients) return 0;
    final maxHx = (_kTableMetaW - metaViewport).clamp(0.0, double.infinity);
    return _h.offset.clamp(0.0, maxHx);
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
    _SortCol? col,
    Widget? child,
    bool editable = false,
    bool last = false,
    String? info,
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
            // ℹ 只占 14px、在标签右侧，不挤字段内容：点开是一句「这个值从哪读的」。
            if (info != null) InfoDot(text: info),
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
    return SizedBox(width: width, child: interactive);
  }

  Widget _row(MediaItem item, bool selected, bool hover, double metaViewport,
      double hx) {
    final fmt = formatOfName(item.name);
    // 每一行只在这里请求一次读取：以前是每个元数据格各叫一次 `_wantMeta`，
    // 28 列就是 28 次同样的查表；挪到行级既少做无用功，也保证「横向滚到
    // 右边」的时候这一行早就读过，不会卡在「读取中…」。
    _wantMeta(item);
    // 只在可视窗（左右各留 120px 预建）里建格的文字：横向滚出去的列只留
    // 占位宽度，否则 31 列 × 30 行每帧 900 多个 Text，切页单帧 build 150ms+。
    final visL = hx - 120;
    final visR = hx + metaViewport + 120;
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
              // 不留左右内边距：34 宽的格子两边各让 10 之后只剩 14，16px 的方框
              // 会被压成竖长方形。勾选框要的正方形是硬要求。
              padding: EdgeInsets.zero,
              // 整格都能点：勾选的命中区是这 34×36 的格子，不是正中那个 16px
              // 的方框。给格子自己接手势、勾选框不再吞（`_RowCheck` 的 onTap
              // 传空），否则用户瞄着「那一列」点，落在框外一圈就毫无反应。
              onTap: () {
                traceLog('DBG tcheck id=${item.id} sel=${widget.lib.selected.length}');
                widget.lib.select(item, list: _visibleRows, toggle: true);
              },
              child: _RowCheck(
                selected: selected,
                hot: hover || selected,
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
              width: _kTableNameW,
              child: Text(item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.body2.copyWith(color: Pal.text, fontSize: 12)),
            ),
            // 元数据列：跟着表头那半个滚动体的位移整体左移，超出的部分裁掉。
            // 一行一个 `SingleChildScrollView` 是不行的——几千行就是几千个
            // ScrollPosition，滚动条也不知道该跟谁；这里只有位移，没有滚动体。
            SizedBox(
              width: metaViewport,
              child: ClipRect(
                child: Transform.translate(
                  offset: Offset(-hx, 0),
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: 0,
                    maxWidth: _kTableMetaW,
                    child: SizedBox(
                      width: _kTableMetaW,
                      child: Row(
                        children: [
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
                                maxLines: 1,
                                style: Tx.dim.copyWith(fontSize: 11.5)),
                          ),
                          // 一列一个字段：列宽、该读哪个字段都来自
                          // `_kMetaColumns`，跟表头是同一份声明。
                          for (var i = 0; i < _kMetaColumns.length; i++)
                            _cell(
                              width: _kMetaColumns[i].width,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              last: i == _kMetaColumns.length - 1,
                              child: (_kMetaOffsets[i] +
                                          _kMetaColumns[i].width <
                                      visL ||
                                  _kMetaOffsets[i] > visR)
                                  ? const SizedBox.shrink()
                                  : _columnCell(item, fmt, _kMetaColumns[i]),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cell({
    Widget? child,
    double? width,
    EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 10),
    Alignment alignment = Alignment.centerLeft,
    bool last = false,
    VoidCallback? onTap,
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
    Widget body = content;
    if (onTap != null) {
      // 命中区是「一整格」。Row 的交叉轴是 center，格子里的 Container 只
      // 长到内容那么高（16px 的方框），上下各空出一截点不中；这里先把格子
      // 撑满行高，再把手势铺满整格。
      body = SizedBox(
        height: _kTableRowH,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: content,
          ),
        ),
      );
    }
    return SizedBox(width: width, child: body);
  }

  /// 一列的值。拍摄时间是特例：索引里就有 EXIF 解析过的那一份，不用等读完
  /// 文件；其余列都按「这个格式支持哪个字段」去读。
  Widget _columnCell(MediaItem item, MetaFormat fmt, _MetaColumn col) {
    final spec = _specFor(col, fmt);
    if (col.fields.first == MetaField.shotAt) {
      return _metaCell(
        item: item,
        spec: spec,
        editable: col.editable,
        initial: item.shotAt == null
            ? ''
            : MetaEditController.displayValue(
                specOf(MetaField.shotAt), item.shotAt),
        display: item.shotAt == null ? '—' : fmtDateTime(item.shotAt!),
        emptyHint: '',
      );
    }
    return _metaCellFor(item, spec, '', editable: col.editable);
  }

  /// 标题 / 关键词：值得等读完文件才有，读之前不假装知道。
  Widget _metaCellFor(MediaItem item, MetaFieldSpec? spec, String emptyHint,
      {bool editable = true}) {
    if (spec == null) return _plainCell('—');
    // 读取请求由 [_row] 统一发（一行一次），这里只负责取值。
    final text = _loadedText(item, spec);
    final key = item.cacheKey;
    final failed = _meta.containsKey(key) && _meta[key] == null;
    return _metaCell(
      item: item,
      spec: spec,
      initial: text ?? '',
      display: failed
          ? '读不出'
          : (text == null ? '读取中…' : (text.isEmpty ? '—' : text)),
      emptyHint: emptyHint,
      dim: failed,
      editable: editable,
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
    bool editable = true,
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

    // 只读字段（拍摄参数、视频那几个）也有值可看，只是不进编辑态：
    // 光标不变，双击也没反应。
    final canEdit = editable && spec != null && spec.writable;
    final color = dim ? Pal.text4 : Pal.text2;
    if (!canEdit) {
      // 只读格不挂 MouseRegion / GestureDetector / HoverBuilder 三层：
      // 一屏 28 列 × 约 30 行就是 800 多个用不上的状态对象，切到表格视图
      // 的那一帧 build 会因此多花两三百毫秒（压测 S5 抓到过 306ms 的尖峰）。
      // 文本位置与可编辑格完全一致（同样的垂直 5 / 水平 5 内边距）。
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 5),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            display,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Tx.faint.copyWith(fontSize: 11, color: color),
          ),
        ),
      );
    }
    return MouseRegion(
      cursor: SystemMouseCursors.text,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _tapCell(item, spec, initial),
        child: HoverBuilder(
          builder: (context, hover) => Container(
            margin: const EdgeInsets.symmetric(vertical: 5),
            padding: const EdgeInsets.symmetric(horizontal: 5),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.chip),
              color: hover ? const Color(0x0DFFFFFF) : null,
              border: Border.all(
                color: hover ? const Color(0x1FFFFFFF) : Colors.transparent,
              ),
            ),
            child: Text(
              display,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Tx.faint.copyWith(fontSize: 11, color: color),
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
