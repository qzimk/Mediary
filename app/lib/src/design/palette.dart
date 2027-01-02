// MED-IARY CONTRACT
// 职责：维护 palette.dart 已声明的公开接口及其现有单一职责。
// 边界：只放设计令牌与通用视觉原语，不承载业务状态或文件访问。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

/// ------------------------------------------------------------
/// 配色标记表（slot → 当前主题取值）。
///
/// 为什么要有这一层：界面上每一种「有含义的颜色」都必须先有一个**名字**
/// （标记），代码只许引用名字，不许写色值。这样换主题时改的是「这套主题
/// 给每个标记配什么颜色」，不是满仓库搜十六进制。
///
/// 约定：
/// * 标记的语义写在这里，一处一个意思；同一个意思不允许出现第二个标记。
/// * 四套主题 = 2×2（深/浅 × 常规/高对比），**全部去色相**，每一处取值都满足
///   R=G=B。高对比不是「加点颜色」，而是把明度差拉到最大。
/// * 换主题 = 把 [activePalette] 指到另一张表；调用点一行不动。
/// * 取值一律用 8 位 ARGB；带 alpha 的白/黑就是「叠在未知底色上的层」。
///   深色主题的叠层是白 alpha（越叠越亮），浅色主题是黑 alpha（越叠越暗）。
/// ------------------------------------------------------------

/// 一个标记 = 一种语义。[Palette] 就是「标记 → 颜色」那张表。
enum Slot {
  // ---- 结构面 ----
  /// 窗口最底
  canvas,
  /// 侧栏 / 次级面
  surface1,
  /// 卡片、面板默认底
  surface2,
  /// 悬停面、嵌入层
  surface3,
  /// 输入框、选中底
  surface4,

  // ---- 线与字 ----
  /// 常规分隔线
  line,
  /// 悬停 / 激活描边
  lineStrong,
  /// 主文字
  text1,
  /// 次文字
  text2,
  /// 辅助文字
  text3,
  /// 最弱文字（占位、单位）
  text4,
  /// 禁用文字（不可操作，但仍须可辨认；不靠变淡到看不见）
  disabledText,

  // ---- 强调 ----
  /// 强调（焦点、选中、主按钮）：最亮的一档
  accent,
  /// 强调的最强档（纯白）：压在深底上的主字与图标
  accent2,
  /// 选中底（极淡的白）
  accentSoft,
  /// 聚焦环 / 选中描边
  accentLine,
  /// 放在强调底上的字（深色墨）
  onAccent,

  // ---- 叠层（白色 alpha）：悬停、按下、选中 ----
  /// 最轻的一层：分组底、静态胶囊
  veilFaint,
  /// 轻层：列表行 hover 的弱档
  veilSoft,
  /// 常规悬停底
  veil,
  /// 悬停更亮一档（工具按钮）
  veilHover,
  /// 选中 / 强悬停底
  veilStrong,
  /// 按下
  veilPress,
  /// 需要轮廓又不想画线时的填充
  veilFirm,
  /// 强轮廓（浮层边缘、分段外框）
  outline,
  /// 键盘焦点环（鼠标点选不显示）
  focusRing,

  // ---- 压在画面上的墨色（白色 alpha，字与图标） ----
  /// 极弱：角标分隔、辅助刻度
  inkFaint,
  /// 弱：次要标签
  inkSoft,
  /// 常规：压在缩略图上的说明字
  ink,
  /// 强：压图主字
  inkStrong,
  /// 很强：压图标题、页码
  inkHigh,
  /// 纯白：压图最亮一档
  inkMax,

  // ---- 画面底（近黑填充 / 黑色遮罩） ----
  /// 媒体位占位底
  mediaWell,
  /// 媒体位占位底（半透明，压在内容上）
  mediaWellSoft,
  /// 媒体位占位底（更淡）
  mediaWellFaint,
  /// 压图黑纱（轻）
  mediaScrimSoft,
  /// 压图黑纱
  mediaScrim,
  /// 压图黑纱（重，整块盖住）
  mediaScrimStrong,
  /// 画面上极淡的一层黑（渐变起点）
  mediaVeil,
  /// 卡片阴影
  shadow,
  /// 浮层阴影
  shadowStrong,
  /// 整屏遮罩阴影（预览、抽屉）
  shadowHeavy,

