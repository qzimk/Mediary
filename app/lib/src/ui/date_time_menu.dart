// 选时间菜单：所有时间字段共用，防手写格式错误。
// 日期走框架 CalendarDatePicker（月历形状、年月跳转、键盘/无障碍
// 都是现成的，不从头造日历，2026-12-30 业主定）；时/分/秒整行
// 大格直接输入（步进太小、点按慢，同日业主定）。
// 值永远合法；手写仍保留。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../design/tokens.dart';
import '../theme.dart';

String fmtPickedDateTime(DateTime v) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${v.year}-${two(v.month)}-${two(v.day)} ${two(v.hour)}:${two(v.minute)}:${two(v.second)}';
}

DateTime? parsePickedDateTime(String raw) {
  final m = RegExp(
          r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?:[ T](\d{1,2}):(\d{1,2})(?::(\d{1,2}))?)?$')
      .firstMatch(raw.trim());
  if (m == null) return null;
  final v = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!),
      int.parse(m[4] ?? '0'), int.parse(m[5] ?? '0'), int.parse(m[6] ?? '0'));
  return v.month == int.parse(m[2]!) && v.day == int.parse(m[3]!) ? v : null;
}

Future<DateTime?> showDateTimeMenu(BuildContext context,
    {DateTime? initial, String title = '选择时间'}) {
  return showDialog<DateTime>(
    context: context,
    builder: (_) =>
        _DateTimeDialog(initial: initial ?? DateTime.now(), title: title),
  );
}

/// 时间字段旁的日历钮。
class DateTimePickButton extends StatelessWidget {
  const DateTimePickButton(
      {super.key,
      required this.controller,
      this.title = '选择时间',
      this.onPicked,
      this.size = 26,
      this.iconSize = 14});
  final TextEditingController controller;
  final String title;
  final VoidCallback? onPicked;

  /// 边长。信息栏属性行里用 18（与文字行盒同高），否则按钮把行撑高、
  /// 输入框基线和别的行错开。
  final double size;

  /// 图标边长。
  final double iconSize;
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
          width: size,
          height: size,
          decoration: BoxDecoration(
              color: Pal.bg2, borderRadius: BorderRadius.circular(7)),
          child:
              Icon(Icons.calendar_month_outlined, size: iconSize, color: Pal.text3),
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
  static final _first = DateTime(1900);
  static final _last = DateTime(2100, 12, 31);

  late DateTime _date = _clampDate(widget.initial);

  // 时/分/秒直接输入：控制器是唯一真相，确定时钳制取值，
  // 输入中途的空/一位数不回写，免得打字被格式化打断。
  late final _h = TextEditingController(text: _two(widget.initial.hour));
  late final _mi = TextEditingController(text: _two(widget.initial.minute));
  late final _s = TextEditingController(text: _two(widget.initial.second));
  final _hFocus = FocusNode();
  final _miFocus = FocusNode();
  final _sFocus = FocusNode();

  static String _two(int n) => n.toString().padLeft(2, '0');
  static int _clamped(TextEditingController c, int max) =>
      (int.tryParse(c.text) ?? 0).clamp(0, max);

  @override
  void dispose() {
    _h.dispose();
    _mi.dispose();
    _s.dispose();
    _hFocus.dispose();
    _miFocus.dispose();
    _sFocus.dispose();
    super.dispose();
  }

  /// 预设（现在/今天零点）跳月时重建日历：initialDate 只在建时
  /// 生效，不换 key 日历停在旧月份。普通点选不换，免得丢年月模式。
  int _pickerEpoch = 0;

  static DateTime _clampDate(DateTime v) {
    final d = DateTime(v.year, v.month, v.day);
    if (d.isBefore(_first)) return _first;
    if (d.isAfter(_last)) return _last;
    return d;
  }

  DateTime get _value => DateTime(_date.year, _date.month, _date.day,
      _clamped(_h, 23), _clamped(_mi, 59), _clamped(_s, 59));

  void _preset(DateTime v) => setState(() {
        _date = _clampDate(v);
        _h.text = _two(v.hour);
        _mi.text = _two(v.minute);
        _s.text = _two(v.second);
        _pickerEpoch++;
      });

