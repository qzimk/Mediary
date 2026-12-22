import 'package:flutter/material.dart';
import 'design/tokens.dart';

class Pal {
  // 2026-12-07 · 数值全部对齐 Figma 参考工程的 `:root`（zinc 系）。
  // 以前这里是「接近 zinc 的一手调色」：bg1 偏 1 个色阶、text 是 #FAFAFA
  // 而不是 #F4F4F5、muted 是 #7A7A83 而不是 #71717A。单看一张截图看不出，
  // 但在同一套 token 里混两种近似值，等于每个组件都在自己决定"灰到哪算灰"。
  static const Color bg = Color(0xFF09090B); // canvas
  static const Color bg1 = Color(0xFF111113); // surface-1
  static const Color bg2 = Color(0xFF18181B); // surface-2
  static const Color bg3 = Color(0xFF212124); // surface-3
  static const Color bg4 = Color(0xFF27272A); // surface-hover
  static const Color line = Color(0x12FFFFFF);
  static const Color lineStrong = Color(0x22FFFFFF);
  static const Color text = Color(0xFFF4F4F5);
  static const Color text2 = Color(0xFFA1A1AA);
  static const Color text3 = Color(0xFF71717A);
  static const Color text4 = Color(0xFF52525B);
  // 强调色也中性化：全靠明度分层，不靠色相。要表达「这是重点」就用更亮的白。
  static const Color accent = Color(0xFFFAFAFA); // focus
  static const Color accent2 = Color(0xFFFFFFFF);
  static const Color accentSoft = Color(0x14FFFFFF);
  static const Color accentLine = Color(0x38FFFFFF);
  // 收藏是唯一允许有彩色的地方（心是粉的），因为它表达的是用户自己的态度。
  static const Color heart = Color(0xFFF472B6); // favorite
  static const Color green = Color(0xFF84A98C); // ready
  static const Color danger = Color(0xFFEF4444);

  /// 纸张：文档预览的底色。它是整个深色界面里唯一「亮面」，
  /// 靠这一块白纸把 A4 一类的东西跟照片区分开（Figma 的 .doc-preview）。
  static const Color paper = Color(0xFFDEDDD8);
  /// 纸上的字迹线：不是真字，只是三根线示意「这页有字」。
  static const Color paperInk = Color(0xFFA9A8A2);

  // ---- 滚动条抓手 ----
  //
  // 滚动条是唯一一处允许「有色」的常驻控件：参照 Windows 11「照片」那条，
  // 抓手是天蓝（系统强调色附近），四档只改透明度、不改色相——静止时淡到
  // 几乎看不见，拖动时满亮度。
  //
  // 组件（[SlimScrollbar]）只认这几个名字，不再出现任何色值；竖向、横向、
  // 以后任何复用它的地方都读同一份。目前应用只有一套深色主题、没有主题
  // 切换入口，所以这里是静态常量——将来做主题对象时，这五个就是它必须
  // 提供的字段。
  /// 抓手的基色（Windows 11 强调蓝偏亮一档）。
  static const Color scrollGrab = Color(0xFF4CC2FF);
  /// 静止档：只剩一个影子。
  static const Color scrollGrabIdle = Color(0x594CC2FF);
  /// 刚滚过一段、还没悬停：淡。
  static const Color scrollGrabAwake = Color(0x8C4CC2FF);
  /// 悬停。
  static const Color scrollGrabHover = Color(0xD94CC2FF);
  /// 拖动：满亮度。
  static const Color scrollGrabDrag = Color(0xFF4CC2FF);
  /// 轨道：极淡的一条 1px 线，只在悬停 / 滚动时出现。
  static const Color scrollTrack = Color(0x14FFFFFF);

