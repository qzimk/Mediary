// MED-IARY CONTRACT
// 职责：维护 tokens.dart 已声明的公开接口及其现有单一职责。
// 边界：只放设计令牌与通用视觉原语，不承载业务状态或文件访问。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

import 'palette.dart';

/// ------------------------------------------------------------
/// 设计令牌：只放「会被反复用到、且必须一致」的那几个数。
///
/// 为什么值得单独一层：这个项目在细节上最容易失控的不是配色，而是
/// 随手写出来的 7 / 11 / 13 / 18 —— 它们在单张卡片上看不出来，铺满
/// 一屏就会显脏。间距、圆角、动效、焦点环各收敛成一份，新代码只许
/// 从这里取值，改一次全局生效。
///
/// 依据成熟产品的全局 token 表与
/// 间距与动效约定）的做法：色板与字阶仍在 theme.dart（Pal / Tx），
/// 这里补它没覆盖的三类。
/// ------------------------------------------------------------

/// 间距标尺：直接照 Figma 参考工程的 `--space-*`。
///
/// 4 / 8 / 12 / 16 / 20 / 24 / 32 / 40 / 48 / 64 —— 这不是"随手取的整数"，
/// 而是那条稿子从 4 起步、以 4 递增的完整梯子。以前这里缺 20 与 40/48/64，
/// 结果缺档的地方就被 18、22、44 这样的手写值填上了：单看一处没错，一屏
/// 铺开就是"每条边都不一样"。
class Insets {
  const Insets._();
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double x2l = 24;
  static const double x3l = 32;
  static const double x4l = 40;
  static const double x5l = 48;
  static const double x6l = 64;

  /// 页面左右留白：Figma 的内容区是 24，卡片网格也算在里边。
  static const double gutter = x2l;
  /// 页面底部的余白：比顶部的密，内容才不会「悬在半空」。
  static const double gutterBottom = x5l;

  /// 行内最小间隔：一句话与紧跟其后的 i 标之间。
  ///
  /// 这一档不在 4 的标尺上，也不该在：它由「字面右缘到圆边」的视觉缝决定，
  /// 跟栅格无关。收口前仓库里有两个字面量——行标题 5、分组标题 6；取较大的
  /// 6 是因为 5 在 12.5px 的行标题上圆边会蹭到字，6 在两档字号上都留得住一线缝。
  static const double inline = 6;

  /// 边界退让（2026-12-29 业主定）：控件行贴着内容边界（网格/列表第一行）
  /// 时，下边距至少退让这一档，不许胶囊/按钮与内容只隔一线。相邻两条
  /// 控件行之间的间隔只算一次（[barGap]，上下行各担一半），不许两行
  /// 各自带满边距叠加成双倍空洞。见 docs/设计系统.md §3。
  static const double boundaryRetreat = md;

  /// 相邻控件行（筛选条件行 / 类型胶囊行等）之间的总间隔。
  static const double barGap = sm;
}

/// 显示比例的统一标尺（2026-12-29 业主定：比例逻辑乱、大的太大小的太小）。
///
/// 三条轴只许各管一件事，不许互相冒充：
/// 1. 系统显示缩放（Windows DPI / macOS 缩放）：系统给多少是多少，
///    Flutter 逻辑像素自动跟随，应用不另算、不补偿；
/// 2. 界面比例 [ui]：用户在设置「展示」里选的整界面倍率，在 main 的
///    builder 一处统一缩放（逻辑尺寸除以倍率、dpr 乘倍率），
///    所有界面（含弹窗菜单）同倍率，不逐控件乘；
/// 3. 视图密度 [density]：只改文件板块一屏铺多少（列宽/行高），
///    不改字号、不改控件尺寸。
/// 界面比例三档（2026-12-30 业主定）：小 100% 默认、中 140%、大 175%
/// （老年友好）。大档越过常用 150%，向 WCAG 文字放大 200% 靠；代价是
/// 1080p 窗口逻辑宽约 1097，右栏按窄窗规则收起，先保字和主区可读。
/// 13 号正文在中/大档等效 18.2/22.75，32 高控件等效 44.8/56。密度约 ±13%
/// （0.88 与 1.14 近互倒数）。所有消费方只读这里，不许再写自己的倍率表。
class DisplayScale {
  const DisplayScale._();