  // ---- 语义（去色相后靠明度分层；换主题时这里才是彩色的落点） ----
  /// 危险 / 失败 / 删除
  danger,
  /// 危险的底板
  dangerSurface,
  /// 危险的描边
  dangerLine,
  /// 就绪 / 在线 / 成功
  ok,
  /// 就绪的底板
  okSurface,
  /// 提醒（可继续，但要注意）
  warn,
  /// 中性信息（「自动」「演示」这类说明性高亮）
  info,
  /// 信息的底板
  infoSurface,
  /// 关注度偏低
  attention,
  /// 收藏（用户自己的态度）
  favorite,

  // ---- 纸张（文档预览的亮面） ----
  /// 纸面
  paper,
  /// 纸上的示意墨线
  paperInk,

  // ---- 滚动条 ----
  /// 块状抓手的基色
  scrollGrab,
  /// 静止档
  scrollGrabIdle,
  /// 刚滚过、未悬停
  scrollGrabAwake,
  /// 悬停
  scrollGrabHover,
  /// 拖动
  scrollGrabDrag,
  /// 轨道（极淡的一条线）
  scrollTrack,
  /// 滚动指示横线（只改粗细，不改色）
  scrollLine,
}

/// 一套主题：一个名字 + 一张「标记 → 颜色」的表。
class Palette {
  const Palette({
    required this.name,
    required this.brightness,
    required this.colors,
  });

  /// 主题名（诊断输出、截图命名用）
  final String name;

  /// 这套主题是深底还是浅底。Material 的 ThemeData / ColorScheme 要按它分叉；
  /// 不能靠「canvas 的明度」现算——高对比档的 canvas 是纯黑/纯白，容易判反。
  final Brightness brightness;

  /// 标记 → 颜色。缺项不做兜底：缺了就该在开发期炸出来，而不是悄悄变黑。
  final Map<Slot, Color> colors;

  Color operator [](Slot s) => colors[s]!;

  bool get isLight => brightness == Brightness.light;
}

