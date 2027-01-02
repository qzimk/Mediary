// MED-IARY CONTRACT
// 职责：维护 theme.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';
import 'design/palette.dart';
import 'design/tokens.dart';

/// 色板门面：**只有名字，没有色值**。
///
/// 每一个 `Pal.xxx` 都是一个标记（[Slot]）的可读别名，真正的取值在
/// `design/palette.dart` 的 [neutralDark] 里——那边一张表决定「这套主题
/// 给每个标记配什么颜色」。换主题就是换那张表（再指 [activePalette]），
/// 调用点一行都不用动。
///
/// 为什么这里不是 `static const`：const 拿不到运行时的主题。代价是个别
/// 「整棵子树都是 const」的调用点要摘掉 const（编译器会逐个报出来），
/// 换来的是真的能切主题，而不是把色值永远焊死在代码里。
class Pal {
  // ---- 结构面 ----
  /// 窗口最底（canvas）
  static Color get bg => slot(Slot.canvas);

  /// 侧栏 / 次级面
  static Color get bg1 => slot(Slot.surface1);

  /// 卡片、面板默认底
  static Color get bg2 => slot(Slot.surface2);

  /// 悬停面、嵌入层
  static Color get bg3 => slot(Slot.surface3);

  /// 输入框、选中底
  static Color get bg4 => slot(Slot.surface4);

  static Color get line => slot(Slot.line);
  static Color get lineStrong => slot(Slot.lineStrong);
  static Color get text => slot(Slot.text1);
  static Color get text2 => slot(Slot.text2);
  static Color get text3 => slot(Slot.text3);
  static Color get text4 => slot(Slot.text4);
  static Color get disabledText => slot(Slot.disabledText);

  // 强调色中性化：全靠明度分层，不靠色相。要表达「这是重点」就用更亮的白。
  static Color get accent => slot(Slot.accent);
  static Color get accent2 => slot(Slot.accent2);
  static Color get accentSoft => slot(Slot.accentSoft);
  static Color get accentLine => slot(Slot.accentLine);

  /// 放在强调底上的字（深色墨）
  static Color get onAccent => slot(Slot.onAccent);

  // ---- 叠层（白色 alpha）：悬停 / 按下 / 选中 ----
  static Color get veilFaint => slot(Slot.veilFaint);
  static Color get veilSoft => slot(Slot.veilSoft);
  static Color get veil => slot(Slot.veil);
  static Color get veilHover => slot(Slot.veilHover);
  static Color get veilStrong => slot(Slot.veilStrong);
  static Color get veilPress => slot(Slot.veilPress);
  static Color get veilFirm => slot(Slot.veilFirm);
  static Color get outline => slot(Slot.outline);

  /// 键盘焦点环：鼠标点选不画（focus-visible 语义），只在键盘落点出现。
  static Color get focusRing => slot(Slot.focusRing);

  // ---- 压在画面上的墨色（字与图标） ----
  static Color get inkFaint => slot(Slot.inkFaint);
  static Color get inkSoft => slot(Slot.inkSoft);
  static Color get ink => slot(Slot.ink);
  static Color get inkStrong => slot(Slot.inkStrong);
  static Color get inkHigh => slot(Slot.inkHigh);
  static Color get inkMax => slot(Slot.inkMax);

  // ---- 画面底 ----
  static Color get mediaWell => slot(Slot.mediaWell);
  static Color get mediaWellSoft => slot(Slot.mediaWellSoft);
  static Color get mediaWellFaint => slot(Slot.mediaWellFaint);
  static Color get mediaScrimSoft => slot(Slot.mediaScrimSoft);
  static Color get mediaScrim => slot(Slot.mediaScrim);
  static Color get mediaScrimStrong => slot(Slot.mediaScrimStrong);
  static Color get mediaVeil => slot(Slot.mediaVeil);
  static Color get shadow => slot(Slot.shadow);
  static Color get shadowStrong => slot(Slot.shadowStrong);
  static Color get shadowHeavy => slot(Slot.shadowHeavy);

  // ---- 语义 ----
  /// 就绪 / 在线 / 成功（原 `Pal.green`）
  static Color get ok => slot(Slot.ok);
  static Color get okSurface => slot(Slot.okSurface);