  /// 界面比例档位：小 / 中 / 大（设置「展示 · 界面比例」）。
  static const List<double> ui = [1.0, 1.4, 1.75];

  /// 视图密度档位：0 紧凑 / 1 标准 / 2 宽松。
  static const List<double> density = [0.88, 1.0, 1.14];

  /// 把存档/外部给的界面比例夹回合法档位（取最近档）。
  /// 旧大档 150% 必须迁到新大档；它与中/大等距，纯最近会误降中档。
  static double clampUi(double v) => v == 1.5
      ? 1.75
      : ui.reduce((a, b) => (v - a).abs() <= (v - b).abs() ? a : b);
}

/// 常驻界面骨架（工具栏、状态栏、面板标题行）里那些既不是控件、也不是排版的尺寸。
class Chrome {
  const Chrome._();

  /// 解释入口（i 标）的视觉直径。硬约束：任何父级都不得改它（UI 规则 §2.4.1）。
  static const double infoDot = 14;

  /// 同一颗 i 标的命中区：视觉仍是 [infoDot]，命中区靠 HitTest 放大，不占布局。
  static const double infoDotHit = 24;
}

/// 浮层（菜单、i 标说明、提示条）的公共约束。
///
/// 名字不叫 `Overlay`：那个名字被 Flutter 的 `Overlay` 控件占着，同文件里
/// 同时 import `material.dart` 与这里就会变成二义引用。语义不变，只差个后缀。
class OverlayStyle {
  const OverlayStyle._();

  /// 说明浮层的宽度上限：再宽就读不成「一行一句」。
  static const double infoMaxWidth = 280;
}

/// 可滚视图右侧的滚动区预留（R21）。
///
/// 以前文件视图只留页面留白 20：滚动条是浮层，画在右缘 24 命中区里，
/// 那条 18 宽的横线会和最后一列卡片的右缘压在一起，看起来「内容被挤到
/// 滚动条下面」。这里把「内容要让出的宽度」单独定成一个数，页面留白
/// 照旧 20，内容右缘再让 12，滚动条就整体落在空白里。
class ScrollGutter {
  const ScrollGutter._();
  /// 旧口径内容让位宽度，已废止（滚动条在视口外），保留防旧引用断裂。
  @Deprecated('滚动条已在视口外，内容不再让位')
  static const double visual = 12;
  /// 滚动条的命中区宽度（独立轨道，右缘留 2px）。
  static const double hit = 24;
}

/// 行高节奏（照 Figma 的 .section-label / .document-row / .collection-row）。
///
/// 这些不是「随手一个像素」，而是三种密度层次：目录行最矮（28），
/// 内容行居中（104），视觉行最松（144）。一张屏上同时出现这三档，
/// 疏密才有节奏；全是 40 或全是 80 就会读成一堆等价的盒子。
class Rows {
  const Rows._();
  /// 分组标签 / 侧栏目录项
  static const double section = 28;
  /// 紧凑列表行（文件名 + 路径）。与列表视图紧凑档同高：48。
  static const double compact = 48;
  /// 列表视图里的单行文件
  static const double list = 56;
  /// 文档行：左侧一张纸，右侧两列元数据
  static const double doc = 104;
  /// 集合行：小封面 + 名字 + 规则 + 计数
  static const double collection = 104;
  /// 首页媒体带
  static const double strip = 218;
  /// 底部播放坞（留档，尚未启用）
  static const double dock = 64;
}

