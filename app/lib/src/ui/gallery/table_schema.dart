// MED-IARY CONTRACT
// 职责：维护 table_schema.dart 已声明的公开接口及其现有单一职责。
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

part of '../gallery.dart';

// ─────────────────────────── 骨架尺寸（全部来自 8:319） ───────────────────────────

// 间距体系（2026-12-31 业主定）：以紧密为主、元素整体缩小、呼吸间距拉开——
// 行 44→40、表头 40→36、分组条 30→28，非文本缩略图 28→24（文本类上面有
// 行数标签，不能再小，保持 28），字号各降 0.5，格内边距 10→14。
const double _kRowH = 40;
const double _kHeadH = 36;
const double _kGroupH = 28;

/// 横向滚动位置那一行：滑块 6px + 上下各留一点。
// 2027-01-01 业主定缩小滚动区：横滚条行 36→24，滑块 6px 仍装得下。
const double _kStripH = 24;

/// 滑轨的宽度：表格右侧装竖向滚动位置线的槽，属于表格自己。
/// 命名：槽叫「滑轨」，槽里随进度移动的那条线叫「位置线」——不用「滚动杆」。
/// 原来它是一条压在外框右缘上的 24px 浮动轨道，最右一列的格子和它抢指针；
/// 后收到 12px 又太窄不好抓，2026-12-27 定 24px 与其它视图轨道一致，
/// 位置线内缩 6px 居中（线宽 12px）。
/// 2027-01-01 业主定圆角避让：表格延长一个圆角半径后依然居中
/// （左右留白各 20→14），延长宽度全部贡献给滑轨槽加宽（24→36），
/// 内容视口宽度不变；槽中轴线距外框右缘 18px、比旧位左移 6px，
/// 滑块/位置线不再贴右缘圆角。
/// 上下再各内缩一个圆角半径（[_kBarCornerInset]），触及圆角的那段
/// 判不算，滑块行程只落在外框的直段里，滚到顶/底不被圆角遮住。
// 2027-01-01 业主定缩小滚动区：滑轨槽 36→28，中轴线距外框右缘
// 14px 仍大于圆角半径 12，位置线内缩 8px 居中（线宽仍 12px）。
const double _kBarW = 28;

/// 滑轨上下内缩：等于外框圆角半径，圆角区不算轨道。
const double _kBarCornerInset = Radii.panel;

/// 表格摘要那一行已经移到 Shell 的外部 Dock。
// 序号列（2027-01-01 业主定）：十万后六位数 36px 挤不下会换行，
// 加宽到 48 并给数字左边留间距，六位数一行装下。
const double _kRowNoW = 48;
const double _kNameW = 300;

// ─────────────────────────── 单源几何（2027-01-01 业主定，一劳永逸） ───────────────────────────
//
// 点击命中层、显示层、选中框层共用这一份布局计算：间距/尺寸只改这里的
// 单一常量，三层自动跟随，禁止任何一层再写死自己的 padding/宽高副本
// （加间距后三层错位即源于此）。几何断言锁死：任一格的显示矩形、
// 命中反查、选中框矩形必须同宽高同位置（table_geom_test）。
// 显示清晰口径：几何只用逻辑像素整数落位，不靠 FittedBox/Transform
// 缩放凑尺寸，文字按原字号光栅化，不糊。
abstract final class TableGeom {
  static const double rowH = _kRowH;
  static const double headH = _kHeadH;
  static const double groupH = _kGroupH;
  static const double barW = _kBarW;
  static const double cellPad = 14; // 格内左右边距，唯一出处
  static const double editPad = 12; // 编辑态内边距
  static const double thumb = 28; // 行图同槽宽高
  static const double thumbGap = 12; // 图名间距
  static const double rowNoPad = 6; // 六位数序号左间距
  static double get frozenW => _kFrozenW;
  static double get metaW => _kMetaW;
  static int get colCount => _kCols.length;
  static double colW(int i) => _kCols[i].width;
  static double colX(int i, double hx) => i < 2 ? _kColX[i] : _kColX[i] - hx;
  /// 第 (row,col) 格在表体局部坐标的显示矩形；选中框与命中都以它为准。
  static Rect cellRect(int row, int col, double hx, double vOff) =>
      Rect.fromLTWH(colX(col, hx), row * rowH - vOff, colW(col), rowH);
  /// 选区矩形 = 首尾格矩形的并集，左缘钳冻结列之后（不覆盖锁定列）。
  static Rect selRect(int r0, int c0, int r1, int c1, double hx, double vOff) {
    final a = cellRect(r0, c0, hx, vOff);
    final b = cellRect(r1, c1, hx, vOff);
    final left = a.left < frozenW ? frozenW : a.left;
    return Rect.fromLTRB(left, a.top, b.right, b.bottom);
  }
  static int? colAt(double x, double hx) {
    if (x < 0) return null;
    for (var i = 0; i < _kCols.length; i++) {
      final l = colX(i, hx);
      if (x >= l && x < l + colW(i)) return i;
    }
    return null;
  }
  static int? rowAt(double y, double vOff, int rowCount) {
    if (rowCount == 0) return null;
    final i = ((y + vOff) / rowH).floor();
    return (i < 0 || i >= rowCount) ? null : i;
  }
}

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
Color get _cFrame => Pal.line; // 边框减淡（2026-12-29）：外框不抢内容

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
    fields: <MetaField>[
      MetaField.title,
      MetaField.audioTitle,
      MetaField.videoTitle
    ],
  ),
  _TCol(
      label: '标签',
      width: 120,
      group: _gBasic,
      fields: <MetaField>[MetaField.keywords]),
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
  _TCol(
      label: '相机',
      width: 120,
      group: _gMedia,
      fields: <MetaField>[MetaField.model]),
  _TCol(
      label: '镜头',
      width: 84,
      group: _gMedia,
      fields: <MetaField>[MetaField.lens]),
  _TCol(
      label: 'ISO',
      width: 64,
      group: _gMedia,
      fields: <MetaField>[MetaField.iso]),
  _TCol(
      label: '光圈',
      width: 72,
      group: _gMedia,
      fields: <MetaField>[MetaField.aperture]),
  _TCol(
      label: '快门',
      width: 80,
      group: _gMedia,
      fields: <MetaField>[MetaField.shutter]),
  _TCol(
      label: '焦距',
      width: 72,
      group: _gMedia,
      fields: <MetaField>[MetaField.focal]),
  _TCol(
      label: '视频编码',
      width: 92,
      group: _gMedia,
      fields: <MetaField>[MetaField.videoCodec]),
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
  _TCol(
      label: '修改时间',
      width: 150,
      group: _gAttrs,
      tint: true,
      sort: _SortCol.when),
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

final List<_TGroup> _kFrozenGroups = [
  for (final g in _kGroups)
    if (g.frozen) g
];
final List<_TGroup> _kMetaGroups = [
  for (final g in _kGroups)
    if (!g.frozen) g
];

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