/// 深色 · 常规（默认）。
///
/// 所有取值都是黑白灰（R=G=B），没有一处色相：语义靠明度差与图形表达。
/// 这是「去掉色相」那版：同一语义只有一个值，历史残留（危险色两版红、
/// 就绪两版绿、琥珀强调、冷蓝底、品牌蓝抓手）全部收口到这里。
///
/// 2026-12-24 对比度收口：text2/3/4 原来分别是 A1/71/52，在卡片底（18）上
/// 6.9/3.6/2.3:1，到选中底（27）只剩 5.8/3.1/1.9:1——辅助字与单位字在选中行
/// 上实际读不清，也不满足正文 4.5:1。这里按「最差底色 = 选中底 27」重算：
/// B8/A8/90 分别是 7.5/6.1/4.7:1。分隔线/描边同理：lineStrong、accentLine
/// 抬到 3:1 以上，装饰性的 line 不动（它不是组件边界，见 docs/设计系统.md）。
///
/// 2026-12-31 柔和化（B 档，业主定）：旧底 09 起步比成熟深色应用的面板底（12–1E 一带）都黑一截，文字对比 18:1 过高刺眼。
/// 结构面整体抬到 17/1F/28/31/3A，文字 F0/C4/B4/A8（最差底 3A 上
/// text4 仍 4.78:1）；底抬高后 lineStrong/accentLine/scrollGrabIdle
/// 在最亮底跌破 3:1，alpha 同步抬到 66（3.24:1）。只改本表色值，
/// UI 实现与调用点不动（规范：换主题只改标记表）。
const Palette neutralDark = Palette(
  name: 'neutral-dark',
  brightness: Brightness.dark,
  colors: <Slot, Color>{
    // 结构面：柔和 B 档（见上方注释），纯灰 R=G=B。
    Slot.canvas: Color(0xFF171717),
    Slot.surface1: Color(0xFF1F1F1F),
    Slot.surface2: Color(0xFF282828),
    Slot.surface3: Color(0xFF313131),
    Slot.surface4: Color(0xFF3A3A3A),

    Slot.line: Color(0x12FFFFFF),
    Slot.lineStrong: Color(0x66FFFFFF),
    Slot.text1: Color(0xFFF0F0F0),
    Slot.text2: Color(0xFFC4C4C4),
    Slot.text3: Color(0xFFB4B4B4),
    Slot.text4: Color(0xFFA8A8A8),
    Slot.disabledText: Color(0xFFA8A8A8),

    Slot.accent: Color(0xFFFAFAFA),
    Slot.accent2: Color(0xFFFFFFFF),
    Slot.accentSoft: Color(0x14FFFFFF),
    Slot.accentLine: Color(0x66FFFFFF),
    Slot.onAccent: Color(0xFF0A0A0A),

    // 叠层：白 alpha 从 2% 到 22% 一共八档，之前仓库里散着
    // 04/05/06/08/0A/0D/0F/12/14/16/1A/1C/1F/22 十四个值，
    // 单看一处都对，一屏铺开就是「每条边都不一样」。
    Slot.veilFaint: Color(0x05FFFFFF),
    Slot.veilSoft: Color(0x08FFFFFF),
    Slot.veil: Color(0x0AFFFFFF),
    Slot.veilHover: Color(0x0FFFFFFF),
    Slot.veilStrong: Color(0x14FFFFFF),
    Slot.veilPress: Color(0x1CFFFFFF),
    Slot.veilFirm: Color(0x2EFFFFFF),
    Slot.outline: Color(0x60FFFFFF),
    Slot.focusRing: Color(0xB8FFFFFF),

    // 压图墨色：白 alpha 40% → 100%，原来有 4D/55/59/66/73/7A/7F/80/8C/99/A6/B3/B8/BB/CC/D9/E6/F2 十八个值。
    Slot.inkFaint: Color(0x66FFFFFF),
    Slot.inkSoft: Color(0x8CFFFFFF),
    Slot.ink: Color(0x99FFFFFF),
    Slot.inkStrong: Color(0xB8FFFFFF),
    Slot.inkHigh: Color(0xE6FFFFFF),
    Slot.inkMax: Color(0xFFFFFFFF),

    // 画面底：原来 080A0D / 0A0C0F / 0B0D10 / 0D1014 / 101318 / 11151B /
    // 15191F / 181D24 / 1A1F27 / 20252E 全是带蓝的「近黑」，各自偏 5–14 个色阶。
    Slot.mediaWell: Color(0xFF141414),
    Slot.mediaWellSoft: Color(0xCC141414),
    Slot.mediaWellFaint: Color(0x66141414),
    Slot.mediaScrimSoft: Color(0x990A0A0A),
    Slot.mediaScrim: Color(0xB30A0A0A),
    Slot.mediaScrimStrong: Color(0xF20A0A0A),
    Slot.mediaVeil: Color(0x0D0A0A0A),
    Slot.shadow: Color(0x66000000),
    Slot.shadowStrong: Color(0x99000000),
    Slot.shadowHeavy: Color(0xE6000000),

    // 语义：没有色相之后，区分靠明度 + 图形。
    // 危险 = 最亮（压过一切）；提醒 = 次亮；就绪 = 中灰；关注度 = 更暗一档。
    Slot.danger: Color(0xFFFFFFFF),
    Slot.dangerSurface: Color(0x1FFFFFFF),
    Slot.dangerLine: Color(0x8CFFFFFF),
    Slot.ok: Color(0xFFD0D0D0),
    Slot.okSurface: Color(0x1FFFFFFF),
    Slot.warn: Color(0xFFE0E0E0),
    Slot.info: Color(0xFFF0F0F0),
    Slot.infoSurface: Color(0x14FFFFFF),
    Slot.attention: Color(0xFFC0C0C0),
    Slot.favorite: Color(0xFFFFFFFF),

    // 纸张：原来 DEDDD8 / A9A8A2 是暖灰（纸的米色），去色相后保持同一明度。
    Slot.paper: Color(0xFFDEDEDE),
    Slot.paperInk: Color(0xFFA9A9A9),

    // 滚动条：原来是 Windows 11 强调蓝 4CC2FF 的四档透明度。去色相后
    // 仍是同一套明度梯度，只是基色换成白——四档只改透明度，不改色相。
    Slot.scrollGrab: Color(0xFFFFFFFF),
    Slot.scrollGrabIdle: Color(0x66FFFFFF),
    Slot.scrollGrabAwake: Color(0x8CFFFFFF),
    Slot.scrollGrabHover: Color(0xD9FFFFFF),
    Slot.scrollGrabDrag: Color(0xFFFFFFFF),
    Slot.scrollTrack: Color(0x14FFFFFF),
    Slot.scrollLine: Color(0xFFFFFFFF),
  },
);