/// 圆角：按「角色」分，而不是按数值分。
///
/// 2026-12-04 改版：之前整站只有一个 13/12，所有东西——卡片、按钮、输入框、
/// 侧栏行、面板——都是同一个圆角。单看一个组件没问题，铺满一屏就成了
/// 「所有东西都被同一把圆角刀切过」，这是 AI 生成界面最典型的痕迹之一。
///
/// 成熟媒体库与照片墙的共同点不是某个数值，
/// 而是**层级**：容器最大、卡片中等、控件最小、标签是胶囊。同一个屏幕上
/// 有 2–3 个不同量级的圆角，眼睛才能分出「这是一块面」还是「这是一个钮」。
class Radii {
  const Radii._();

  /// 卡片（网格 / 列表行 / 集合封面）：中号，贴着图片走（Figma `--radius-media`）
  static const double card = 6;
  /// 媒体区：Figma 里叫 `media`，与卡片同值
  static const double media = 6;
  /// 卡片内的媒体区：与外框同值，靠 ClipRRect 直接裁画面，不再内缩 1px
  static const double cardInner = 6;
  /// 大面板（信息面板、设置分区、浮层菜单）：比卡片明显大（Figma `--radius-menu`）
  static const double panel = 12;
  /// 菜单 / 浮层：Figma `--radius-menu`
  static const double menu = 12;
  /// 可点的小方块：工具按钮、图标按钮。
  ///
  /// 6 → 7（2026-12-07，照 Figma 的 `--radius-control`）：卡片 6、控件 7、
  /// 面板 12 是三个不同量级。之前控件和卡片同为 6，一屏里就只剩「卡片圆角」
  /// 和「胶囊」两种，按钮被读成卡片的碎片，而不是压在卡片上的钮。
  static const double control = 7;
  /// 输入框 / 搜索框：和控件同档，因为它承载文字
  static const double field = 7;
  /// 压在画面上的文字标签：胶囊（取足够大的值，视觉上等于全圆角）
  static const double pill = 999;
  /// 浮层 / 菜单 / 面板
  static const double sheet = 12;
  /// 小徽章、缩略图内角、列表行里的小方块。
  ///
  /// 为什么它不能复用 [control]：8 用在 20–24px 的小元素上会显得「太圆」，
  /// 小方块被圆角吃掉边角后形状会糊。4 才是这一档的正确值。
  static const double chip = 4;
  /// 像素级细节（进度条、指示点、刻度）：这一档不是在表达风格，
  /// 是在消除 1–2px 直角带来的锯齿。永远不要把它用到大于 8px 的形状上。
  static const double dot = 2;

  /// 描边策略（写在这里是为了让「别再随手加线框」有个引用点）：
  ///
  /// 1. **常态不要描边**。表面之间用底色差（bg1/bg2/bg3）分层，不用 1px 半透明线。
  ///    每条线都在说「我是一个组件」，一屏几十条就变成了栅格纸。
  /// 2. **描边只表达状态**：选中、聚焦、拖放目标、校验失败。
  /// 3. **需要轮廓又不想画线时**，用一层比背景亮 4–6% 的填充，或 hover 时抬升
  ///    （位移 + 阴影），这两招以填充为主。
  /// 4. 输入框是唯一允许常态 1px 内描边的元素，且只在 focus 时变亮。
}

/// 描边宽度：状态环 2，其余 1。
class Strokes {
  const Strokes._();
  static const double hairline = 1;
  static const double state = 2;
}