  /// 危险 / 失败 / 删除
  static Color get danger => slot(Slot.danger);
  static Color get dangerSurface => slot(Slot.dangerSurface);
  static Color get dangerLine => slot(Slot.dangerLine);

  /// 提醒（可继续，但要注意）
  static Color get warn => slot(Slot.warn);

  /// 中性信息（「自动」「演示」这类说明性高亮）
  static Color get info => slot(Slot.info);
  static Color get infoSurface => slot(Slot.infoSurface);

  /// 关注度偏低
  static Color get attention => slot(Slot.attention);

  /// 收藏（用户自己的态度；原 `Pal.heart`）
  static Color get favorite => slot(Slot.favorite);

  /// 纸张：文档预览的底色。它是整个深色界面里唯一「亮面」，
  /// 靠这一块白纸把 A4 一类的东西跟照片区分开（Figma 的 .doc-preview）。
  static Color get paper => slot(Slot.paper);

  /// 纸上的字迹线：不是真字，只是三根线示意「这页有字」。
  static Color get paperInk => slot(Slot.paperInk);

  // ---- 滚动条抓手 ----
  //
  // 组件（[SlimScrollbar]）只认这几个名字，不再出现任何色值；竖向、横向、
  // 以后任何复用它的地方都读同一份。四档只改透明度、不改色相——静止时淡到
  // 几乎看不见，拖动时满亮度。块状抓手（[scrollGrab*]）与指示线
  // [scrollLine] 不是同一个东西：前者是滑块，后者只回答「滚到哪」。
  static Color get scrollGrab => slot(Slot.scrollGrab);

  /// 静止档：只剩一个影子。
  static Color get scrollGrabIdle => slot(Slot.scrollGrabIdle);

  /// 刚滚过一段、还没悬停：淡。
  static Color get scrollGrabAwake => slot(Slot.scrollGrabAwake);

  /// 悬停。
  static Color get scrollGrabHover => slot(Slot.scrollGrabHover);

  /// 拖动：满亮度。
  static Color get scrollGrabDrag => slot(Slot.scrollGrabDrag);

  /// 轨道：极淡的一条 1px 线，只在悬停 / 滚动时出现。
  static Color get scrollTrack => slot(Slot.scrollTrack);

  /// 滚动指示横线：纯白，三档反馈交给粗细（3 静止 / 4 悬停 / 6 拖动）。
  static Color get scrollLine => slot(Slot.scrollLine);
}

/// 字重系统。
///
/// 之前整站是在「这一款字体恰好有 400/700」的前提下写死的：`w500` 撞上只有
/// 400 和 700 的字面，引擎按 CSS 规则回落到 400，`w600` 回落到 700——于是
/// 「中等强调」和「正文字重」在屏幕上是同一档，层级只剩颜色在撑。
///
/// Figma 那份稿子用的是 400 / 550 / 620 三档——那是可变字重的写法，我们这个
/// 字面给不了。这里把「想要几档」和「这档实际落到哪个文件」拆开：调用点只写
/// 语义（[regular]/[medium]/[semi]/[bold]），落档由 [FontStack.resolve] 算。
/// 将来换成可变字面，只改 `FontStack.shipped` 和字体文件，调用点一行不动。
class Fw {
  const Fw._();
  static const FontWeight regular = FontWeight.w400;
  static const FontWeight medium = FontWeight.w500;
  static const FontWeight semi = FontWeight.w600;
  static const FontWeight bold = FontWeight.w700;

  /// Figma 的 550 / 620（CSS 数值档位）。我们这版字面没有中间档，
  /// 这两个常量只用来表达「比正文重一点」「比半粗轻一点」的意图，
  /// 真正的落脚点在 [FontStack.resolve]。
  static const double emphasis = 550;
  static const double strong = 620;
}

/// 字体栈：主字面 + 兜底链 + 它实际带了的字重。
///
/// 「整个系统不应该基于唯一字体设计」——中文界面尤其如此：用户换字体、
/// 系统缺字、或者哪天把主字面换成可变版，字重和字形都不该跟着塌。所以：
/// * 每个 [TextStyle] 都带同一条兜底链（西文先落到 Segoe UI Variable，
///   中文落到微软雅黑/思源黑体，都不会掉进某个随机 fallback）；
/// * 字重先按 [shipped] 归一，再由引擎匹配——不再让 500 与 400 撞成同一档。
class FontStack {
  const FontStack._();
  static const String primary = 'NotoSansSC';

