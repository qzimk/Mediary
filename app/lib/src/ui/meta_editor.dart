// MED-IARY CONTRACT
// 职责：信息面板里的「元数据」区：读当前值、改、写盘、撤销。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

// 信息面板里的「元数据」区：读当前值、改、写盘、撤销。
//
// 三条设计约束，都是刻意的：
//   · **不摆空白格子**。进面板先真读文件里的值（一次 exiftool 调用），读不到
//     就明说读不到，而不是给一排空输入框——空框会让人以为文件里什么都没有。
//   · **写入期间锁住这一块**。锁的来源是 `MetaEditController` 里那本按 id 记的
//     任务账，不是这个 widget 自己的 bool：同一个文件从别的入口（右键、批量页）
//     开始写时，这里的格子同样会锁上。
//   · **成功的反馈留在原地**。不弹 toast、不抢焦点。写完这行字就变成
//     「已写入 2 项 · 0.4s」，它属于这块区域，不属于全屏。

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../library.dart';
import '../meta/edit.dart';
import '../meta/segments.dart';
import '../meta/spec.dart';
import '../models.dart';
import '../theme.dart';
import 'common.dart';
import 'date_time_menu.dart';
// 只借它的标签栏宽与字（[MetaFieldView.labelWidth]）：面板里所有字段行要落在
// 同一条竖线上。加前缀是因为它的 `MetaField` 和 spec.dart 的枚举同名。
import 'meta_fields.dart' as mf;

class MetaEditorPanel extends StatefulWidget {
  const MetaEditorPanel({
    super.key,
    required this.lib,
    required this.item,
    this.controller,
    this.focusRequest,
    this.showTitle = true,
    this.groupHeader,
  });

  final Library lib;
  final MediaItem item;

  /// 默认用进程内的共享实例（锁是全局的）。单测与特殊入口可以换成自己的。
  final MetaEditController? controller;

  /// 外部「信息」动作：值每加一次，就把焦点放进第一个可写字段。
  /// 用计数而不是 bool，是因为同一个字段可能被连续请求两次。
  final ValueNotifier<int>? focusRequest;

  /// 是否自己画「元数据」这一行标题。面板里它是折叠组的一个正文块，
  /// 标题与开合交给折叠头，所以那边传 false。
  final bool showTitle;

  /// 卡片自己的头（铅笔 + 「可编辑」）。卡片底是这一整个块的身份，头必须在
  /// 卡内才读成「这一块能改」，戳在卡外就只是旁边的一行批注。
  final Widget? groupHeader;

  @override
  State<MetaEditorPanel> createState() => _MetaEditorPanelState();
}

class _MetaEditorPanelState extends State<MetaEditorPanel> {
  late final MetaEditController _ctl = widget.controller ?? MetaEditController.instance;

  late MetaFormat _fmt;
  final Map<MetaField, TextEditingController> _editors = {};
  final Map<MetaField, String> _baseline = {};

  /// 第一个可写字段的焦点：由「信息」动作请求，不是自动抢焦点。
  final FocusNode _firstField = FocusNode();
  bool _focusWanted = false;

  bool _loading = true;
  bool _unreadable = false;
  int _loadSeq = 0;

  /// 程序自己在改文本（读文件、撤销后回填）时不要当成用户输入。
  bool _quiet = false;
  String? _status;
  bool _statusBad = false;

  /// 写成了、但有一件事没确认（索引没回写）。既不能画成成功，也不该画成失败：
  /// 文件确实改了，错的只是索引这一环。
  bool _statusWarn = false;
  double? _lastMs;

  MediaItem get _item => widget.item;

  @override
  void initState() {
    super.initState();
    _fmt = formatOfName(_item.name);
    _ctl.addListener(_onController);
    widget.focusRequest?.addListener(_onFocusRequest);
    _load();
  }