/// 动效：只留四档，按「用户在等信息」还是「用户在看反馈」来选。
///
/// 2026-12-04 补一轮曲线。之前的曲线只有 `easeOutCubic` / `easeOut`，问题是
/// **同一套曲线用在所有动作上**：侧栏宽度变化、面板滑入、Toast 弹出、按钮按下，
/// 全是一个味道——匀速感强、开头不够快、结尾不够稳。按成熟动效规范，拆成三种语义：
///
/// * `standard`（进/出对称，cubic-bezier(.2,0,0,1)）：界面上绝大多数位移动画。
/// * `decelerate`（一步到位再滑停，cubic-bezier(.05,.7,.1,1)）：元素**出现**时用，
///   开头快、结尾慢，读起来是「它来了」而不是「它挪过来了」。
/// * `accelerate`（cubic-bezier(.3,0,.8,.15)）：元素**离场**时用，短而果断。
///
/// 时长也分了三档，但对外仍保留 `hoverIn/hoverOut/overlay/reveal` 这些语义名，
/// 旧调用点不用改。
class Motion {
  const Motion._();

  /// 悬停进：快，因为鼠标掠过是高频动作（Figma `--transition-fast: 120ms`）
  static const Duration hoverIn = Duration(milliseconds: 120);
  /// 悬停出：同一档，避免阴影拖尾
  static const Duration hoverOut = Duration(milliseconds: 110);
  /// 覆盖层（名字层、角标、选中圈）淡入淡出
  static const Duration overlay = Duration(milliseconds: 120);
  /// 新批次入场：Figma `--motion-enter: 220ms`
  static const Duration reveal = Duration(milliseconds: 220);
  /// 错峰步长：Figma `--motion-stagger: 34ms`
  ///
  /// 12-07 改口径：只给**前 4 个**做错峰（Figma 的 stagger 34ms + 只错首屏）。
  /// 之前是「seed % 5 × 16」，看起来是封顶的，其实是按哈希随机挑 0–4 档，
  /// 长列表里每一屏都在重播这套梯子，最后一张永远晚 64ms 落位；
  /// 改成「按下标错峰、超过第 4 个不再等」之后，列表尾部是齐的。
  static const Duration stagger = Duration(milliseconds: 34);
  /// 参与错峰的最大个数。
  static const int staggerMax = 4;
  /// 一批新内容被视为「刚落地」的时间窗
  static const Duration batch = Duration(milliseconds: 380);
  /// Tooltip 延迟
  static const Duration hint = Duration(milliseconds: 420);

  /// 轻反馈：按钮按下、chip 切换（Figma `--transition-menu: 70ms`）
  static const Duration tap = Duration(milliseconds: 70);
  /// 结构变化：侧栏折叠、栅格列数变化（Figma `--transition-layout: 210ms`）
  static const Duration layout = Duration(milliseconds: 210);
  /// 大面积覆盖层：全屏预览、抽屉（Figma `--transition-preview: 260ms`）
  static const Duration sheet = Duration(milliseconds: 260);

  static const Curve enter = Curves.easeOutCubic;
  static const Curve leave = Curves.easeOut;

  /// 对称位移：侧栏宽度、面板位置
  static const Curve standard = Cubic(0.2, 0.0, 0.0, 1.0);
  /// 出现：开头就快，末段滑停
  static const Curve decelerate = Cubic(0.05, 0.7, 0.1, 1.0);
  /// 离场：干脆收走，不拖泥带水
  static const Curve accelerate = Cubic(0.3, 0.0, 0.8, 0.15);

  /// 按下时的缩放：足够小才不会"弹"，0.98 在 32px 按钮上约等于 0.6px。
  static const double pressScale = 0.97;
}

/// 悬停抬升：位移 + 阴影，两者一起给才有「离纸面近一点」的感觉。
class Elevation {
  const Elevation._();
  static const double hoverLift = 2;
  static const double hoverBlur = 14;
  static const double hoverShadowAlpha = 0.55;
}

/// 焦点环：键盘用户唯一能看见的落点。鼠标点选不显示（focus-visible 语义）。
class FocusRing {
  const FocusRing._();
  /// 取值来自当前主题的 [Slot.focusRing]，这里不写字面量。
  static Color get color => slot(Slot.focusRing);
  static const double width = 1.6;
  static const double offset = 2;
}