/// 浅色 · 常规。
///
/// 不是把深色值反过来用：深底的「强调 = 最亮」在浅底会变成「看不见」，
/// 所以强调/文字/叠层/滚动条/语义色全部重新定值。分层方向也相反：
/// 深色是「越上层越亮」，浅色是「越上层越靠白、悬停越压深」。
///
/// 叠层（veil*）从白 alpha 换成黑 alpha，仍是 R=G=B。
/// 压在画面上的墨色（ink*）与画面底（media*）**不随主题变**：它们描述的是
/// 「照片上那层黑纱与白字」，跟界面底色无关，灯箱在浅色主题下也仍是暗场。
const Palette neutralLight = Palette(
  name: 'neutral-light',
  brightness: Brightness.light,
  colors: <Slot, Color>{
    // 结构面：页面 F4、侧栏 FA、卡片 FC，悬停/选中往下压。
    Slot.canvas: Color(0xFFF4F4F4),
    Slot.surface1: Color(0xFFFAFAFA),
    Slot.surface2: Color(0xFFFCFCFC),
    Slot.surface3: Color(0xFFECECEC),
    Slot.surface4: Color(0xFFE4E4E4),

    // 线：分隔线是装饰（8% 黑），lineStrong 承担「组件边界/滚动条」，
    // 44% 黑在卡片底上 3.2:1。
    Slot.line: Color(0x14000000),
    Slot.lineStrong: Color(0x70000000),
    Slot.text1: Color(0xFF1A1A1A),
    Slot.text2: Color(0xFF474747),
    Slot.text3: Color(0xFF565656),
    Slot.text4: Color(0xFF606060),
    Slot.disabledText: Color(0xFF606060),

    Slot.accent: Color(0xFF111111),
    Slot.accent2: Color(0xFF000000),
    Slot.accentSoft: Color(0x14000000),
    Slot.accentLine: Color(0x70000000),
    Slot.onAccent: Color(0xFFFFFFFF),

    Slot.veilFaint: Color(0x06000000),
    Slot.veilSoft: Color(0x0A000000),
    Slot.veil: Color(0x0F000000),
    Slot.veilHover: Color(0x14000000),
    Slot.veilStrong: Color(0x1F000000),
    Slot.veilPress: Color(0x29000000),
    Slot.veilFirm: Color(0x3D000000),
    Slot.outline: Color(0x70000000),
    Slot.focusRing: Color(0xA6000000),

    Slot.inkFaint: Color(0x66FFFFFF),
    Slot.inkSoft: Color(0x8CFFFFFF),
    Slot.ink: Color(0x99FFFFFF),
    Slot.inkStrong: Color(0xB8FFFFFF),
    Slot.inkHigh: Color(0xE6FFFFFF),
    Slot.inkMax: Color(0xFFFFFFFF),

    Slot.mediaWell: Color(0xFF101010),
    Slot.mediaWellSoft: Color(0xCC101010),
    Slot.mediaWellFaint: Color(0x66101010),
    Slot.mediaScrimSoft: Color(0x990A0A0A),
    Slot.mediaScrim: Color(0xB30A0A0A),
    Slot.mediaScrimStrong: Color(0xF20A0A0A),
    Slot.mediaVeil: Color(0x0D0A0A0A),
    // 浅底上的阴影要浅一档，否则卡片像贴了双面胶。
    Slot.shadow: Color(0x33000000),
    Slot.shadowStrong: Color(0x66000000),
    Slot.shadowHeavy: Color(0x99000000),

    // 语义：浅底上「危险 = 最深」，与正文同向，靠图标/文字区分（见报告）。
    Slot.danger: Color(0xFF1A1A1A),
    Slot.dangerSurface: Color(0x1F000000),
    Slot.dangerLine: Color(0x70000000),
    Slot.ok: Color(0xFF474747),
    Slot.okSurface: Color(0x1F000000),
    Slot.warn: Color(0xFF3A3A3A),
    Slot.info: Color(0xFF474747),
    Slot.infoSurface: Color(0x14000000),
    Slot.attention: Color(0xFF525252),
    Slot.favorite: Color(0xFF000000),

    // 纸张：浅色主题里纸不能比卡片还白，否则整块糊在一起。
    Slot.paper: Color(0xFFE6E6E6),
    Slot.paperInk: Color(0xFF8A8A8A),

    // 滚动条：黑 alpha。静止档 44% 黑，在卡片底上 3.2:1（ADR-0001 要求重定值）。
    Slot.scrollGrab: Color(0xFF000000),
    Slot.scrollGrabIdle: Color(0x70000000),
    Slot.scrollGrabAwake: Color(0x99000000),
    Slot.scrollGrabHover: Color(0xB3000000),
    Slot.scrollGrabDrag: Color(0xCC000000),
    Slot.scrollTrack: Color(0x14000000),
    Slot.scrollLine: Color(0xFF000000),
  },
);