  /// 主字面缺字或缺档时按顺序接手的字面。Segoe UI Variable 在 Win11 上是
  /// 可变字重（300–700），中文则交给雅黑/思源。
  static const List<String> fallback = <String>[
    'Segoe UI Variable Text',
    'Segoe UI',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Noto Sans CJK SC',
    'Noto Sans SC',
  ];

  /// 主字面真实带了的字重（assets/fonts 下只有 Regular 与 Bold）。
  /// 换字面时只改这一行：`[300, 400, 500, 600, 700]`。
  static const List<int> shipped = <int>[400, 700];

  /// CSS 字重匹配：≤500 先往轻里找，>500 先往重里找，都没有才反向。
  static FontWeight resolve(FontWeight want) {
    final v = want.value;
    final exact = shipped.contains(v);
    if (exact) return want;
    final lighter = shipped.where((w) => w < v).toList()..sort((a, b) => b - a);
    final heavier = shipped.where((w) => w > v).toList()..sort();
    final pick = v <= 500
        ? (lighter.isNotEmpty ? lighter.first : heavier.first)
        : (heavier.isNotEmpty ? heavier.first : lighter.first);
    return FontWeight.values.firstWhere((w) => w.value == pick);
  }
}

class Tx {
  static const String family = FontStack.primary;

  // 字阶照 Figma 的 `--text-*`：10 / 12 / 13 / 15 / 18 / 24，只有这六档。
  //
  // 以前这里是 19 / 12.5 / 11.5 / 10.5 / 11 ——半像素的字号在单张卡上看不出，
  // 但它让"标题比正文大多少"变成一堆 0.5 的碎差，层级全靠颜色在撑。现在每一档
  // 都能对上稿子里的一个 token：xs=10 sm=12 base=13 md=15 lg=18 xl=24。
  //
  // 这些样式带当前主题的文字色，所以是 getter 而不是 const：色值随主题走。
  static TextStyle get h1 => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 18,
      fontWeight: FontWeight.w600,
      color: Pal.text,
      letterSpacing: -0.2,
      height: 1.25);
  static TextStyle get h2 => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 15,
      fontWeight: FontWeight.w600,
      color: Pal.text,
      height: 1.3);

  /// 首页 / 页面级大标题（Figma 的 24px 那一档）
  static TextStyle get display => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 24,
      fontWeight: FontWeight.w600,
      color: Pal.text,
      letterSpacing: -0.4,
      height: 1.15);

  /// 区块标题（Figma 的 18px 那一档）
  static TextStyle get h3 => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 18,
      fontWeight: FontWeight.w600,
      color: Pal.text,
      letterSpacing: -0.2,
      height: 1.25);
  static TextStyle get body => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 13,
      color: Pal.text,
      height: 1.5);
  static TextStyle get body2 => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 12,
      color: Pal.text2,
      height: 1.5);
  static TextStyle get dim => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 12,
      color: Pal.text3,
      height: 1.5);
  static TextStyle get faint => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 10,
      color: Pal.text4,
      height: 1.4);
  static TextStyle get label => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: Pal.text3,
      height: 1.4);

  /// 分组标签 / 目录项（Figma .section-name：12 / 500，无大写无字距）
  static TextStyle get section => TextStyle(
      fontFamily: family,
      fontFamilyFallback: FontStack.fallback,
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: Pal.text2,
      height: 1.2);
  static TextStyle get mono => TextStyle(
      fontSize: 12,
      color: Pal.text2,
      fontFamily: 'monospace',
      fontFamilyFallback: FontStack.fallback,
      height: 1.6);

  /// 数字专用：等宽字形（tabular figures）。
  /// 体积、数量、时长会随加载进度变化，比例字形会让整行文字左右抖一下；
  /// 等宽后「3.40 KB → 12.10 KB」只是数字变宽，位置不动。
  static TextStyle get num => TextStyle(
        fontFamily: family,
        fontFamilyFallback: FontStack.fallback,
        fontSize: 12,
        color: Pal.text2,
        height: 1.4,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
}