  /// 时/分/秒一格：整行三等分、大字号直接输入，冒号分隔。
  /// 聚焦全选方便覆盖重打；打满两位自动跳下一格；失焦钳制补零，
  /// 超限（如 99 分）收回上限，菜单值永远合法。
  Widget _timeField(String label, TextEditingController c, FocusNode focus,
      int max, FocusNode? next) {
    void normalize() {
      final v = _two(_clamped(c, max));
      if (c.text != v) c.text = v;
    }

    return Expanded(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: Tx.faint),
        const SizedBox(height: 4),
        Focus(
          onFocusChange: (has) {
            if (has) {
              c.selection =
                  TextSelection(baseOffset: 0, extentOffset: c.text.length);
            } else {
              normalize();
            }
          },
          child: TextField(
            controller: c,
            focusNode: focus,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(2),
            ],
            style: Tx.display
                .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            cursorColor: Pal.accent,
            decoration: InputDecoration(
              filled: true,
              fillColor: Pal.bg2,
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Radii.control),
                borderSide: BorderSide(color: Pal.line),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Radii.control),
                borderSide: BorderSide(color: Pal.line),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Radii.control),
                borderSide: BorderSide(color: Pal.accentLine),
              ),
            ),
            onChanged: (v) {
              if (v.length == 2) {
                if (next != null) {
                  next.requestFocus();
                } else {
                  normalize();
                }
              }
            },
            onSubmitted: (_) => normalize(),
          ),
        ),
      ]),
    );
  }

  Widget _colon() => Padding(
        // 标签行高 + 间距，让冒号对齐输入框中线而非整列中线。
        padding: const EdgeInsets.only(top: 18),
        child: Text(':', style: Tx.display.copyWith(color: Pal.text4)),
      );

  @override
  Widget build(BuildContext context) {
    // 框架日历吃 Material 主题：把 token 灌进 colorScheme/datePicker
    // 主题，选中日 accent、底 bg3，不露 Material 默认紫。
    final base = Theme.of(context);
    final themed = base.copyWith(
      colorScheme: base.colorScheme.copyWith(
        primary: Pal.accent,
        onPrimary: Pal.onAccent,
        surface: Pal.bg3,
        onSurface: Pal.text,
        onSurfaceVariant: Pal.text3,
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: Pal.bg3,
        headerBackgroundColor: Pal.bg3,
        headerForegroundColor: Pal.text,
        dayForegroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? Pal.onAccent : Pal.text2),
        todayForegroundColor: WidgetStateProperty.all(Pal.accent2),
        todayBorder: BorderSide(color: Pal.accentLine),
        yearForegroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? Pal.onAccent : Pal.text2),
      ),
    );
    return Dialog(
      backgroundColor: Pal.bg3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.panel),
        side: BorderSide(color: Pal.line),
      ),
      child: SizedBox(
        width: 340,
        child: Padding(
          padding: const EdgeInsets.all(Insets.lg),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.title, style: Tx.section),
                const SizedBox(height: Insets.sm),
                Theme(
                  data: themed,
                  child: CalendarDatePicker(
                    key: ValueKey(_pickerEpoch),
                    initialDate: _date,
                    firstDate: _first,
                    lastDate: _last,
                    currentDate: DateTime.now(),
                    onDateChanged: (d) => setState(() => _date = d),
                  ),
                ),
                const SizedBox(height: Insets.sm),
                Row(children: [
                  _timeField('时', _h, _hFocus, 23, _miFocus),
                  _colon(),
                  _timeField('分', _mi, _miFocus, 59, _sFocus),
                  _colon(),
                  _timeField('秒', _s, _sFocus, 59, null),
                ]),
                const SizedBox(height: Insets.md),
                Row(children: [
                  _presetBtn('现在', () => _preset(DateTime.now())),
                  const SizedBox(width: Insets.sm),
                  _presetBtn('今天零点', () {
                    final n = DateTime.now();
                    _preset(DateTime(n.year, n.month, n.day));
                  }),
                  const Spacer(),
                  _presetBtn('取消', () => Navigator.pop(context)),
                  const SizedBox(width: Insets.sm),
                  GestureDetector(
                    onTap: () => Navigator.pop(context, _value),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 7),
                      decoration: BoxDecoration(
                          color: Pal.accent,
                          borderRadius: BorderRadius.circular(Radii.control)),
                      child: Text('确定',
                          style: Tx.body2.copyWith(color: Pal.onAccent)),
                    ),
                  ),
                ]),
              ]),
        ),
      ),
    );
  }

  Widget _presetBtn(String label, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
              color: Pal.veilHover,
              borderRadius: BorderRadius.circular(Radii.control)),
          child: Text(label, style: Tx.faint.copyWith(color: Pal.text2)),
        ),
      );
}