/// 深色 · 高对比。
///
/// 底拉到纯黑，字拉到纯白；中间层只保留能区分层级的最小差。
/// 目标不是「更黑」，是让正文/次要字在**最亮的底（选中面 2C）**上仍有
/// 7:1 以上、非文本（描边、图标、滚动条）3:1 以上。全部 R=G=B。
///
/// 2026-12-31 审计强化（只改标记表）：line 3D→59（最亮底 3.06:1，
/// 分隔也可见）、lineStrong 8C→A6（6.84:1，组件边界承载形状）、
/// accentLine CC→E6（选中不只靠填充）、outline A6→CC；focusRing
/// 已是纯白到顶（2px+外偏移是组件规格，不在色值表里）；
/// disabledText 专属标记 B8（7.04:1，禁用仍可辨，GrayText 角色）。
const Palette highContrastDark = Palette(
  name: 'hc-dark',
  brightness: Brightness.dark,
  colors: <Slot, Color>{
    Slot.canvas: Color(0xFF000000),
    Slot.surface1: Color(0xFF0A0A0A),
    Slot.surface2: Color(0xFF141414),
    Slot.surface3: Color(0xFF202020),
    Slot.surface4: Color(0xFF2C2C2C),

    Slot.line: Color(0x59FFFFFF),
    Slot.lineStrong: Color(0xA6FFFFFF),
    Slot.text1: Color(0xFFFFFFFF),
    Slot.text2: Color(0xFFE6E6E6),
    Slot.text3: Color(0xFFC4C4C4),
    Slot.text4: Color(0xFFB8B8B8),
    Slot.disabledText: Color(0xFFB8B8B8),

    Slot.accent: Color(0xFFFFFFFF),
    Slot.accent2: Color(0xFFFFFFFF),
    Slot.accentSoft: Color(0x1FFFFFFF),
    Slot.accentLine: Color(0xE6FFFFFF),
    Slot.onAccent: Color(0xFF000000),

    Slot.veilFaint: Color(0x0AFFFFFF),
    Slot.veilSoft: Color(0x14FFFFFF),
    Slot.veil: Color(0x1FFFFFFF),
    Slot.veilHover: Color(0x2EFFFFFF),
    Slot.veilStrong: Color(0x3DFFFFFF),
    Slot.veilPress: Color(0x4DFFFFFF),
    Slot.veilFirm: Color(0x66FFFFFF),
    Slot.outline: Color(0xCCFFFFFF),
    Slot.focusRing: Color(0xFFFFFFFF),

    Slot.inkFaint: Color(0x66FFFFFF),
    Slot.inkSoft: Color(0x8CFFFFFF),
    Slot.ink: Color(0x99FFFFFF),
    Slot.inkStrong: Color(0xB8FFFFFF),
    Slot.inkHigh: Color(0xE6FFFFFF),
    Slot.inkMax: Color(0xFFFFFFFF),

    Slot.mediaWell: Color(0xFF101010),
    Slot.mediaWellSoft: Color(0xCC101010),
    Slot.mediaWellFaint: Color(0x66101010),
    Slot.mediaScrimSoft: Color(0x990A0A0A),
    Slot.mediaScrim: Color(0xB30A0A0A),
    Slot.mediaScrimStrong: Color(0xF20A0A0A),
    Slot.mediaVeil: Color(0x0D0A0A0A),
    Slot.shadow: Color(0x66000000),
    Slot.shadowStrong: Color(0x99000000),
    Slot.shadowHeavy: Color(0xE6000000),

    Slot.danger: Color(0xFFFFFFFF),
    Slot.dangerSurface: Color(0x3DFFFFFF),
    Slot.dangerLine: Color(0xCCFFFFFF),
    Slot.ok: Color(0xFFD8D8D8),
    Slot.okSurface: Color(0x2EFFFFFF),
    Slot.warn: Color(0xFFF0F0F0),
    Slot.info: Color(0xFFFFFFFF),
    Slot.infoSurface: Color(0x1FFFFFFF),
    Slot.attention: Color(0xFFC8C8C8),
    Slot.favorite: Color(0xFFFFFFFF),

    Slot.paper: Color(0xFFDEDEDE),
    Slot.paperInk: Color(0xFF808080),

    Slot.scrollGrab: Color(0xFFFFFFFF),
    Slot.scrollGrabIdle: Color(0x99FFFFFF),
    Slot.scrollGrabAwake: Color(0xCCFFFFFF),
    Slot.scrollGrabHover: Color(0xE6FFFFFF),
    Slot.scrollGrabDrag: Color(0xFFFFFFFF),
    Slot.scrollTrack: Color(0x26FFFFFF),
    Slot.scrollLine: Color(0xFFFFFFFF),
  },
);

