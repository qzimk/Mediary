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

class MetaEditorPanel extends StatefulWidget {
  const MetaEditorPanel({
    super.key,
    required this.lib,
    required this.item,
    this.controller,
  });

  final Library lib;
  final MediaItem item;

  /// 默认用进程内的共享实例（锁是全局的）。单测与特殊入口可以换成自己的。
  final MetaEditController? controller;

  @override
  State<MetaEditorPanel> createState() => _MetaEditorPanelState();
}

class _MetaEditorPanelState extends State<MetaEditorPanel> {
  late final MetaEditController _ctl = widget.controller ?? MetaEditController.instance;

  late MetaFormat _fmt;
  final Map<MetaField, TextEditingController> _editors = {};
  final Map<MetaField, String> _baseline = {};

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
    _load();
  }

  @override
  void didUpdateWidget(covariant MetaEditorPanel old) {
    super.didUpdateWidget(old);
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
    _ctl.removeListener(_onController);
    _disposeEditors();
    super.dispose();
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
      for (final spec in specsFor(_fmt)) {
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
      MetaFieldType.multiText || MetaFieldType.text => '「${spec.label}」里有写不进去的字符',
    };
  }

  @override
  Widget build(BuildContext context) {
    final reason = _ctl.blockReason(_item);
    final busy = _ctl.isBusy(_item.id);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionLabel(
          '元数据',
          trailing: busy
              ? Text('写入中…', style: Tx.faint.copyWith(color: Pal.accent2))
              : null,
        ),
        if (reason != null)
          _Note(reason)
        else if (_loading)
          _Note('正在读取文件里的元数据…')
        else if (_unreadable)
          _Note('读不出这个文件的元数据（写入组件没起来，或文件被独占）。')
        else ...[
          IgnorePointer(
            ignoring: busy,
            child: AnimatedOpacity(
              opacity: busy ? 0.55 : 1,
              duration: const Duration(milliseconds: 120),
              child: Column(
                children: [
                  for (final spec in specsFor(_fmt)) _fieldRow(spec),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          _footer(busy),
        ],
      ],
    );
  }

  Widget _fieldRow(MetaFieldSpec spec) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 74,
            child: Text(spec.label, style: Tx.faint.copyWith(color: Pal.text4)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _FieldBox(
              controller: _editors[spec.field]!,
              hint: spec.hint ?? '未设置',
              multi: spec.type == MetaFieldType.multiText,
              // 回车即提交：改一项按一次回车，是这批字段最短的一条路径。
              onSubmitted: (_) => _commit(),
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
    return Column(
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
                      ? const Color(0xFFE08585)
                      : (_statusWarn ? const Color(0xFFD9A85C) : Pal.accent2),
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
                          ? const Color(0xFFE08585)
                          : (_statusWarn ? const Color(0xFFD9A85C) : Pal.text3),
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (dirty == 0 && children.isEmpty && _status == null)
          Text('改动任意一项后会出现写入按钮', style: Tx.faint.copyWith(color: Pal.text4)),
      ],
    );
  }
}

class _FieldBox extends StatefulWidget {
  const _FieldBox({
    required this.controller,
    required this.hint,
    required this.multi,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final String hint;
  final bool multi;
  final ValueChanged<String> onSubmitted;

  @override
  State<_FieldBox> createState() => _FieldBoxState();
}

class _FieldBoxState extends State<_FieldBox> {
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 27,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Pal.bg2,
        borderRadius: BorderRadius.circular(Radii.control),
        border: Border.all(color: _focus ? Pal.accentLine : Pal.line),
      ),
      child: TextField(
        controller: widget.controller,
        style: Tx.faint.copyWith(color: Pal.text2),
        cursorColor: Pal.accent,
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: widget.hint,
          hintStyle: const TextStyle(fontSize: 10, color: Pal.text4),
        ),
        onSubmitted: widget.onSubmitted,
        onTap: () => setState(() => _focus = true),
        onTapOutside: (_) => setState(() => _focus = false),
      ),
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
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: accent
                ? (_hover ? const Color(0xFF6AAEF0) : Pal.accent)
                : (_hover ? const Color(0x14FFFFFF) : const Color(0x0AFFFFFF)),
            borderRadius: BorderRadius.circular(Radii.control),
            border: accent ? null : Border.all(color: Pal.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 12, color: accent ? const Color(0xFF0B1218) : Pal.text3),
              const SizedBox(width: 5),
              Text(
                widget.label,
                style: Tx.faint.copyWith(
                  color: accent ? const Color(0xFF0B1218) : Pal.text2,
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
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
      decoration: BoxDecoration(
        color: const Color(0x08FFFFFF),
        borderRadius: BorderRadius.circular(Radii.control),
        border: Border.all(color: Pal.line),
      ),
      child: Text(text, style: Tx.faint.copyWith(color: Pal.text3, height: 1.55)),
    );
  }
}