  /// 滚动指示横线：纯白。
  ///
  /// 那条横线只回答「现在滚到哪」，不该再带一个色相去和内容抢注意力；
  /// 三档反馈全部交给粗细（3 静止 / 4 悬停 / 6 拖动）。蓝色抓手
  /// [scrollGrab*] 留给「块形态」的滑块，两者不是同一个东西。
  static const Color scrollLine = Color(0xFFFFFFFF);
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
  static const h1 = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 18, fontWeight: FontWeight.w600, color: Pal.text, letterSpacing: -0.2, height: 1.25);
  static const h2 = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 15, fontWeight: FontWeight.w600, color: Pal.text, height: 1.3);
  /// 首页 / 页面级大标题（Figma 的 24px 那一档）
  static const display = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 24, fontWeight: FontWeight.w600, color: Pal.text, letterSpacing: -0.4, height: 1.15);
  /// 区块标题（Figma 的 18px 那一档）
  static const h3 = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 18, fontWeight: FontWeight.w600, color: Pal.text, letterSpacing: -0.2, height: 1.25);
  static const body = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 13, color: Pal.text, height: 1.5);
  static const body2 = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 12, color: Pal.text2, height: 1.5);
  static const dim = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 12, color: Pal.text3, height: 1.5);
  static const faint = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 10, color: Pal.text4, height: 1.4);
  static const label = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 12, fontWeight: FontWeight.w500, color: Pal.text3, height: 1.4);
  /// 分组标签 / 目录项（Figma .section-name：12 / 500，无大写无字距）
  static const section = TextStyle(fontFamily: family, fontFamilyFallback: FontStack.fallback, fontSize: 12, fontWeight: FontWeight.w500, color: Pal.text2, height: 1.2);
  static const mono = TextStyle(fontSize: 12, color: Pal.text2, fontFamily: 'monospace', fontFamilyFallback: FontStack.fallback, height: 1.6);

  /// 数字专用：等宽字形（tabular figures）。
  /// 体积、数量、时长会随加载进度变化，比例字形会让整行文字左右抖一下；
  /// 等宽后「3.40 KB → 12.10 KB」只是数字变宽，位置不动。
  static const num = TextStyle(
    fontFamily: family,
    fontFamilyFallback: FontStack.fallback,
    fontSize: 12,
    color: Pal.text2,
    height: 1.4,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}

ThemeData mediaryTheme({String fontFamily = Tx.family}) {
  final base = ThemeData.dark(useMaterial3: true);
  final textTheme = base.textTheme.apply(
    bodyColor: Pal.text,
    displayColor: Pal.text,
    fontFamily: fontFamily,
  );
  return base.copyWith(
    scaffoldBackgroundColor: Pal.bg,
    canvasColor: Pal.bg,
    colorScheme: const ColorScheme.dark(
      primary: Pal.accent,
      onPrimary: Color(0xFF09090B),
      secondary: Pal.accent2,
      surface: Pal.bg2,
      onSurface: Pal.text,
      error: Pal.danger,
    ),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: const Color(0x0DFFFFFF),
    dividerColor: Pal.line,
    textTheme: textTheme,
    tooltipTheme: TooltipThemeData(
      // 浮层统一用 bg3（#212124）这一档中性面。原来这里是 0xFF20252E：
      // 12-05 换 zinc 时漏掉的一处冷蓝，和旁边菜单的 0xFF14181E 是一个病。
      decoration: const BoxDecoration(color: Pal.bg3, borderRadius: BorderRadius.all(Radius.circular(7))),
      textStyle: const TextStyle(fontSize: 11, color: Pal.text2),
      waitDuration: const Duration(milliseconds: 420),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.all(6),
      radius: const Radius.circular(8),
      thumbColor: WidgetStateProperty.all(const Color(0x22FFFFFF)),
    ),
  );
}

Color parseHex(String? hex, {Color fallback = Pal.bg3}) {
  if (hex == null || hex.isEmpty) return fallback;
  try {
    final clean = hex.replaceFirst('#', '');
    final value = int.parse(clean, radix: 16);
    return value > 0xFFFFFF ? Color(value) : Color(0xFF000000 | value);
  } catch (_) {
    return fallback;
  }
}

Color tintFor(double hue, {double saturation = 0.26, double lightness = 0.2, double alpha = 1}) {
  return HSLColor.fromAHSL(alpha, hue, saturation, lightness).toColor();
}