/// 浅色 · 高对比。
///
/// 底拉到纯白，字拉到纯黑；卡片靠极浅灰分层，边界靠 60% 黑描边。
/// 正文在最深的选中面（D6）上 14.5:1，最弱的辅助字也有 7:1。
const Palette highContrastLight = Palette(
  name: 'hc-light',
  brightness: Brightness.light,
  colors: <Slot, Color>{
    Slot.canvas: Color(0xFFFFFFFF),
    Slot.surface1: Color(0xFFF4F4F4),
    Slot.surface2: Color(0xFFFAFAFA),
    Slot.surface3: Color(0xFFE6E6E6),
    Slot.surface4: Color(0xFFD6D6D6),

    Slot.line: Color(0x4D000000),
    Slot.lineStrong: Color(0x99000000),
    Slot.text1: Color(0xFF000000),
    Slot.text2: Color(0xFF1F1F1F),
    Slot.text3: Color(0xFF2E2E2E),
    Slot.text4: Color(0xFF3A3A3A),
    Slot.disabledText: Color(0xFF3A3A3A),

    Slot.accent: Color(0xFF000000),
    Slot.accent2: Color(0xFF000000),
    Slot.accentSoft: Color(0x24000000),
    Slot.accentLine: Color(0x99000000),
    Slot.onAccent: Color(0xFFFFFFFF),

    Slot.veilFaint: Color(0x08000000),
    Slot.veilSoft: Color(0x0D000000),
    Slot.veil: Color(0x14000000),
    Slot.veilHover: Color(0x1F000000),
    Slot.veilStrong: Color(0x2E000000),
    Slot.veilPress: Color(0x3D000000),
    Slot.veilFirm: Color(0x52000000),
    Slot.outline: Color(0x99000000),
    Slot.focusRing: Color(0xFF000000),

    Slot.inkFaint: Color(0x66FFFFFF),
    Slot.inkSoft: Color(0x8CFFFFFF),
    Slot.ink: Color(0x99FFFFFF),
    Slot.inkStrong: Color(0xB8FFFFFF),
    Slot.inkHigh: Color(0xE6FFFFFF),
    Slot.inkMax: Color(0xFFFFFFFF),

    Slot.mediaWell: Color(0xFF101010),
    Slot.mediaWellSoft: Color(0xCC101010),
    Slot.mediaWellFaint: Color(0x66101010),
    Slot.mediaScrimSoft: Color(0x990A0A0A),
    Slot.mediaScrim: Color(0xB30A0A0A),
    Slot.mediaScrimStrong: Color(0xF20A0A0A),
    Slot.mediaVeil: Color(0x0D0A0A0A),
    Slot.shadow: Color(0x40000000),
    Slot.shadowStrong: Color(0x73000000),
    Slot.shadowHeavy: Color(0xA6000000),

    Slot.danger: Color(0xFF000000),
    Slot.dangerSurface: Color(0x1F000000),
    Slot.dangerLine: Color(0x99000000),
    Slot.ok: Color(0xFF2E2E2E),
    Slot.okSurface: Color(0x1F000000),
    Slot.warn: Color(0xFF1A1A1A),
    Slot.info: Color(0xFF262626),
    Slot.infoSurface: Color(0x14000000),
    Slot.attention: Color(0xFF3A3A3A),
    Slot.favorite: Color(0xFF000000),

    Slot.paper: Color(0xFFE0E0E0),
    Slot.paperInk: Color(0xFF4D4D4D),

    Slot.scrollGrab: Color(0xFF000000),
    Slot.scrollGrabIdle: Color(0x99000000),
    Slot.scrollGrabAwake: Color(0xCC000000),
    Slot.scrollGrabHover: Color(0xE6000000),
    Slot.scrollGrabDrag: Color(0xFF000000),
    Slot.scrollTrack: Color(0x26000000),
    Slot.scrollLine: Color(0xFF000000),
  },
);

