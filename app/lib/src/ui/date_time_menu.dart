// 选时间菜单：所有时间字段共用，防手写格式错误。
// 年/月/日/时/分/秒步进选，值永远合法；手写仍保留。
import 'package:flutter/material.dart';
import '../design/tokens.dart';
import '../theme.dart';

String fmtPickedDateTime(DateTime v) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${v.year}-${two(v.month)}-${two(v.day)} ${two(v.hour)}:${two(v.minute)}:${two(v.second)}';
}

DateTime? parsePickedDateTime(String raw) {
  final m = RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?:[ T](\d{1,2}):(\d{1,2})(?::(\d{1,2}))?)?$')
      .firstMatch(raw.trim());
  if (m == null) return null;
  final v = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!),
      int.parse(m[4] ?? '0'), int.parse(m[5] ?? '0'), int.parse(m[6] ?? '0'));
  return v.month == int.parse(m[2]!) && v.day == int.parse(m[3]!) ? v : null;
}

Future<DateTime?> showDateTimeMenu(BuildContext context, {DateTime? initial, String title = '选择时间'}) {
  return showDialog<DateTime>(
    context: context,
    builder: (_) => _DateTimeDialog(initial: initial ?? DateTime.now(), title: title),
  );
}

/// 时间字段旁的日历钮。
class DateTimePickButton extends StatelessWidget {
  const DateTimePickButton({super.key, required this.controller, this.title = '选择时间', this.onPicked});
  final TextEditingController controller;
  final String title;
  final VoidCallback? onPicked;
  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '选时间',
      child: GestureDetector(
        onTap: () async {
          final v = await showDateTimeMenu(context,
              initial: parsePickedDateTime(controller.text), title: title);
          if (v == null) return;
          controller.text = fmtPickedDateTime(v);
          onPicked?.call();
        },
        child: Container(
          width: 26, height: 26,
          decoration: BoxDecoration(color: Pal.bg2, borderRadius: BorderRadius.circular(7)),
          child: Icon(Icons.calendar_month_outlined, size: 14, color: Pal.text3),
        ),
      ),
    );
  }
}

class _DateTimeDialog extends StatefulWidget {
  const _DateTimeDialog({required this.initial, required this.title});
  final DateTime initial;
  final String title;
  @override
  State<_DateTimeDialog> createState() => _DateTimeDialogState();
}

class _DateTimeDialogState extends State<_DateTimeDialog> {
  late int y = widget.initial.year, mo = widget.initial.month, d = widget.initial.day;
  late int h = widget.initial.hour, mi = widget.initial.minute, s = widget.initial.second;
  int get _maxDay => DateTime(y, mo + 1, 0).day;
  DateTime get _value => DateTime(y, mo, d.clamp(1, _maxDay), h, mi, s);

  Widget _step(String label, int v, int min, int max, ValueChanged<int> set) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: Tx.faint),
      const SizedBox(height: 4),
      Container(
        width: 56,
        decoration: BoxDecoration(color: Pal.bg2, borderRadius: BorderRadius.circular(Radii.control), border: Border.all(color: Pal.line)),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          _arrow(Icons.remove, () => setState(() => set(v <= min ? max : v - 1))),
          Text('$v'.padLeft(2, '0'), style: Tx.body2.copyWith(color: Pal.text)),
          _arrow(Icons.add, () => setState(() => set(v >= max ? min : v + 1))),
        ]),
      ),
    ]);
  }

  Widget _arrow(IconData icon, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(4), child: Icon(icon, size: 13, color: Pal.text3)),
      );

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Pal.bg3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.panel),
        side: BorderSide(color: Pal.line),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Insets.lg),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.title, style: Tx.section),
          const SizedBox(height: Insets.md),
          Wrap(spacing: Insets.sm, runSpacing: Insets.sm, children: [
            _step('年', y, 1900, 2100, (v) => y = v),
            _step('月', mo, 1, 12, (v) => mo = v),
            _step('日', d.clamp(1, _maxDay), 1, _maxDay, (v) => d = v),
            _step('时', h, 0, 23, (v) => h = v),
            _step('分', mi, 0, 59, (v) => mi = v),
            _step('秒', s, 0, 59, (v) => s = v),
          ]),
          const SizedBox(height: Insets.md),
          Row(children: [
            _preset('现在', () { final n = DateTime.now(); setState(() { y = n.year; mo = n.month; d = n.day; h = n.hour; mi = n.minute; s = n.second; }); }),
            const SizedBox(width: Insets.sm),
            _preset('今天零点', () { final n = DateTime.now(); setState(() { y = n.year; mo = n.month; d = n.day; h = 0; mi = 0; s = 0; }); }),
            const Spacer(),
            Text(fmtPickedDateTime(_value), style: Tx.faint.copyWith(color: Pal.text2)),
          ]),
          const SizedBox(height: Insets.lg),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            _preset('取消', () => Navigator.pop(context)),
            const SizedBox(width: Insets.sm),
            GestureDetector(
              onTap: () => Navigator.pop(context, _value),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(color: Pal.accent, borderRadius: BorderRadius.circular(Radii.control)),
                child: Text('确定', style: Tx.body2.copyWith(color: Pal.onAccent)),
              ),
            ),
          ]),
        ]),
      ),
    );
  }

  Widget _preset(String label, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(color: Pal.veilHover, borderRadius: BorderRadius.circular(Radii.control)),
          child: Text(label, style: Tx.faint.copyWith(color: Pal.text2)),
        ),
      );
}