  @override
  void didUpdateWidget(covariant MetaEditorPanel old) {
    super.didUpdateWidget(old);
    if (old.focusRequest != widget.focusRequest) {
      old.focusRequest?.removeListener(_onFocusRequest);
      widget.focusRequest?.addListener(_onFocusRequest);
    }
    if (old.item.id != widget.item.id) {
      // 正常情况下面板外面挂了 ValueKey(item.id)，换文件会换 State，
      // 走不到这里。留着是因为这条路径也要正确：只重读，不动编辑器实例。
      _fmt = formatOfName(_item.name);
      _status = null;
      _statusBad = false;
      _statusWarn = false;
      _lastMs = null;
      _load();
    }
  }

  @override
  void dispose() {
    widget.focusRequest?.removeListener(_onFocusRequest);
    _firstField.dispose();
    _ctl.removeListener(_onController);
    _disposeEditors();
    super.dispose();
  }

  void _onFocusRequest() {
    _focusWanted = true;
    _tryFocusFirst();
  }

  /// 字段要等元数据读完才会建出来；没建出来就等下一次 build 再试。
  void _tryFocusFirst() {
    if (!_focusWanted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focusWanted) return;
      if (_firstField.context == null) return;
      _focusWanted = false;
      _firstField.requestFocus();
    });
  }

  void _onController() {
    if (mounted) setState(() {});
  }

  void _disposeEditors() {
    for (final c in _editors.values) {
      c.dispose();
    }
    _editors.clear();
    _baseline.clear();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    final reason = _ctl.blockReason(_item);
    if (reason != null || !_fmt.writable) {
      setState(() {
        _loading = false;
        _unreadable = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _unreadable = false;
    });
    // 按住方向键连续换文件时，每一次选中都会来一次 exiftool 起进程。
    // 等一小会儿让连续选择合并成最后一次：读的是最终停下的那个文件，
    // 不是中间掠过的那十几个。
    await Future<void>.delayed(const Duration(milliseconds: 140));
    if (!mounted || seq != _loadSeq) return;
    final values = await _ctl.readCurrent(_item);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _unreadable = values == null;
      if (values == null) return;
      _quiet = true;
      for (final spec in writableSpecsFor(_fmt)) {
        final text = MetaEditController.displayValue(spec, values[spec.field]);
        final existing = _editors[spec.field];
        if (existing == null) {
          final c = TextEditingController(text: text);
          // 文本一变就重算"改了哪几项"：写入按钮的显隐靠的就是这个。
          c.addListener(_onEdit);
          _editors[spec.field] = c;
        } else if (existing.text != text) {
          // 复用实例而不是重建：TextField 一旦被换成新 controller，光标与
          // 输入法状态都会丢，撤销之后马上接着改同一格时体验是断的。
          existing.text = text;
        }
        _baseline[spec.field] = text;
      }
      _quiet = false;
    });
  }

  void _onEdit() {
    if (_quiet || !mounted) return;
    setState(() {});
  }

  List<MetaFieldSpec> get _dirty {
    final out = <MetaFieldSpec>[];
    for (final e in _editors.entries) {
      if (e.value.text.trim() != (_baseline[e.key] ?? '').trim()) {
        out.add(specOf(e.key));
      }
    }
    return out;
  }

  Future<void> _commit() async {
    // 让还在路上的「读当前值」作废：它读到的是写之前的旧内容，
    // 回来之后会把用户刚敲的格子覆盖回去。
    _loadSeq++;
    final specs = _dirty;
    if (specs.isEmpty) return;
    final changes = <MetaField, Object?>{};
    for (final spec in specs) {
      final raw = _editors[spec.field]!.text;
      final value = MetaEditController.parseValue(spec, raw);
      // 空字符串 = 清空；非空但解析不了 = 这一项写法不合法，整次不提交，
      // 而不是悄悄跳过这一项写别的（那会让人以为改了、其实没改）。
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty && value == null) {
        setState(() {
          _statusBad = true;
          _status = _parseHint(spec);
        });
        return;
      }
      changes[spec.field] = value;
    }
    final started = DateTime.now();
    final r = await _ctl.apply(_item, changes);
    if (!mounted) return;
    setState(() {
      _statusBad = !r.ok;
      _statusWarn = r.ok && r.note != null;
      if (r.ok) {
        _lastMs = DateTime.now().difference(started).inMilliseconds / 1000;
        final n = r.written.length;
        // 索引没回写时这句提示比"已写入"更重要：它解释了下一次为什么看不到变化。
        _status = r.note ??
            (n <= 1
                ? '已写入 ${r.written.isEmpty ? specs.first.label : r.written.first}'
                : '已写入 $n 项');
        for (final spec in specs) {
          _baseline[spec.field] = _editors[spec.field]!.text;
        }
      } else {
        _status = r.error ?? '写入失败';
      }
    });
    if (r.ok) {
      // 体积、修改时间、拍摄时间都变了，基本信息那几行要跟着变；
      // 时间轴的分组也要重算，否则「文件改了、时间轴不动」。
      widget.lib.refreshSelection();
      widget.lib.notifyItemsChanged();
    }
  }

  Future<void> _undo() async {
    _loadSeq++;
    final r = await _ctl.undo(_item);
    if (!mounted) return;
    setState(() {
      _statusBad = !r.ok;
      _statusWarn = r.ok && r.note != null;
      _status = r.ok
          ? (r.note ?? '已还原到修改前')
          : (r.error ?? '还原失败');
    });
    if (r.ok) {
      widget.lib.refreshSelection();
      widget.lib.notifyItemsChanged();
      await _load();
    }
  }

  String _parseHint(MetaFieldSpec spec) {
    return switch (spec.type) {
      MetaFieldType.dateTime => '「${spec.label}」要写成 2023-08-15 14:22:00 这样的时间',
      MetaFieldType.integer => '「${spec.label}」要填整数',
      MetaFieldType.coordinate => '「${spec.label}」要写成 23.5N 或 112.4E 这样带方向的坐标',
      MetaFieldType.seconds => '「${spec.label}」要填秒数',
      MetaFieldType.multiText || MetaFieldType.text => '「${spec.label}」里有写不进去的字符',
    };
  }

  @override
  Widget build(BuildContext context) {
    final reason = _ctl.blockReason(_item);
    final busy = _ctl.isBusy(_item.id);
    final specs = writableSpecsFor(_fmt);
    // 如果「信息」动作先于读取完成，字段建出来的这一帧会把焦点补上。
    _tryFocusFirst();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 标题位在折叠头里时不重复画；「写入中」改在正文顶上提示一行。
        if (widget.showTitle)
          SectionLabel(
            '元数据',
            trailing: busy
                ? Text('写入中…', style: Tx.faint.copyWith(color: Pal.accent2))
                : null,
          )
        else if (busy)
          Padding(
            padding: const EdgeInsets.only(bottom: Insets.xs),
            child: Text('写入中…', style: Tx.faint.copyWith(color: Pal.accent2)),
          ),
        if (reason != null)
          _Note(reason)
        else if (_loading)
          _Note('正在读取文件里的元数据…')
        else if (_unreadable)
          _Note('读不出这个文件的元数据（写入组件没起来，或文件被独占）。')
        else ...[
          // 可编辑元数据整组是一张卡片（设计稿：`#18181B` 圆角 8、上下 2、左右 12），
          // 行与行之间一条 1px 分隔线。只读那一组没有卡片也没有线，两者一眼分得开：
          // 有底的那块是能改的。
          Container(
            // 下边给 12：最后一行的下划线不能贴着卡底（与只读块下边同档）。
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
            decoration: BoxDecoration(
              color: Pal.bg2,
              // 设计稿这张卡的圆角是 8；tokens 里只有 6 / 7 / 12 三档，没有 8，
              // 这里直接用 8 并在报告里记一笔（不改进 tokens，那是全仓共用的）。
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.groupHeader != null) widget.groupHeader!,
                IgnorePointer(
                  ignoring: busy,
                  child: AnimatedOpacity(
                    opacity: busy ? 0.55 : 1,
                    duration: const Duration(milliseconds: 120),
                    child: Column(
                      children: [
                        for (var i = 0; i < specs.length; i++)
                          _fieldRow(
                            specs[i],
                            focus: i == 0 ? _firstField : null,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 底部原本还有一行「改动任意一项后会出现写入按钮」，清掉之后这里
          // 剩一个 8px 的空当。间距并进 [_footer]：没有按钮也没有状态时，
          // 连这 8px 一起收掉。
          _footer(busy),
        ],
      ],
    );
  }

  Widget _fieldRow(MetaFieldSpec spec, {FocusNode? focus}) {
    return Container(
      // 行高照设计稿 20:73 的「一行 36」：上下各 9，中间是 12 号字的 18 行盒。
      // 时间行日历按钮布局占位压到 18（见下），整行仍是 36。
      // 每一行（含最后一行）都带一条底部细线——稿里 20:74…20:104 每个行框都有。
      padding: const EdgeInsets.symmetric(vertical: 9),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Pal.line, width: Strokes.hairline)),
      ),
      child: Row(
        // 基线对齐：输入框内部文字基线比盒子中线低，按中线对齐标签
        // 会整体高出值一截。时间行靠收 padding 保持行高 36，不再出现
        // 「标签被提起来、行没动」。
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          // 标签栏与只读字段同一栏宽、同一套字：一张面板里的所有行
          // 都要落在同一条竖线上（见 [MetaFieldView.labelWidth]）。
          // 栏宽跟字号缩放，与只读行同一公式，字号放大时两块不脱节。
          SizedBox(
            width: mf.MetaFieldView.labelWidth *
                (MediaQuery.textScalerOf(context)
                        .scale(mf.MetaFieldView.labelFontSize) /
                    mf.MetaFieldView.labelFontSize),
            child: Text(spec.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: mf.MetaFieldView.labelStyle),
          ),
          const SizedBox(width: mf.MetaFieldView.labelGap),
          Expanded(
            child: Row(
              // 内层基线对齐：这一版文字与标签同线（实机验证过）。
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: _FieldBox(
                    controller: _editors[spec.field]!,
                    focusNode: focus,
                    hint: spec.hint ?? '未设置',
                    multi: spec.type == MetaFieldType.multiText,
                    // 回车即提交：改一项按一次回车，是这批字段最短的一条路径。
                    onSubmitted: (_) => _commit(),
                  ),
                ),
                if (spec.type == MetaFieldType.dateTime) ...[
                  const SizedBox(width: Insets.sm),
                  // 基线 Row 里按钮会被顶到行顶；视觉下移 3 让图标中心
                  // 对齐文字字形中心（基线排版下字形坐在行盒偏下处，
                  // 按行几何居中会显得图标偏上；下移 4 又偏下，实机定 3）。
                  // 不动布局，经验见 docs/设计系统.md 信息栏对齐条。
                  Transform.translate(
                    offset: const Offset(0, 3),
                    child: DateTimePickButton(
                        controller: _editors[spec.field]!,
                        title: '选择${spec.label}',
                        size: 18,
                        iconSize: 18,
                        onPicked: () => setState(() {})),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _footer(bool busy) {
    final dirty = _dirty.length;
    final canUndo = _ctl.canUndo(_item.id);
    final children = <Widget>[];
    if (dirty > 0) {
      children.add(_Pill(
        icon: Icons.check,
        label: dirty == 1 ? '写入文件' : '写入 $dirty 项',
        accent: true,
        onTap: busy ? null : _commit,
      ));
    }
    if (canUndo) {
      if (children.isNotEmpty) children.add(const SizedBox(width: 6));
      children.add(_Pill(
        icon: Icons.undo,
        label: '撤销上次修改',
        accent: false,
        onTap: busy ? null : _undo,
      ));
    }
    // 没有按钮、也没有写入结果时，这一块整体不存在（原来它是恒定渲染的
    // 空 Column，下面还压着 8px 间距，面板底部因此多出一条空白）。
    if (children.isEmpty && _status == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: Insets.sm),
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (children.isNotEmpty)
          Wrap(spacing: 6, runSpacing: 6, children: children),
        if (_status != null)
          Padding(
            padding: const EdgeInsets.only(top: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _statusBad
                      ? Icons.error_outline
                      : (_statusWarn ? Icons.info_outline : Icons.check_circle_outline),
                  size: 11,
                  color: _statusBad
                      ? Pal.danger
                      : (_statusWarn ? Pal.warn : Pal.accent2),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    _status! +
                      (_statusBad || _statusWarn || _lastMs == null
                          ? ''
                          : ' · ${_lastMs!.toStringAsFixed(2)}s'),
                    style: Tx.faint.copyWith(
                      color: _statusBad
                          ? Pal.danger
                          : (_statusWarn ? Pal.warn : Pal.text3),
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
      ),
    );
  }
}

/// 一个可编辑的值：**就是一行字**。
///
/// 设计稿 20:73 的「可编辑元数据」里，值是纯文字（12 / 400，`#F4F4F5`），
/// 行框之间只有一条 1px 细线——没有输入框。所以这里不画底色、不画圆角、
/// 不画描边、不加内边距：进入编辑后能看见的只有光标和选区，行的几何不跳。
///
/// TextField 仍然常挂（不是点一下才换成输入框）：键盘焦点、输入法、选区
/// 这些行为都靠它，且 `meta_editor_widget_test` 直接对 TextField 调 enterText。
class _FieldBox extends StatelessWidget {
  const _FieldBox({
    required this.controller,
    required this.hint,
    required this.multi,
    required this.onSubmitted,
    this.focusNode,
  });

  final TextEditingController controller;
  final String hint;
  final bool multi;
  final ValueChanged<String> onSubmitted;

  /// 第一个字段用外部节点，好让「信息」动作把焦点放进来。
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      // 可编辑字段的值在设计稿里是 12 / 400 `#F4F4F5`（= `Pal.text`），
      // 比只读那一组（`Pal.text2`）亮一级：能改的那一栏是面板里最该被读到的。
      style: Tx.body2.copyWith(color: Pal.text),
      cursorColor: Pal.accent,
      textAlignVertical: TextAlignVertical.center,
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.zero,
        hintText: hint,
        // 提示字必须和值同一套字体/行高：裸 TextStyle 走系统字体，
        // 基线比标签低一截，整列看起来就没对齐。
        hintStyle: Tx.body2.copyWith(color: Pal.text4),
      ),
      onSubmitted: onSubmitted,
    );
  }
}

/// 小按钮。和 `_Action` 同一套尺寸，但它是「提交」而不是「入口」，所以
/// 强调态用实心 accent 底，次要态用描边——一眼能分出哪个是主操作。
class _Pill extends StatefulWidget {
  const _Pill({required this.icon, required this.label, required this.accent, this.onTap});
  final IconData icon;
  final String label;
  final bool accent;
  final VoidCallback? onTap;

  @override
  State<_Pill> createState() => _PillState();
}

class _PillState extends State<_Pill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent;
    return MouseRegion(
      cursor: widget.onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          height: textBoxHeight(context,
              designHeight: 26, fontSize: 10, lineHeight: 1.4),
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: accent
                ? (_hover ? Pal.accent2 : Pal.accent)
                : (_hover ? Pal.veilStrong : Pal.veil),
            borderRadius: BorderRadius.circular(Radii.control),
            border: accent ? null : Border.all(color: Pal.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 12, color: accent ? Pal.onAccent : Pal.text3),
              const SizedBox(width: 5),
              Text(
                widget.label,
                style: Tx.faint.copyWith(
                  color: accent ? Pal.onAccent : Pal.text2,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    // 设计稿里没有「读取中 / 读不出 / 不能写」这三种态，所以也没有对应的卡片。
    // 这里只留一行字：不加底色、描边、圆角，免得出现一块稿里找不到的底。
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Text(text, style: Tx.faint.copyWith(color: Pal.text3, height: 1.55)),
    );
  }
}