/// 主题选择器：五档，但只有四张表。
///
/// 「跟随系统」不产生第五套配色——它按系统明暗落到深/浅常规档，按系统的
/// 高对比开关落到高对比档（高对比优先于明暗：系统开了高对比，就先用高对比）。
enum ThemeChoice {
  system('跟随系统'),
  dark('深色'),
  light('浅色'),
  darkHighContrast('深色高对比'),
  lightHighContrast('浅色高对比');

  const ThemeChoice(this.label);

  /// 选择器上显示的名字。
  final String label;

  /// 落盘用的稳定 id（改文案不影响存档）。
  String get id => switch (this) {
        ThemeChoice.system => 'system',
        ThemeChoice.dark => 'dark',
        ThemeChoice.light => 'light',
        ThemeChoice.darkHighContrast => 'dark-hc',
        ThemeChoice.lightHighContrast => 'light-hc',
      };

  static ThemeChoice fromId(String? id) {
    for (final c in ThemeChoice.values) {
      if (c.id == id) return c;
    }
    return ThemeChoice.system;
  }
}

/// 把「选择器 + 系统状态」解成具体的一张表。
Palette resolvePalette(
  ThemeChoice choice, {
  required Brightness systemBrightness,
  required bool systemHighContrast,
}) {
  switch (choice) {
    case ThemeChoice.dark:
      return neutralDark;
    case ThemeChoice.light:
      return neutralLight;
    case ThemeChoice.darkHighContrast:
      return highContrastDark;
    case ThemeChoice.lightHighContrast:
      return highContrastLight;
    case ThemeChoice.system:
      final light = systemBrightness == Brightness.light;
      if (systemHighContrast) {
        return light ? highContrastLight : highContrastDark;
      }
      return light ? neutralLight : neutralDark;
  }
}

/// 应用当前生效的主题。
///
/// 只有主题层和截图工具会写它；业务代码只读 [slot]（或经由 `Pal.xxx`）。
Palette activePalette = neutralDark;

/// 取当前主题下某个标记的颜色。
Color slot(Slot s) => activePalette[s];