ThemeData mediaryTheme({String fontFamily = Tx.family}) {
  // 明暗跟着当前生效的色板走：高对比档也是深/浅两套，不能靠亮度反推。
  final light = activePalette.isLight;
  final base = light
      ? ThemeData.light(useMaterial3: true)
      : ThemeData.dark(useMaterial3: true);
  final textTheme = base.textTheme.apply(
    bodyColor: Pal.text,
    displayColor: Pal.text,
    fontFamily: fontFamily,
  );
  final scheme = light
      ? ColorScheme.light(
          primary: Pal.accent,
          onPrimary: Pal.onAccent,
          secondary: Pal.accent2,
          surface: Pal.bg2,
          onSurface: Pal.text,
          error: Pal.danger,
        )
      : ColorScheme.dark(
          primary: Pal.accent,
          onPrimary: Pal.onAccent,
          secondary: Pal.accent2,
          surface: Pal.bg2,
          onSurface: Pal.text,
          error: Pal.danger,
        );
  return base.copyWith(
    scaffoldBackgroundColor: Pal.bg,
    canvasColor: Pal.bg,
    colorScheme: scheme,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: Pal.veilHover,
    focusColor: Pal.focusRing,
    dividerColor: Pal.line,
    textTheme: textTheme,
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: Pal.accent,
      selectionColor: Pal.accentSoft,
      selectionHandleColor: Pal.accent,
    ),
    tooltipTheme: TooltipThemeData(
      // 浮层统一用 bg3 这一档中性面（原来是 0xFF20252E，换 zinc 时漏掉的
      // 一处冷蓝；冷蓝已随去色相一并清掉）。
      decoration: BoxDecoration(
          color: Pal.bg3, borderRadius: BorderRadius.all(Radius.circular(7))),
      textStyle: TextStyle(fontSize: 11, color: Pal.text2),
      waitDuration: const Duration(milliseconds: 420),
      // Tooltip 的浮层走 OverlayPortal，语义节点是「嫁接」到锚点下的。
      // 锚点在滚动区里、或被 Opacity(0) 盖住时，框架会漏发子节点的移除
      // 更新，Windows 无障碍桥收到指向已消失节点的更新就报
      // `Failed to update ui::AXTree, error: N will not be in the tree`
      // （Flutter #182444 / #190357，2026-12-29 实测）。提示文字是悬停
      // 辅助说明，不进语义树；按钮本身的语义不受影响。
      excludeFromSemantics: true,
    ),
    // 弹出层（菜单 / 对话框 / 下拉）与其中可点行的悬停一律圆角。
    // Material 默认给的是方形悬停面：菜单项、对话框按钮、列表行悬停时
    // 一块直角色块贴满整行，和浮层本身的 Radii.sheet 圆角打架。这里在
    // 主题层一次收口，新弹窗不用逐个记得设 shape；菜单项另见
    // common.dart 的 menuItemStyle()（MenuItemButton 没有主题入口）。
    // 规则见 docs/设计系统.md §7。
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Pal.bg3),
        elevation: const WidgetStatePropertyAll(24),
        // 描边与标题栏菜单同一档（2026-12-29 菜单美化统一）：
        // 没写 style 的 MenuAnchor 也拿到 bg3+12 圆角+Pal.line 描边。
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.sheet)),
            side: BorderSide(color: Pal.line))),
        padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(vertical: 6, horizontal: 6)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Pal.bg3,
      elevation: 24,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(Radii.sheet)),
          side: BorderSide(color: Pal.line)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Pal.bg2,
      elevation: 24,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(Radii.sheet))),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      menuStyle: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Pal.bg3),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.sheet)),
            side: BorderSide(color: Pal.line))),
        padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(vertical: 6, horizontal: 6)),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(Radii.control))),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.control))),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.control))),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.control))),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.control))),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.control))),
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.all(6),
      radius: const Radius.circular(8),
      thumbColor: WidgetStateProperty.all(Pal.lineStrong),
    ),
  );
}

Color parseHex(String? hex, {Color? fallback}) {
  final fb = fallback ?? Pal.bg3;
  if (hex == null || hex.isEmpty) return fb;
  try {
    final clean = hex.replaceFirst('#', '');
    final value = int.parse(clean, radix: 16);
    return value > 0xFFFFFF ? Color(value) : Color(0xFF000000 | value);
  } catch (_) {
    return fb;
  }
}
