import 'package:flutter/material.dart';
import 'design/tokens.dart';

class Pal {
  // 2026-12-05 · 抄 Pixtale：整套换成中性 zinc，去掉原来的冷蓝偏色与暖琥珀。
  // 图像墙的底必须是真中性——偏一点蓝，所有白色留白就跟着发蓝；偏一点暖，
  // 白底截图会显得发黄。中性底才能让照片自己的颜色说话。
  static const Color bg = Color(0xFF09090B);
  static const Color bg1 = Color(0xFF101012);
  static const Color bg2 = Color(0xFF17171A);
  static const Color bg3 = Color(0xFF212124);
  static const Color bg4 = Color(0xFF2B2B2F);
  static const Color line = Color(0x12FFFFFF);
  static const Color lineStrong = Color(0x22FFFFFF);
  static const Color text = Color(0xFFFAFAFA);
  static const Color text2 = Color(0xFFA1A1AA);
  static const Color text3 = Color(0xFF7A7A83);
  static const Color text4 = Color(0xFF55555C);
  // 强调色也中性化：Pixtale 全靠明度分层，不靠色相。要表达「这是重点」
  // 就用更亮的白，而不是另一种颜色。
  static const Color accent = Color(0xFFFAFAFA);
  static const Color accent2 = Color(0xFFFFFFFF);
  static const Color accentSoft = Color(0x14FFFFFF);
  static const Color accentLine = Color(0x38FFFFFF);
  // 收藏是唯一允许有彩色的地方（Pixtale 的心是粉色），因为它表达的是
  // 用户自己的态度，不是界面的品牌色。
  static const Color heart = Color(0xFFF472B6);
  static const Color green = Color(0xFF8FD9A8);
  static const Color danger = Color(0xFFE0695F);
}

class Tx {
  static const String family = 'NotoSansSC';
  static const h1 = TextStyle(fontFamily: family, fontSize: 19, fontWeight: FontWeight.w600, color: Pal.text, letterSpacing: -0.3, height: 1.2);
  static const h2 = TextStyle(fontFamily: family, fontSize: 15, fontWeight: FontWeight.w600, color: Pal.text, height: 1.3);
  static const body = TextStyle(fontFamily: family, fontSize: 13, color: Pal.text, height: 1.5);
  static const body2 = TextStyle(fontFamily: family, fontSize: 12.5, color: Pal.text2, height: 1.5);
  static const dim = TextStyle(fontFamily: family, fontSize: 11.5, color: Pal.text3, height: 1.5);
  static const faint = TextStyle(fontFamily: family, fontSize: 10.5, color: Pal.text4, height: 1.4);
  static const label = TextStyle(fontFamily: family, fontSize: 11, fontWeight: FontWeight.w500, color: Pal.text3, height: 1.4);
  static const mono = TextStyle(fontSize: 12, color: Pal.text2, fontFamily: 'monospace', height: 1.6);

  /// 数字专用：等宽字形（tabular figures）。
  /// 体积、数量、时长会随加载进度变化，比例字形会让整行文字左右抖一下；
  /// 等宽后「3.40 KB → 12.10 KB」只是数字变宽，位置不动。
  static const num = TextStyle(
    fontFamily: family,
    fontSize: 11.5,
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
