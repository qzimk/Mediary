// MED-IARY CONTRACT
// 职责：维护 table_controls.dart 已声明的公开接口及其现有单一职责。
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

part of '../gallery.dart';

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
                          child: Container(
                              width: 7, height: 1.5, color: Pal.onAccent),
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
  bool shouldRepaint(_SelPainter old) =>
      old.rect != rect || old.handle != handle;
}
