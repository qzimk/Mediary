---
doc: spec
status: active
drafted: 2026-12-18
reviewed: 2026-12-24
review_scope: 新增 §2.4 R25 / §2.4.1 / §3.8，逐处核对代码（`InfoDot` 实现与 19 个调用点、`subtitle: ''` 7 处、提示性文案扫描）；其余章节未复核
verified_commit: af41c13
supersedes: []
superseded_by: null
---

# Mediary UI 全量规则与违规清单

> 阶段：**只读盘点**（未改 `app/lib`、未跑构建）。
> 快照时间：2026-12-18。工作区里 `app/lib` 正被另一条线修改（`git status` 有 30+ 个 M，含 `toolbar.dart` 的 `MM`），
> 所以下面的行号是**该时刻**的位置；重跑一遍统计脚本即可刷新。
>
> 已经落地（工作区里，不是本文档要求的）的三处，正好是用户抓到的三个同源问题：
> 工具栏回退键槽位改为条件出现（`toolbar.dart` 的 `if (lib.canGoBack)`）、
> 搜索框抽出 `FieldBox`/`FieldInput`（`common.dart`）、折叠轨用 `Stack + Positioned` 让装饰竖条不参与居中（`sidebar.dart`）。
> 本文档的作用是**把这三处的解法变成规则和 token，而不是三个特例**。

---

## 0. 结论先说

| 指标 | 数量 |
| --- | --- |
| UI 层（`src/app` + `src/ui`）样式字面量**去重到行** | **1,651 行 / 32 个文件** |
| 按类别计（同一行可命中多类） | 间距尺寸 1,092 · 字体 528 · 颜色 328 · 动效 67 · 光标 29 · 圆角 9 · 描边 2 |
| 落在现有标尺上的「纯数值」可机械替换 | **约 542 处**（EdgeInsets 225 + SizedBox 130 + fontSize 177 + 圆角 9 + 描边宽度 1） |
| 不在标尺上、需要看视觉才能定的 | **约 299 处**（EdgeInsets 29 + SizedBox 191 + fontSize 22 + Duration 57） |
| 颜色字面量 | **328 处 / 104 个不同值**，其中非中性色 **63 处 / 13 个色相** |
| 字号 | 10px 用了 **93 次**，12px 54 次，**11px 10 次**（不在六档标尺上），还有 7.5 / 8 / 8.5 / 9 / 17 |
| 控件高度 | 同一个「按钮/输入」角色上出现 **10 档**：23/24/26/27/28/30/31/32/34/38 |
| 定义了但**零引用**的 token | **29 个**（含整个 `Fw.*`、整个 `FocusRing.*`、`Elevation.*`，以及 `FontStack.resolve` 从未被调用） |
| `设计系统.md` 与代码不一致 | **11 处**（值过时，或描述的规则代码里已经反过来） |

**分 7 批**，前两批是机械替换（批 1 纯数值、批 2 组件尺寸单一来源），中间三批要逐屏看视觉（颜色、描边、字重），
最后两批是光标与文档/死 token 收口。**第一批约 542 处、覆盖 32 个文件**，可以用一个脚本生成 diff + 一条断言兜底。

**不建议引入第三方主题库。** 现有 `Pal/Tx + Insets/Radii/Strokes/Motion` 已经把 80% 覆盖住了，
缺的是三组小 token（字号标尺、白色 alpha 阶梯、控件尺寸族）和一条「字重真的被解析」的接线，不是一套新框架。

### 0.1 决定记录（用户拍板）

| 编号 | 决定 | 落地批次 |
| --- | --- | --- |
| **D1** | **A**：只加字号标量（10/12/13/15/18/24，值不变），不动层级、不整段换 `Tx.*` | 批 1 |
| **D2** | **A**：琥珀 `E8B473` 全删，转 `State.warn`/中性；同一状态语义只允许一个值 | 批 3 |
| **D3** | **A**：控件高度收敛为 **24 / 28 / 32 / 38** 四档 | 批 2 |
| **D4** | **C**：`KindArtwork` 改单色中性面，但保留「类型图标 + 扩展名文字」两处信息（图标来源已核实，见 §3.7） | 批 3 |
| **D5** | **改口径**：第一批**全部改回默认光标**；原白名单经复核作废，**清零**；另出「缺 hover 态」清单（§3.5） | 批 6 |
| **D6** | **B**：列表底部 48 / 页面底部 64；**新增 R21：可滚视图右侧统一预留滚动区** | 批 2 |
| **D7** | 集合卡有 **4 种拼法全合规**（L0 2×2 / L1 左大右三 / L2 上宽下窄 2×2 / L3 上三小下一大）——**已作废（2026-12-23）**：最终 2 种拼法（`% 2`），见 §10.3 | 批 2 |
| **D8** | **七档比例**，且**本节不改视图**（种类/排序/列数/骨架一律不动，只统一口径与上下限） | 批 2 |
| **D9** | 末行剩 1–2 张**留白**，保持列宽、不拉满 | 批 2 |
| **D10** | **F1 解冻**：`aspect` 统一为 `w/h`；行式固定行高、宽度按比例收缩；七个尺寸常量零改动 | 批 2 |
| **D11** | **提示性文字默认不放；实在要放收进 i 标**（业主 2026-12-24，条款见 §2.4 R25，i 标规格见 §2.4.1） | 未排期（规则先行，现状登记在 §3.8） |

---

## 1. 现有 token 体系盘点

### 1.1 定义位置（5 处，不是 1 处）

| 位置 | 内容 | 备注 |
| --- | --- | --- |
| `app/lib/src/theme.dart` `Pal` | 20 个颜色 | 注释称「全部对齐 zinc」，实际仍有 4 个冷蓝残值 |
| `theme.dart` `Tx` | 12 个文字样式 | 字阶 10/12/13/15/18/24 |
| `theme.dart` `Fw` / `FontStack` | 字重语义 + 落档解析 | **`FontStack.resolve` 零调用** |
| `app/lib/src/design/tokens.dart` `Insets` | xxs…x6l 共 11 档 + `gutter`/`gutterBottom` | 后两个零引用且与页面规则冲突 |
| `tokens.dart` `Rows` | 7 档行高 | 4 档零引用 |
| `tokens.dart` `Radii` | 11 个角色圆角 | 覆盖最好的一类，硬编码只剩 9 处 |
| `tokens.dart` `Strokes` / `Elevation` / `FocusRing` | 1/2、悬停抬升、焦点环 | `Elevation` 与 `FocusRing` **全部零引用** |
| `tokens.dart` `Motion` | 10 个时长 + 3 条曲线 + pressScale | 6 个时长零引用 |
| `app/lib/src/design/placeholder.dart` | 三档中性面 + `placeholderTone` | 与 `Pal.bg1/bg2/bg3` 对齐，规则已落地 |
| `app/lib/src/app/shell.dart` | `kStatusBarHeight` / `kSelectionBarHeight` / `kNoticeMaxWidth` / `kInspector*W` | 尺寸真值散落在组件文件里 |
| `app/lib/src/ui/common.dart` | `kFieldHeight` / `kFieldPadX` / `kFieldFontSize` / `kFieldIconSize` | 同上，`FieldBox` 的新常量 |
| `app/lib/src/app/toolbar.dart` `_ViewGlyph` | 图标画布 15 / 呈现 13 / 圆角 1.1 | 手绘图标私有常量，可接受但要标注 |

> 结论：token 不是「一个文件」，而是「一个文件 + 四个组件文件里的 k 常量」。
> 这不是错，但**没有登记表**，所以 `FieldBox` 的 32 和 `ToolButton` 的 32 是两份真值，改一处另一处不知道。

### 1.2 覆盖判断

| 类别 | 有 token | 实际覆盖率 | 判断 |
| --- | --- | --- | --- |
| 颜色（表面/文字） | `Pal` | 高（`Pal.accent` 152 次、`Pal.text4` 92 次） | 骨架够用，缺「白色 alpha 阶梯」与「状态色」语义 |
| 颜色（压图文字） | 无 | 低（25 个不同白 alpha：`14FF` 20 次、`0AFF` 18 次、`E6FF` 16 次…） | **缺一组 `Ink.*`** |
| 字号 | `Tx` 13 个 | 中（`fontSize:` 字面量 213 处绕过了 Tx） | **缺标量标尺**，否则「只想改字号」就得整段换样式 |
| 字重 | `Fw` + `FontStack.resolve` | **0** | 未接线；但接上**零视觉变化**（引擎已在做同一匹配，见 1.4 更正），真问题是缺 500/600 字重文件 |
| 间距 | `Insets` | 高（`Insets.sm` 41 次） | 够用；`gutter/gutterBottom` 是错的两个 |
| 行高 | `Rows` | 低（`Rows.section` 仅 2 处） | 侧栏 31/34/56 全是字面量 |
| 圆角 | `Radii` | **很高**（硬编码剩 9 处） | 这一类可以做范本：说明「按角色命名」是有效的 |
| 描边宽度 | `Strokes` | 低（64 处 `Border.all/BorderSide`，只有 2 处带宽度 token） | 默认 1.0 悄悄生效，且违反「常态不描边」 |
| 动效 | `Motion` | 中（8 处使用；57 个 Duration 不在标尺上，多在滚动/IO，属另一套时序） | 设计动效够用；交互时序不该混进来 |
| 组件尺寸 | 无（散落 k 常量） | 低 | **主要缺口，也是三个 bug 的根** |

### 1.3 缺口：还没有 token 的语义

1. **压图墨水阶梯**：白 alpha 25 档（`0x14/0x0A/0x08/0x0F/0x66/0xCC/0x1A/0x2E/0x12/0x1F/0xD9/0x33/0xB3/0x8C/0xF2/0x4D/0x73/0x59/0x26/0x99/0x0D/0xA6/0xB8…`）。
   需要 `Ink.strong/medium/dim/faint/scrim/veil` 5～6 档。
2. **状态色语义**：现在只有 `Pal.danger` / `Pal.green` / `Pal.heart`，而 UI 里另有
   琥珀 `E8B473`（= 提示/不符/引用条/CSV 表头）、蓝 `8EC7FF`（= 能力/自动标签/语法/演示来源）、
   红 `E08585`/`E0776B`（= 校验失败，两档）、绿 `6FD08C`、橙 `E8A05A`、黄 `D9A85C`、青 `7CFFB2`。
   需要 `State.ok/warn/error/info` 四个语义槽，各自只有「填充 8% / 边线 55% / 文字 100%」三档。
3. **字号标尺（标量）**：`FontSizes.xs/sm/base/md/lg/xl`，供「只改字号」的调用点使用。
4. **控件尺寸族**：`Control.xs/sm/md/lg`（24/28/32/38）+ `Chrome.railWidth/collapsedWidth/toolbarRowHeight`。
5. **图标尺寸族**：13/14/15/16/17/22/26/46 全在裸写；Material 字形 ~80% 名义值，所以「视觉等大」需要一张对照表。
6. **浮层几何**：`0xF2212124`、`Bg` blur 24 / offset 8、菜单宽 210/240/286/292/312 都是字面量，缺 `Overlay.*`。
7. **i 标（R25 新增）**：尺寸 14、命中区、浮层宽上限 280、与相邻文字的间距，四个都还是字面量；取值与来源见 §2.4.1（这一行只是索引，不在两处写数值）。

### 1.4 名存实亡（定义了没人用 / 两套真值 / 近似值并存）
**零引用（29 个 + 1 个函数）**：

- `Fw.regular` / `Fw.medium` / `Fw.semi` / `Fw.bold` / `Fw.emphasis` / `Fw.strong`
- `FontStack.resolve`（**从未被调用**；但见下方更正：接上它**像素零变化**，引擎本来就在做同一套匹配）
- `FocusRing.color` / `FocusRing.width` / `FocusRing.offset`（键盘焦点环根本没有画）
- `Elevation.hoverLift` / `hoverBlur` / `hoverShadowAlpha`（悬停抬升已改成「不抬升」，token 留着但没人用）
- `Motion.enter` / `leave` / `stagger` / `staggerMax` / `batch` / `hint` / `sheet`
- `Rows.doc` / `Rows.list` / `Rows.dock`
- `Insets.gutter`（24）/ `Insets.gutterBottom`（48）/ `Insets.x4l`（40）
- `Radii.menu` / `Radii.media`
- `Tx.display` / `Tx.h3`

**更正（2026-12-18 复核）：字重这条不是「代码没接」，是「文件不够」。**

- `app/pubspec.yaml` 只注册了两个静态字重：`NotoSansSC-Regular.otf` = 400、`NotoSansSC-Bold.otf` = 700（`FontStack.shipped = [400, 700]`）。
- Flutter 引擎对缺失字重的匹配规则与 `FontStack.resolve` **完全一致**（≤500 往轻找、>500 往重找）。
  也就是说：现在 `w500` 已经渲染成 400、`w600` 已经渲染成 700 —— 这正是注释里描述的现象，但它**早已由引擎完成**。
- 因此 **把 `resolve()` 接上，像素零变化**。它今天只是一份「把引擎隐含行为写成显式代码」的文档，不是修复；
  它的价值在将来：换可变字面 / 加字重文件时，落档决策集中在一行 `shipped` 里。
- **真正会让字变粗的是补字重文件**（静态 Medium/SemiBold，或换可变字面）。这一步的可见变化与风险见 §2.3 R10。

**两套真值**：

| 语义 | A | B | 影响 |
| --- | --- | --- | --- |
| 页面左右留白 | `Insets.xl` = 20（规则、实际页面都用它） | `Insets.gutter` = 24（定义了、零引用） | 下一个人会照着名字选错 |
| 页面底部 | `Insets.x6l` = 64（home/settings/month_grid） | `Insets.x5l` = 48（`gallery_view.dart:201`、`virtual_grid.dart:727`） | 同一条滚动，底部留白 16px 差 |
| 危险色 | `Pal.danger` = `EF4444` | 设置页 `settings.dart:762/765` 用 `E0776B` | 同一语义两档红 |
| 失败/校验色 | `Pal.danger` | `E08585` 在 `batch_meta` 9 处、`meta_editor` 2 处、`settings` 1 处 | 同上 |
| 就绪绿 | `Pal.green` = `84A98C` | `6FD08C`（`status_bar.dart:79`、`settings.dart:1182`） | 同上 |
| 强调色 | `Pal.accent` = 白（文档已宣布琥珀退役） | `E8B473` 仍活 **10 处** | 视觉上还能看到旧品牌色 |
| 搜索框 / 输入框高度 | `kFieldHeight` = 32 | `batch_meta.dart:526` 27、`meta_editor.dart` 自有 `_FieldBox`、`collections.dart:321` padding 10/10 | 输入控件高度 4 套 |
| 控件高度 | `ToolButton` 32 | `_ViewButton` 28、`_NavIcon` 32、`_NavItem` 31、`_DensityButton` 34、`_FilterChip` 23、`filter_chips` 清除钮 30 | 10 档 |

**近似值（同义不同数）**：

- 标题字号 15（`toolbar.dart:79`）/ 15（`Tx.h2`）/ 15（`sidebar` 品牌名）/ 14（注释里写的目标值）
- 侧栏行高 31 / 34 / 28（`Rows.section`）/ 56（轨道首行）
- 侧栏横内边距 9 / 10 / 12 / 14 / 22（`_RecentModes`）/ 26（旧第二行）
- 卡片内边距 10 / 11 / 12 / 13 / 14
- 浮层圆角 7（`TooltipTheme` 手写）/ `Radii.control`(7) / `Radii.field`(7) / `Radii.sheet`(12) —— 前三个同值不同名

---

## 2. 规则集（可执行条款）

编号规则：**R** = 视觉/交互规则，**T** = 能变成 token 的，**A** = 能变成断言的。
每条都要么指向一个 token，要么指向一条可自动检查的条件；两条都给不出，就不算规则。

### 2.1 结构

- **R1 提示只有一条通道**：右下角、`Insets.xl` 贴右、底部压在 `kStatusBarHeight`（+ 选中时 `kSelectionBarHeight`）之上，
  最大宽 `kNoticeMaxWidth`。**T**：`kNoticeMaxWidth` / 两个 bar 高度已在 `shell.dart`，应上收为 `Chrome.*`。
  **A**：Toast 与询问卡的 `bottom` 只能来自这两个常量之和 + `Insets.sm`，断言不存在其它 `bottom:` 字面量参与提示层。
- **R2 状态只用填充深浅**：常态面之间靠 `Pal.bg1/2/3` 分层；悬停/选中靠填充（`0x0A`→`0x12` 白），**不加描边、不抬升**。
  **T**：新增 `Ink.hover` / `Ink.press` / `Ink.selected`，替换现有 25 档白 alpha。
- **R3 描边只留四类**：①输入框聚焦 ②媒体选中环 ③浮层边界 ④校验失败。其余（卡片、按钮、chip、列表行、缩略图角标）一律删除。
  宽度只允许 `Strokes.hairline`(1) 与 `Strokes.state`(2)。**A**：`src/ui` 内 `Border.all/BorderSide` 只出现在这四类的白名单文件/行上。
- **R4 页面 gutter 一条线**：页面根 padding 左 = `Insets.xl`(20)、底 = `Insets.x6l`(64)；
  工具栏标题、工具栏第二行、状态栏、筛选条、网格内容都从 20 起。**T**：删掉 `Insets.gutter`(24)、`Insets.gutterBottom`(48)。
  **A**：所有页面根 `padding.left == 20`，`padding.bottom == 64`；工具栏第二行 `left == 标题 left`。
- **R5 组件尺寸单一来源**：一个组件的壳高、内边距、字号只允许来自一处（`Control.*` / `FieldBox`）。
  **A**：同一角色不得出现第二种壳高；`FieldBox` 之外不许再写输入框高度。
  **D3 = A**：壳高收敛为四档 `Control.xs`24 / `Control.sm`28 / `Control.md`32 / `Control.lg`38。
- **R21 滚动区预留（D6 新增）**：所有可滚视图在**右侧**预留一个统一宽度 `ScrollGutter`，
  内容不得落在滚动条下方；滚动条出现/消失**不得改变内容宽度**（不许左右跳）。
  **T**：`ScrollGutter = 12`（视觉滑块宽）+ `ScrollGutter.hit = 24`（命中区宽），落在 `tokens.dart`。
  **A**：滚动视图的内容右边界 ≥ `ScrollGutter`；`Scrollbar`/`SlimScrollbar` 只允许出现在预留区内；
  **验收必须拍「有滚动条 / 无滚动条」两态**，两态下正文左缘、卡片列数、行宽完全一致。

### 2.2 色彩

- **R6 色相不携带装饰信息**：不做按文件名哈希的渐变/底色。
  现状：画面层已改（`placeholder.dart` 只用明度），但 **`thumbs.dart:1345 _hueColor` 仍把哈希色写进 `item.dominant`**，
  而 `dominant` 是「暖/冷」筛选与相似图片聚类的输入 —— 这不是装饰，是**伪造元数据**。
  **T**：`_hueColor` 的 11 个调用点返回 `null`；`dominant` 只允许来自真实像素。
- **R7 占位是单色中性面**：三档（`Pal.bg1/bg2/bg3`）、不做 shimmer、不做渐变。
  **D4 = C**：`KindArtwork` 改成单色中性面后，**保留两处信息**——类型图标（形状）+ 扩展名文字（`PDF`/`MD`），
  靠「图标形状 + 后缀字」而不是靠色相区分「这是文档/音频」（图标来源与渲染方式见 §3.7）。
  现状：`MediaPlaceholder` 合规；`common.dart:536`（`KindArtwork` compact）**仍是 `0xFF1A1F27 → 0xFF15191F` 渐变**，
  `common.dart:549` 是冷蓝 `0xFF181D24`，`content_thumb.dart:93` 是 `0xFF11151B`。→ 三处改成 `Pal.bg2`/`Pal.bg3` 单色。
- **R8 强调 = 明度**：允许的彩色只有收藏粉、就绪绿、失败红（语义色），其余一律中灰。
  **T**：`Pal` 里删掉琥珀路径；新增 `State.*` 承接琥珀现在的四种用法（提示/不符/引用条/表头）。
  **D2 = A**：琥珀全删；`ok/warn/error/info` 每个语义**只允许一个值**，所有近似档（`E08585`/`E0776B`、`6FD08C`、`E8A05A`、`D9A85C`）合并进对应槽。

### 2.3 排版

- **R9 字阶只有六档**（10/12/13/15/18/24）：`fontSize` 只允许取标尺值。
  现状违规：11px 10 处、8.5/7.5（`content_thumb.dart:457/496` 正文透视）、9、17。
  **T**：`FontSizes.xs..xl`；**A**：`fontSize:` 只允许 `FontSizes.*`。
  **D1 = A**：只加这六个标量、**值不变**；不在本批把 `fontSize` 整段换成 `Tx.*`（层级不动，零视觉）。
- **R10 字重必须过解析**：调用点只写 `Fw.medium/semi/…`，由 `FontStack.resolve` 落到实际字面。
  **A**：`src/ui` 内禁止出现 `FontWeight.wNNN`（59 处），`FontStack.resolve` 使用数 ≥ 1。
  **注意（2026-12-18 更正）**：接上 `resolve` **本身像素零变化** —— `pubspec.yaml` 只注册 400/700，
  引擎本就在做同一套匹配（`w500→400`、`w600→700`）。所以 R10 是**接线与纪律**，不是视觉修复。
  **真正会变粗的前提是补字重文件**（静态 Medium/SemiBold 或可变字面）。补之前必须接受下面两组后果：

  | 补字重后**会变重**（`w500` 从 400 变成真 500） | 位置 |
  | --- | --- |
  | 卡片文件名 12px | `media_card.dart:250-255` |
  | 侧栏分组标签 12px（媒体库/设备/磁盘/文件夹/集合） | `sidebar.dart:428-432` |
  | 首页 4 处小标题/指标 | `home.dart:175-180`、`245`、`453`、`604` |
  | 底部加载提示 12px 小胶囊 | `scroll_memory.dart:1326-1338` |
  | 日期墙「其它日」由 400 → 500（今天仍 700） | `month_grid.dart:169-175` |

  | 补字重后**会变弱**（选中态现在靠的是 700 vs 400 的强对比） | 位置 |
  | --- | --- |
  | 视图切换：选中/未选中只靠字重 | `gallery_view.dart:430` |
  | 列表表头/行：选中只靠字重 | `list_view.dart:108` |
  | 时间轴：选中只靠字重 | `timeline_view.dart:375` |
  | 时间轴选择器：选中只靠字重 | `timeline_picker.dart:111` |

  > **前置条件**：补 500/600 字重文件之前，先把上述 4 处的「选中态」从「只靠字重」改成
  > 「字重 + 填充/颜色」（与 R2 一致），否则选中对比会从 700 vs 400 掉到 600 vs 400，肉眼变弱。
  > 这条是批 5 的准入门槛，不满足就不要合入字重文件。
- **R11 数字用等宽字形**：体积/数量/时长/计数必须 `Tx.num` 或 `fontFeatures: tabularFigures`。现状基本合规（`status_bar` 已逐处加）。

### 2.4 内容

- **R12 音频三级**：主位标题（`audio.title`，缺则完整文件名）→ 次位**带后缀**文件名（仅当主位是标签名时出现）→ 三级作者（缺则专辑，再缺则留空，不用类型/体积凑数）。
  现状**合规**（`content_thumb.dart:596-619`；`item.name` 含扩展名）。这条应写成 widget 测试（断言三级文本内容与出现条件），防止回退。
- **R13 空态给下一步动作**，异常说人话并给证据（「扩展名 .jpg，实际内容更像 PNG」）。现状合规。
  **2026-12-24 起其中「空态文案」那半句被 R25 收紧，冲突以 R25 为准**（见下）。
- **R25 提示性文字默认不放，要放收进 i 标**（该编号是全表顺延的下一个（R14–R24 在 §2.5–§8），落点在本节是因为它管「内容」；业主 2026-12-24 定；原话：「以后所有的 UI 在设计的时候默认都不要考虑放这些提示性文字，实在要放，默认采取用 i 标收纳。」）
  **默认**：排版时**不预留**提示性文字的位置。**提示性文字**＝不带数据、只为解释界面自身的那四类：
  ① 说明句（这功能干什么、为什么这么排）；② 操作提示（怎么点、快捷键、下一步往哪走）；
  ③ 字段解释（这个字段填什么、单位是什么、口径是什么）；④ 空态的补充句（为什么空、空了以后会怎样）。
  **例外：必须直出、不进 i 标**，三类，理由都是「藏起来用户会做错事，或不知道刚才发生了什么」：
  ① 失败/异常的原因 + 可执行动作（R13 的异常分支，即 `_DegradeStage` 的 `title`+`note`+`action`）；
  ② 用户刚做完动作的回执（`写入中…` / `已生效` / 校验失败原因，即 `_Row.feedback`）；
  ③ 数据本身（文件名、路径、计数、体积、时间、状态值：R12 的三级文字、元数据三态 `读取中…/读不出/—`）。
  **优先级**：能删就删 > 收进 i 标 > 直出。判据一句：删掉之后，用户会不会做错事、或不知道刚才发生了什么？
  不会 → 删；会 → 先看是不是上面三类例外，不是才放 i 标。
  **空态口径（收紧 R13）**：空态允许「一句状态 + 一个真入口」；状态句用最短名词短语（`还没有文件夹`），
  入口必须是真的按钮/可点项；「为什么空 / 以后会怎样」属④，收进 i 标或直接删；没有真入口时只留状态句，不补第二句。
  **禁止**：ⓐ 不许用空串占位撑排版（`subtitle: ''` / `info: ''`，现状 8 处，见 §3.8.2）；
  ⓑ 不许为「以后可能要解释」预留一行；ⓒ Tooltip 只写控件名（名词、≤8 字，如 `折叠侧栏`），
  解释句一律进 i 标——两者的分工是：Tooltip 答「这是什么控件」，i 标答「这一项为什么这样」。
  **T**：i 标的尺寸/命中区/间距见 §2.4.1；缺的 token 一律标「待补」，本次不发明数值。
  **A**：`src/` 内 `subtitle: ''`、`info: ''` 出现数为 0；§3.8.1 登记的说明句字符串只允许出现在
  `InfoDot(text:` 或 `info:` 之后（新增说明句必须同时登记进该表，否则断言会红）。

#### 2.4.1 i 标（`InfoDot`）规格

业主说的「i 标」就是已存在的 `InfoDot`（`common.dart:1044`，自绘圆 + 衬线小写 i）。下表每行都给来源；
写着「待补」的表示**代码里还是字面量、token 尚未上收**，本次只登记不发明数值。

| 项 | 取值 | 来源 / 状态 |
| --- | --- | --- |
| 视觉尺寸 | **14×14** 硬约束，任何父级不得改 | 已实现 `common.dart:1044-1101`：`size` 默认 14 ＋ `UnconstrainedBox`/`SizedBox.square` 两层保险，画笔半径取 `min(宽,高)/2`。**token 待补** `Chrome.infoDot = 14`（§1.3 缺口 5「图标尺寸族」内） |
| 常态 / 悬停 | 圆与 i 用 `Pal.text4`；悬停换 `Pal.text2`；**不描边、不加底** | 已实现 `common.dart:1093`（`_hover ? Pal.text2 : Pal.text4`），与 R2「状态只用填充深浅」一致 |
| 命中区 | **不得小于 24×24**（视觉仍是 14） | 基准取 `Control.xs = 24`（R5 / D3 四档最小控件壳高）与 `ScrollGutter.hit = 24`（R21）同一口径；**现状只有 14×14 本身**（`GestureDetector(opaque)` 套在 14 方框内，`common.dart:1082-1091`）→ **待补** `Chrome.infoDotHit = 24`，做法是外层加透明 padding 把可点区撑到 24 |
| 展开方式 | **点击**展开、再点收起、点浮层外自动关；**不做 hover 展开** | 已实现 `MenuAnchor`（`common.dart:1090`）。不做 hover 展开是为了不跟 R1「提示只有一条通道」抢：hover 弹说明＝第二套提示通道；hover 只负责变色 |
| 浮层宽度 | 上限 **280**，超出换行、不横向撑开 | 已实现 `common.dart:1061`（`maxWidth: 280`）→ **待补** `Overlay.infoMaxWidth = 280`（§1.3 缺口 6） |
| 浮层内边距 / 正文 | 内边距 `Insets.md`(12)；正文 12px、`Pal.text2`、行高 1.5 | 已实现 `common.dart:1063-1067`；12px 在字阶上（R9），合规 |
| 浮层底与圆角 | 由 `MenuAnchor` 默认菜单样式给，本组件没写 | 与 `theme.dart:193` tooltip 的 `Pal.bg3`+7 圆角**不是同一套**（菜单走 `Radii.menu`=12）→ 两套浮层底未统一，**待补** `Overlay.*`（§1.3 缺口 6） |
| 与相邻文字的间距 | 现状两个值：行内 **5**（`settings.dart:434`）、分组标题行 **6**（`settings.dart:367`） | 两个都是字面量，不在 `Insets` 标尺上（最近档 `Insets.xs`=4 / `Insets.sm`=8）→ **待补** `Insets.inline`，取值待定；按 R18 它必须落 token |
| 光标 | 按 R14 用默认 `basic` | 现状 `common.dart:1085` 挂 `click`，属批 6 光标清单（§3.4），本次只登记不改 |
| 一颗讲几件事 | 一颗只讲一个主题；超过 3 句 → 拆两颗，或这件事本就该写成文档再给链接 | 判据，不是断言。现状最长的一颗是 `settings.dart:597-599`（3 句、约 90 字） |

### 2.5 光标（用户新增规则）

- **R14 默认不使用手型**：看得出是交互元素（按钮、菜单项、导航行、图标钮、链接文字）→ `SystemMouseCursors.basic`；
  只有**视觉上不像可点**（整块封面、整行元数据、日历空格、图形区）才补 `click`。
  反过来，**不能靠光标补交互反馈**：该有 hover 填充的地方要有填充。**A**：光标白名单断言（见 3.4）。
  **D5（改口径）**：第一批**不保留任何 `click`** —— 32 处声明全部回默认；原「5 类白名单」经逐处复核作废
  （它们都有圆角/状态填充/hover 反应，看得出可点，见 §3.4a）。手测时只需按 §3.5 补「缺 hover 态」的地方。

### 2.6 动效

- **R15 四档时长 + 三条曲线**：`tap(70) / hoverOut(110) / overlay(120) / layout(210) / sheet(260)`；
  `standard`（对称位移）/ `decelerate`（出现）/ `accelerate`（离场）。
- **R16 「点了要立刻有反应」不做过渡**（选中框直接切）；任何动效必须能被 `disableAnimations` 关掉。
- **R17 常驻 `repeat()` 必须 `TickerMode` 收口**；「在加载」优先静态图标，不用转圈。现状合规（`scroll_memory.dart:1314`）。

### 2.7 纪律

- **R18 新代码只从 token 取值**：`src/app`、`src/ui` 不写样式字面量。
- **R19 视图能力差异写在 `ViewSpec`/`Library` 上**，不在工具栏堆 if-else。
- **R20 改完过 `flutter analyze --no-pub`（error 0）+ 真机看一眼**；本轮只读，不涉及。

---

## 3. 违规清单

> 风险分级：**低** = 纯数值/纯替换，视觉零变化或可预测；**中** = 语义收敛，需要看一屏；**高** = 会改变层级/可读性，必须逐屏截图比对。

### 3.1 语义违规（逐条）

| # | 文件:行 | 现状写法 | 应替换成 | 风险 |
| --- | --- | --- | --- | --- |
| 1 | `sidebar.dart:261` | `Color(0x1FE8B473)` 添加盘符底 | `Ink.hover` / `State.warn` 填充档 | 中 |
| 2 | `content_thumb.dart:483` | CSV 表头下边线 `0x33E8B473` | `State.warn.line` 或 `Pal.lineStrong` | 低 |
| 3 | `inspector.dart:323` | 不符提示底 `0x1FE8B473` + `accentLine` 边 | `State.warn.fill` + 无描边 | 中 |
| 4 | `preview.dart:1046` / `2501` | `0x99E8B473` 选中/进度 | `Pal.accent` | 中 |
| 5 | `preview.dart:3394` | 引用条左边线 `0xFFE8B473` 宽 2 | `Pal.text3` 边线或 `State.info.line` | 中 |
| 6 | `preview.dart:3528` / `3582` | `0xFFE8B473` 表格/标题强调 | `Pal.text` / `Pal.accent` | 中 |
| 7 | `preview.dart:3684` | `0xCCE8B473` 徽标 | `Pal.accent` | 中 |
| 8 | `viewer_surface.dart:281` | `0x33E8B473` 选中框 | `Pal.accentLine` | 低 |
| 9 | `content_thumb.dart:462` / `529` | 语法高亮 `9CC7FF` / `8FD3FF`（蓝） | 新增 `Syntax.*` 或统一 `Pal.text3` | 中 |
| 10 | `inspector.dart:355/361/363/418/421` | 能力标签蓝 `8EC7FF`/`BCD9F5` | `State.info.*` | 中 |
| 11 | `sidebar.dart:1073` | 演示来源点 `0xFF8EC7FF` | `State.info.dot` | 低 |
| 12 | `batch_meta.dart:533/563/608/669/826/969`、`meta_editor.dart:347/359`、`settings.dart:940` | 校验失败 `E08585` | `State.error.text` | 低 |
| 13 | `batch_meta.dart:673/675`、`settings.dart:762/765/1174` | 失败底/边 `14/33/1F/55 E08585·E0776B` | `State.error.fill/line` | 低 |
| 14 | `batch_meta.dart:964`、`meta_editor.dart:348/360` | `D9A85C` 警告 | `State.warn.text` | 低 |
| 15 | `batch_meta.dart:1012`、`meta_editor.dart:456` | `6AAEF0` 链接/动作 | `State.info.text` | 低 |
| 16 | `inspector.dart:614/631/672` | `E8A05A` 建议橙 | `State.warn.text` | 低 |
| 17 | `status_bar.dart:79`、`settings.dart:1182` | `6FD08C` 就绪绿 | `Pal.green`（或把 `Pal.green` 改成这档，二选一） | 低 |
| 18 | `preview.dart:3044` | `0x997CFFB2` 青绿 | 同 17，或删 | 中 |
| 19 | `common.dart:536` | `KindArtwork` compact 渐变 `1A1F27→15191F` | `Pal.bg2` 单色（违反 R7） | 中 |
| 20 | `common.dart:549` | `0xFF181D24` 冷蓝底 | `Pal.bg1` | 低 |
| 21 | `content_thumb.dart:93` | `0xFF11151B` 冷蓝底 | `Pal.bg1` | 低 |
| 22 | `preview.dart:734` / `2735` | `10151B` / `B812161B` 冷蓝浮层 | `Pal.bg2` + `Ink.veil` | 低 |
| 23 | `scroll_memory.dart:1161/1293` | `F2171C23` 冷蓝提示底 | `Pal.bg3` + `Ink.veil` | 低 |
| 24 | `media_card.dart:270` | `0xCC3A2A16` 不符角标底（棕） | `State.warn.fill` | 中 |
| 25 | `media_card.dart:334`、`content_thumb.dart:176`、`preview.dart:2899` | `0xFF1A1206`（旧琥珀上的墨色） | `Pal.bg` | 低 |
| 26 | `media_card.dart:178/197/325` | 视频播放键环、时长胶囊边、勾选圈边（3 类常驻描边） | 删除（R3 只留四类） | 中 |
| 27 | `inspector.dart:113/325/449/510/748`、`batch_meta.dart:589/675/701/780/1015`、`context_menu.dart:203`、`timeline_picker.dart:41`、`list_view.dart:75`、`home.dart:492`、`folder_view.dart:61` | 常态 1px 描边分层 | 改填充递进（`Pal.bg2→bg3`），仅浮层/输入框保留 | 中 |
| 28 | `preview.dart` 11 处 `Border.all(0x1AFFFFFF)` | 压图控件常驻边 | `Ink.hairline` 且仅浮层/输入框 | 低 |
| 29 | `thumbs.dart:1345`（及 11 个调用点） | 哈希色写入 `item.dominant` | 返回 `null`（R6） | 中 |
| 30 | `content_thumb.dart:457/496` | 正文透视 7.5 / 8.5px | `FontSizes.xs`(10) 或删除该透视 | 中 |
| 31 | `scroll_memory.dart:1335` | `0xFFDDE3EC` 冷白文字 | `Pal.text` | 低 |
| 32 | `theme.dart:161/162` | Tooltip 注释里的 `20252E`/`14181E` 已改，但 `2026-12` 仍有 `14181E` 在 `toolbar.dart:311` 注释中 | 修文档注释 | 低 |
| 33 | `filter_chips.dart:139` | 筛选条 `left/right 22` | `Insets.xl`(20)（R4） | 低 |
| 34 | `gallery_view.dart:201`、`virtual_grid.dart:727` | 底部 `Insets.x5l`(48) | `Insets.x6l`(64)（R4，或统一改规则为 48） | 低 |
| 35 | `timeline_view.dart:263` | 底部 10 | `Insets.x5l`/`x6l` | 低 |
| 36 | `toolbar.dart:65-66` | 回退槽 24×26 | `Chrome.backSlot`（已条件出现，尺寸仍裸写） | 低 |
| 37 | `toolbar.dart:119` | 搜索宽 172/226 | `Chrome.searchWidth`（窄/宽两档） | 低 |
| 38 | `toolbar.dart:267-268` | 视图分段槽 34 + 3 | `Control.track` | 低 |
| 39 | `toolbar.dart:416-417` | 视图钮 28×28 | `Control.sm` | 低 |
| 40 | `toolbar.dart:346-347` | 密度钮 30×34 | `Control.sm` + `Control.track` | 低 |
| 41 | `sidebar.dart:308/322-323` | 轨道首行 56、字标 32 | `Chrome.railWidth` / `Control.md` | 低 |
| 42 | `sidebar.dart:497-498` | 导航格高 34 | `Rows.railItem` | 低 |
| 43 | `sidebar.dart:433` 等 | 分组头 28 | `Rows.section`（已有） | 低 |
| 44 | `shell.dart:585` | `width: _sidebarCollapsed ? 56 : 236` | `Chrome.railWidth` / `Chrome.sidebarWidth` | 低 |
| 45 | `common.dart:149/150` | `ToolButton` 32 | `Control.md` | 低 |
| 46 | `batch_meta.dart:526` | 输入行高 27 | `FieldBox`（27 → 32 会改变布局，需看视觉） | 中 |
| 47 | `collections.dart:990` | `EdgeInsets.all(22)` | `Insets.xl` | 低 |
| 48 | `sidebar.dart:63/773` | `fromLTRB(14,11,8,11)` / `(16,13,14,12)` | `Insets` 组合（12/8/14/12） | 中 |
| 49 | `sidebar.dart:574` | `fromLTRB(22,0,22,8)` | `Insets.xl` + `Insets.sm` | 低 |
| 50 | `dups_view.dart` 12 处 `fontSize` | 直接字面量 | `FontSizes.*` / `Tx.*` | 低 |

### 3.2 数值字面量汇总（按文件）

去重到行的计数（`src/app` + `src/ui`，已排除注释行）：

| 文件 | 行数 | 间距尺寸 | 字号/字重 | 颜色 | 动效 | 光标 |
| --- | --- | --- | --- | --- | --- | --- |
| `preview.dart` | 348 | 212 | 108 | 101 | 8 | 1 |
| `home.dart` | 175 | 118 | 62 | 18 | 4 | 5 |
| `sidebar.dart` | 174 | 116 | 64 | 13 | 7 | 4 |
| `inspector.dart` | 130 | 88 | 36 | 16 | 0 | 1 |
| `content_thumb.dart` | 118 | 62 | 31 | 26 | 0 | 1 |
| `settings.dart` | 95 | 66 | 23 | 11 | 3 | 0 |
| `collections.dart` | 88 | 58 | 29 | 7 | 5 | 1 |
| `toolbar.dart` | 78 | 61 | 20 | 2 | 2 | 3 |
| `shell.dart` | 50 | 29 | 18 | 6 | 4 | 0 |
| `batch_meta.dart` | 53 | 31 | 13 | 13 | 1 | 1 |
| `media_card.dart` | 44 | 23 | 12 | 15 | 0 | 3 |
| `common.dart` | 40 | 17 | 7 | 11 | 3 | 3 |
| `meta_editor.dart` | 34 | 18 | 7 | 9 | 3 | 1 |
| `folder_view.dart` | 32 | 23 | 9 | 1 | 2 | 0 |
| `scroll_memory.dart` | 34 | 15 | 8 | 12 | 18 | 0 |
| `dups_view.dart` | 30 | 12 | 19 | 1 | 0 | 1 |
| `sections.dart` | 28 | 17 | 10 | 3 | 0 | 0 |
| `gallery_view.dart` | 24 | 15 | 6 | 5 | 0 | 0 |
| `month_grid.dart` | 23 | 14 | 9 | 2 | 1 | 1 |
| `filter_chips.dart` | 19 | 15 | 4 | 1 | 0 | 0 |
| `timeline_view.dart` | 17 | 12 | 5 | 1 | 1 | 0 |
| `timeline_picker.dart` | 16 | 10 | 6 | 1 | 1 | 1 |
| `status_bar.dart` | 15 | 11 | 4 | 2 | 0 | 0 |
| `timeline_day.dart` | 14 | 13 | 2 | 1 | 0 | 0 |
| `viewer_surface.dart` | 12 | 8 | 4 | 6 | 0 | 0 |
| `list_view.dart` | 10 | 7 | 4 | 1 | 0 | 0 |
| `task_panel.dart` | 10 | 7 | 2 | 2 | 0 | 1 |
| `virtual_grid.dart` | 10 | 7 | 3 | 1 | 1 | 0 |
| `context_menu.dart` | 8 | 5 | 2 | 2 | 0 | 1 |
| `busy.dart` | 3 | 1 | 1 | 2 | 0 | 0 |
| `resizable_pane.dart` | 2 | 1 | 0 | 0 | 1 | 0 |
| `thumb_pace.dart` | 2 | 0 | 0 | 0 | 2 | 0 |
| **合计** | **1,651** | **1,092** | **528** | **328** | **67** | **29** |

不在标尺上、必须逐个决策的值（节选，全部 299 处的分布已在统计脚本里）：

- 间距：5(28) 6(47) 7(18) 9(12) 11(13) 13(21) 14(37) 18(16) 22(12) 26(18) 30(21) 31(3) 34(11) 38(8)
- 字号：11(10) 17(1) 9(1) 8.5(5) 8(3) 7.5(2)
- 时长：57 处不在 `Motion` 上，其中 `scroll_memory.dart` 18 处是滚动/交互时序，**不属设计 token**，应另立 `Timing.*` 或明确排除。

### 3.3 组件尺寸（chrome）逐条

| 角色 | 现状值 | 文件:行 | 建议 token | 风险 |
| --- | --- | --- | --- | --- |
| 侧栏展开宽 | 236 | `shell.dart:585` | `Chrome.sidebarWidth` | 低 |
| 侧栏折叠宽 | 56 | `shell.dart:585`、`sidebar.dart:308` | `Chrome.railWidth` | 低 |
| 侧栏导航格 | 31 | `sidebar.dart:973`/`1053` | `Rows.railItem`(34) | 中 |
| 折叠轨图标格 | 34 / 32 | `sidebar.dart:498/509-510` | `Control.md` | 低 |
| 顶栏回退槽 | 24×26 | `toolbar.dart:65-66` | `Chrome.backSlot` | 低 |
| 顶栏搜索框 | 32（`kFieldHeight`） | `common.dart:789` | 移入 `Control.md` 或 `Field.height` | 低 |
| 顶栏视图分段槽 | 34 / pad 3 | `toolbar.dart:267-268` | `Control.track` | 低 |
| 视图钮 | 28×28 | `toolbar.dart:416-417` | `Control.sm` | 低 |
| 密度钮 | 30×34 | `toolbar.dart:346-347` | `Control.sm`+`track` | 低 |
| 工具钮 | 32 | `common.dart:149-150` | `Control.md` | 低 |
| 软图标钮 | 28（默认） | `common.dart:185` | `Control.sm` | 低 |
| 筛选 chip | 23 / pad 9×0×5 | `filter_chips.dart:147-148` | `Control.chip` | 低 |
| 状态栏 | 28 | `shell.dart:12` | `Chrome.statusBar` | 低 |
| 选择条 | 40 | `shell.dart:13` | `Chrome.selectionBar` | 低 |
| 重活条 | 46 | `shell.dart:817` | `Chrome.heavyBar` | 低 |
| 信息面板 | 312/264/560 | `shell.dart:62-64` | `Chrome.inspector*` | 低 |
| 提示最大宽 | 480 | `shell.dart:20` | `Chrome.noticeMaxWidth` | 低 |

> 这一组是「三个 bug 的同类项」：**容器的尺寸写在 A 处、内容按 B 处的数值去居中/对齐**。
> 规则（R5）+ 断言（T2/T3）比逐个改数更重要，否则下一版又会漂。

### 3.4 光标滥用（按新规则 R14 逐处判）

判据：**这一屏/这一处，用户光看形状能不能判断可点？**
能 → 保持默认（`basic`）；不能 → 保留 `click`；能用 hover 填充替代 → 用填充替代并去掉 `click`。

| 文件:行 | 位置 | 看得出可点？ | 建议 | 风险 |
| --- | --- | --- | --- | --- |
| `common.dart:130` | `ToolButton`（有图标/文字/悬停填充） | 是 | **改 basic** | 低 |
| `common.dart:209` | `SoftIconButton`（图标钮 + 悬停填充） | 是 | **改 basic** | 低 |
| `common.dart:756` | `HoverBuilder` 默认值 = click | — | **默认改 basic**（否则每个调用点都继承滥用） | 低 |
| `toolbar.dart:340` | 密度钮 | 是 | 改 basic | 低 |
| `toolbar.dart:399` | 视图钮 | 是 | 改 basic | 低 |
| `toolbar.dart:602` | 回退箭头 | 是 | 改 basic | 低 |
| `sidebar.dart:318` | 折叠轨字标 | 已 basic | 保持 | — |
| `sidebar.dart:489` | 折叠轨导航格（有 hover 填充） | 是 | 改 basic | 低 |
| `sidebar.dart:973` | 展开态导航行（有 hover 填充） | 是 | 改 basic | 低 |
| `sidebar.dart:1053` | 文件夹来源行 | 是 | 改 basic | 低 |
| `sidebar.dart:1191` | 目录树行 | 是 | 改 basic | 低 |
| `task_panel.dart:78` | 任务药丸（图标+文字） | 是 | 改 basic | 低 |
| `inspector.dart:70` | 「返回」文字链接 | 是 | 改 basic | 低 |
| `content_thumb.dart:162` | 音频播放圆钮 | 是 | 改 basic | 低 |
| `collections.dart:409` | 集合卡片上的图标钮 | 是 | 改 basic | 低 |
| `context_menu.dart:250` | 菜单项 | 是（菜单项本身是标准控件） | 改 basic | 低 |
| `preview.dart:827` | 预览工具条按钮 | 是 | 改 basic | 低 |
| `dups_view.dart:340` | 重复组里的 64×64 缩略图瓦片 | 是（瓦片 + hover 渐变+文件名条） | 改 basic | 低 |
| `media_card.dart:90` | 整块封面瓦片（圆角 + 整块热区） | 是（瓦片；hover 只淡入名字层，卡面本身不变） | 改 basic | 低 |
| `media_card.dart:313` | 封面左上勾选圈（hover 才出现，无 hover 态变化） | 是（圆形纽扣 + 勾） | 改 basic + 补 hover 态 | 低 |
| `media_card.dart:350` | 封面右上收藏星（无 hover 态变化） | 是（26px 圆角块 + 星） | 改 basic + 补 hover 态 | 低 |
| `month_grid.dart:147` | 日历日格（圆角 + 状态填充，无 hover 态） | 是（格 + 内容填充） | 改 basic + 补 hover 填充 | 低 |
| `timeline_picker.dart:94` | 时间轴缩略格 | 是（格 + 选中边线） | 改 basic | 低 |
| `home.dart:1396` | 首页媒体带封面（hover 上浮 2px + 名字层） | 是（瓦片 + 上浮） | 改 basic | 低 |
| `home.dart:640` / `858` | 首页 26 高文字胶囊按钮 | 是 | 改 basic | 低 |
| `home.dart:696` | 首页分段项 | 是 | 改 basic | 低 |
| `home.dart:1003` | 表头排序格（文字 + 升降箭头，hover 变亮） | 是（有箭头 = 排序语义） | 改 basic | 低 |
| `batch_meta.dart:1001` / `meta_editor.dart:445` | **26 高胶囊按钮**（图标 + 文字 + 常态边线 + hover 加深） | 是（标准按钮形态） | 改 basic | 低 |
| `scroll_memory.dart:979` | 覆盖层 | — | basic 正确 | — |
| `resizable_pane.dart:58` / `viewer_surface.dart:205` | 分隔条 / 拖拽面 | — | `resizeColumn` / `grab` 正确 | — |

汇总（D5 口径 + 2026-12-18 复核）：**32 处光标声明，第一批全部改回 `basic`**（`HoverBuilder` 默认值一并改）。
**原「5 类看不出可点」的判定作废**：逐处核对后，这 5 类全部**看得出可点** ——
封面/重复卡/首页媒体带是带圆角与 hover 反应的瓦片，日历格/时间格有状态填充，
所谓「整行元数据」实际是 26 高胶囊按钮与排序表头（详见 §3.4a）。
按 R14「看得出可点就不给」，**白名单清零**，不留例外；`resizeColumn` / `grab` / `grabbing` 三个功能性光标保留
（它们表达「可以拖」，不是「可以点」）。

### 3.4a 「5 类白名单」逐处事实核对（用于推翻原来的判定）

| 文件:行 | 那一处实际长什么样 | 可视化交互线索 | 现挂 cursor |
| --- | --- | --- | --- |
| `media_card.dart:90` | 画廊里整块卡片（宽=列宽，高=图高） | `Radii.card` 圆角；选中给 2px `Pal.accent` 环；hover 只让底部名字层淡入（`AnimatedOpacity`），卡面底色不变；热区=整块卡片 | `click` |
| `dups_view.dart:340` | 重复组里的 64×64 缩略图 | `Radii.cardInner`+`Pal.bg3` 底；hover 出底部渐变与文件名；热区=整块 64×64 | `click` |
| `home.dart:1396` | 首页媒体带的一张封面 | `Radii.card` 圆角；hover 上浮 2px（`translate y=-2`）+ 名字层；热区=整张封面 | `click` |
| `month_grid.dart:147` | 月历里的一个日期格 | `Radii.control` 圆角；有内容=`Pal.bg1` 填充、今天=`accentSoft`+`accentLine` 边；**无 hover 态**；热区=整格 | `click`（空格 `basic`） |
| `timeline_picker.dart:94` | 时间轴的一个缩略格 | 选中态有边线（`accentLine`）；热区=整格 | `click`（无内容 `basic`） |
| `home.dart:1003` | 表格列头（文字 + ↑/↓ 箭头） | 箭头本身表达「可排序」；hover 文字 `text4→text3`；热区=整格（`opaque`） | `click` |
| `batch_meta.dart:1001` | **不是行**：26 高胶囊按钮（图标+文字） | `0x0AFFFFFF` 常态填充 + `Pal.line` 边；hover→`0x14FFFFFF`；`onTap==null` 时无光标 | `click`（可空时 `basic`） |
| `meta_editor.dart:445` | 同上，26 高胶囊按钮（内边距 9） | 同上 | `click`（可空时 `basic`） |

**判定**：这 8 处没有一处是「不呈现按钮/瓦片形态」的。原来那条「5 类白名单」是把「交互热区大」
误当成「看不出可点」。按用户规则，**这几类都不需要 cursor，白名单应清零**；
其中 `month_grid`/`timeline_picker` 缺 hover 态、`media_card:313/350` 无 hover 态变化，
属于「反馈不足」而不是「需要光标」，按 §3.5 补填充即可。

### 3.5 改完只剩视觉反馈、可能不够明显的清单（供手测挑选回光标）

| # | 位置 | 现在靠什么提示可点 | 够不够 | 建议补的非光标反馈 |
| --- | --- | --- | --- | --- |
| 1 | `media_card.dart:313` 封面左上勾选圈 | hover 才淡入；圈内有白色勾；已选中是实心白底 | **偏弱**：hover 前完全看不到，hover 后也无状态变化 | hover 时圈底 `0x800A0C0F→0xA60A0C0F` 并放大 1.06；未选中时给一圈 `Ink.hairline` |
| 2 | `media_card.dart:350` 封面右上收藏星 | hover 才淡入；已收藏为粉色星 | **偏弱**：`_favHover` 只控制可见性，压在星上没有任何变化 | hover 时星形换成实心 + 底块 `0x12FFFFFF` |
| 3 | `month_grid.dart:147` 日历日格 | 有内容 = `Pal.bg1` 底；今天 = `accentSoft` + 描边；数字字重 500/700 | **中**：能看出「有内容」，看不出「可点」 | 格 hover 补 `0x12FFFFFF`（R2 填充），今天的描边不变 |
| 4 | `timeline_picker.dart:94` 时间轴缩略格 | 选中态有边线；空格 basic | **中** | hover 补填充或把 2px 边框提到 `accentLine` |
| 5 | `dups_view.dart:340` 重复组小卡 | hover 出底部渐变 + 标签（`_hover` 已接线） | **够** | 无需补；可考虑 hover 时卡角 4px 圆角轻微放大 |
| 6 | `home.dart:1396` 首页媒体带封面 | hover 出名单层（同画廊卡） | **够** | 无需补 |
| 7 | `home.dart:1003` 表头排序格 | 文字 + ↑/↓ 箭头；hover 文字 `text4→text3`；无容器 | **够**（箭头就是「可排」语义） | 可考虑 hover 给整格 `0x08FFFFFF` |
| 8 | `batch_meta.dart:1001` / `meta_editor.dart:445` 26 高胶囊按钮 | 常态 `0x0AFFFFFF` 填充 + `Pal.line` 边；hover→`0x14FFFFFF` | **够**（标准按钮） | 无需补 |
| 9 | `task_panel.dart:78` 任务药丸 | 有底 `0x0FFFFFFF`、有图标+文字、运行中有 `accentSoft`+边 | **够**，但无 hover | hover 底 `0x12FFFFFF` |
| 10 | `inspector.dart:70` 返回块 | `Pal.bg3` 底 + 箭头 + 文件名 | **够**，但无 hover | hover 底 `0x14FFFFFF` |
| 11 | `content_thumb.dart:162` 播放圆钮 | 圆形实底 + 播放三角；播放中变实心白 | **够**，但无 hover | hover 时 `0xB30A0C0F→0xCC0A0C0F` 或 scale 1.05 |
| 12 | `collections.dart:409` 集合卡上的视图图标格 | 仅选中态 `Pal.bg3`，未选中**完全透明**、26×24、无 hover | **偏弱** | 未选中给 `0x08FFFFFF`，hover 给 `0x12FFFFFF` |
| 13 | `context_menu.dart:250` 菜单项 | 菜单纹理 + 文字；项本身有 hover？ | 待核 | hover 填充 `0x12FFFFFF`（若已具备则无需） |
| 14 | `preview.dart:827` 预览工具条按钮 | 图标本身可识别 | **够** | 保留 hover 抬升即可 |

> 这张表的前提已经变了：**白名单清零，不是因为这几处「看不出可点」，而是因为它们全都看得出可点**。
> 所以这里只留「本来有形状、但缺少 hover 态」的补强项：**1/2/12 最需要补填充**，
> 3/4（日历格、时间格）次之；5/6/8/9/10/11/14 已经够，不需要再动。

### 3.6 文档漂移（`docs/设计系统.md` vs 代码）

| # | 文档写的 | 代码实际 | 处理 |
| --- | --- | --- | --- |
| 1 | `bg1 101012 / bg2 17171A / bg4 2B2B2F` | `111113 / 18181B / 27272A` | 改文档 |
| 2 | `text3 7A7A83 / text4 55555C` | `71717A / 52525B` | 改文档 |
| 3 | `green 8FD9A8 / danger E0695F` | `84A98C / EF4444` | 二选一，同步 |
| 4 | 字阶 `title16/sub13/body12.5/faint11/micro10` | `10/12/13/15/18/24` | 改文档（代码是对的） |
| 5 | `control 6 / field 8` | `control 7 / field 7` | 改文档 |
| 6 | `tap 90 / hoverIn 150 / layout 220 / sheet 200 / overlay 180 / reveal 240 / stagger 16` | `70/120/210/260/120/220/34` | 改文档 |
| 7 | 焦点环 `0xB3E8B473` | `FocusRing` 是 `0x99FFFFFF` 且**零引用**（键盘焦点环没画） | 要么实现，要么删 |
| 8 | 「卡片选中 2px 琥珀环」 | `Pal.accent`（白） | 改文档 |
| 9 | 「占位 = 深灰 + Shimmer 扫光」 | 已是单色中性面，`shimmer.dart` 已删 | 改文档（第 6 节整段） |
| 10 | 「拦截字面量，卡片 strip 用 Rows.strip」 | `Rows.strip` 仅 1 处，行高仍大量裸写 | 保留规则，补执行 |
| 11 | 间距「页面左右 20、底 64」 | `Insets.gutter=24/gutterBottom=48` 仍存在；两个页面底部是 48 | 删错 token |

### 3.7 D4 前置事实：`KindArtwork` 的「图标」到底是什么

回答「换成单色中性面之后，它还靠什么说『这是文档/音频』」。

**图标来源：Material Icons 字体，不是自绘 Path。**

- 渲染方式：`Icon(item.kind.icon, …)` —— 即 `IconData` 走图标字体字形，**没有 `CustomPaint`、没有手绘 Path**。
- 映射表：`models.dart:19-37`（`MediaKind` → `IconData`，如 `pdf => Icons.picture_as_pdf`、`markdown => Icons.article`、
  `audio => Icons.music_note`、`code => Icons.code`、`other => Icons.insert_drive_file`）；
  字段声明 `models.dart:106`（`final IconData icon;`）。
- `KindArtwork` 里的三处用法（`common.dart:513` 起）：
  | 位置 | 内容 | 尺寸 / 颜色 | 说明 |
  | --- | --- | --- | --- |
  | `common.dart:540` | compact 形态的图标 | 15px / `Color(0x8CFFFFFF)` | 走 `Icon`，颜色是**写死的白 alpha** |
  | `common.dart:586` | 完整形态的居中图标 | 26 或 36px / `Color(0x59FFFFFF)` | 同上，更淡 |
  | `common.dart:595` | 左下类型名（`item.kind.label`） | 10px / `Color(0x8CFFFFFF)` | `Text`，不是图标 |
  | `common.dart:552-557` | 右上扩展名（`item.ext.toUpperCase()`） | 10px / `Color(0x4DFFFFFF)`，字距 1.2 | `Text` |
- **颜色不随主题/明度变化**：固定白 alpha，因为 `KindArtwork` 自带深色底（compact 用渐变 `0x1A1F27→0x15191F`，
  完整形态用 `0xFF181D24`）。换成单色中性面后，只要底色仍是 `Pal.bg2/bg1`，这组白 alpha 的对比度不变。
- **注意**：文本类文件走的是另一条分支——`isTextLike` 时**不画图标**，改画 6 条假文字行
  （`common.dart:562-581`，线宽 3、`0x1FFFFFFF`、圆角 `Radii.dot`），所以「这是文档」主要靠**假文字行 + 扩展名 + 类型名**，
  不是靠图标。

**结论（支撑 D4 = C）**：改成单色中性面后，识别信息仍有三条：①类型图标的**形状**（字形轮廓，与色相无关）；
②右上**扩展名**文字（`PDF`/`MD`/`FLAC`，最可靠）；③左下**类型名**（文档/音频）与文本类的**假文字行**。
所以「保留图标 + 扩展名」即可，不需要为了区分度保留渐变。

---

### 3.8 提示性文字与清理空洞（2026-12-24 登记，不含修复）

> 本节只登记，不改代码（修复在另一条线）。行号按 2026-12-24 工作区实测
> （HEAD `af41c13` ＋ 未提交改动；`app/lib` 正被另一条线改，行号会漂，重跑一次扫描即可刷新）。
> 判定依据是 §2.4 R25。

#### 3.8.1 现有提示性文字

已在 i 标内的**合规样本**（19 个调用点，分布在 11 个文件，不用动）：
`settings.dart` 13 处 `info:`（组标题 6 + 行 7）、`gallery/table_view.dart` 11 处列头 `info:` ＋ 1 处操作提示、
`collections.dart:125`、`sidebar.dart:172/580/687/794/871`、`shell.dart:648/1087`、`home.dart:246/806`、
`dups_view.dart:97`、`folder_view.dart:186`、`file_panel.dart:476`、`toolbar.dart:143`、`status_bar.dart:96`。
——这 19 处正好是「要放就收进 i 标」的现成范例，新文案照抄它们的形态即可。

仍是**直出**的（违反 R25，需删或收进 i 标）：

| # | 类别 | 文件:行 | 现状原文（节选） | 按 R25 的处理方向 |
| --- | --- | --- | --- | --- |
| 1 | ① 说明句 | `preview.dart:3721-3727` | `_MessageStage` 里 7 类「暂不支持预览」各 2–3 句（最长约 70 字，如 Office：「浏览器不能稳定渲染分页版式，因此这里不伪造预览……」） | 标题行「X 暂不支持预览」保留（属例外①的可执行判断），长解释整段收进一颗 i 标 |
| 2 | ① 说明句 | `sidebar.dart:655` | 「分数由路径、体积、尺寸、同目录文件数和你的查看行为算出，只影响展示。」 | 收进 i 标（同文件 `:687` 已有先例） |
| 3 | ② 操作提示 | `shell.dart:652` | 「索引服务还没报回任何盘符，等它连上再试。」 | 状态句保留，后半句并进同处 `:649` 已有的那颗 i 标 |
| 4 | ② 操作提示 | `batch_meta.dart:478` | 「没有选中条目：回到列表勾选文件后，从选择条进入批量编辑。」 | 前半句留（空态），后半句（怎么做）收 i |
| 5 | ③ 字段解释 | `settings.dart:649` | 「支持 * 和 ?，大小写不敏感；只加规则，不动文件。」 | 整句收进输入行末尾的 i 标 |
| 6 | ① 说明句 | `settings.dart:679` | 「规则已清空，所有文件都按普通文件对待。」 | 空态状态句可留，后半句是解释 → 删 |
| 7 | ③ 字段解释 | `settings.dart:1000`、`1013` | 「超过这个时间没回来就判为超时；允许 … 秒。」／「只重试进程级超时；允许 0–N 次。非超时失败不重写。」 | 收 i（所在分组 `:990` 已有 i 标） |
| 8 | ① 说明句 | `settings.dart:1184-1201` | 权限页四句 ＋「启动服务后点「重新检查」。」 | 异常原因留（例外①），其余收 i；末尾那句是操作提示，删 |
| 9 | ③ 字段解释 | `settings.dart:604`、`686` | 「这些条目仍在索引里，也会出现在搜索结果中。」／「关闭：命中的文件回到正常排序，方便核对。」 | 是 `subtitle` 里的解释句 → 收 i |
| 10 | ① 说明句 | `file_panel.dart:1054` | 「没有明显的高低信号，按普通文件处理。」 | 收 i |
| 11 | ④ 空态补充 | `folder_view.dart:161`＋`167`＋`180`/`187` | 标题「还没有接入任何驱动器 / 这里还没有内容」＋同义句「当前「X」下没有可展示的文件。」＋`180` 直出「已按设置隐藏 .jpg .png 等类型」而 `187` 的 i 标又写了一遍「已按设置隐藏这些类型，可在「设置 → 文件类型」里逐个打开」 | 同一件事说了三遍：161 与 167 删一句；180 那句删掉，只留 187 的 i 标（同类信息不要一处直出一处收纳） |
| 12 | ③ 字段解释 | `meta/spec.dart` 15 处 `hint:`（`314/346/356/366/376/385/393/401/409/450/458/506/539/549/558`） | 现渲染为输入框占位（`meta_editor.dart:493`、`batch_meta.dart:550`），其中 `314/385/450/458/506` 是整句解释 | 占位只在空值时出现，**暂不判违规**；整句那 5 条改成短语＋i 标 |

#### 3.8.2 清理之后留下的空洞

上一轮（`86d7bf6`）删掉 `caption:`/`subtitle:` 16 行后，有六处是「删了字、没删位置」：

| # | 位置 | 事实 | 为什么是空洞 |
| --- | --- | --- | --- |
| 1 | `settings.dart` 6 处字面 `subtitle: ''`（`182`、`194`、`224`、`231`、`238`、`281`）＋ 2 处条件里的空串分支（`166`、`685`） | `_Row.subtitle` 是**必填非空串**（`:388`），清文案时用空串占位；`_Row.build` 恒定渲染 `SizedBox(height:1)` ＋ `Text('')`（`:439-440`） | 这 8 行各留一段约 15px 的空行。R25 要的是**把行位置也去掉**，不是留个空字符串 |
| 2 | `settings.dart:374-376` `_Group` | `caption` 位置下面还挂着 `4` ＋ `10` 两段间距，caption 已为 null | 标题下 14px 缝隙。删句子和改间距是两件事，这批只做了前一半 |
| 3 | `settings.dart:686` | `subtitle: lib.muteSink ? '' : '关闭：…'` | 同一行「开」的时候是空行、「关」的时候有字：高度不变、内容跳 |
| 4 | `status_bar.dart:96` | 键盘提示从文字改成一颗 i 标 | 状态栏右端现在只剩一颗 14px 的 i，没有任何线索说这里能点（属 §3.5「反馈不足」那一类，与 R14 光标清零叠加后更弱） |
| 5 | `preview.dart:1010` | 「还没有回来 · Esc 关掉重开，或用系统程序打开」 | 本身属例外①不算空洞；但它和 `_MessageStage`（3.8.1 #1）是两套并存的「失败/不支持」文案，口径没统一 |
| 6 | `common.dart:1044` `InfoDot` | 尺寸 14 是 `size` 默认值 ＋ 两层布局保险，**没有 token** | 不是文案问题，是这次给 i 标定规格时暴露的：14/命中区/浮层宽/间距四个数全是字面量，已登记进 §2.4.1「待补」 |

#### 3.8.3 空态文案清点（14 处，按 R25 允许保留）

`sidebar.dart:145`「还没有添加盘符」、`:219`「还没有钉固的集合」；
`settings.dart:136`「还没有文件夹」；`collections.dart:160/161`「还没有标签集合。/还没有手动集合。」、`:158`「当前还没有达到阈值的智能集合。」；
`home.dart:385/400/1568`「还没有试听过音频／还没有打开过文档／还没有可以编排的内容」；
`file_panel.dart:403/411`「还没有标签」、`:1258`「还没有同目录或相似的内容。」；
`folder_view.dart:161/167`「还没有接入任何驱动器／这里还没有内容」。

判定：全部是一句状态，形态上符合 R25 的空态口径。三处要单独看：
`file_panel.dart:469`（`暂无结论` / `自动分类已关闭`）是**状态值**，属例外③，不算提示；
`folder_view.dart` 是唯一「同一件事说三遍」的（`161`/`167`/`180`＋`187`，见 3.8.1 #11）；
`collections.dart:158`「当前还没有达到阈值的智能集合。」与同页 `125-129` 那颗 i 标（讲「最小规模」）是同一件事的两半，边界要划清。
「同一处有没有第二句解释」需要在清理时逐屏看一遍——本节只登记清单，不做判定。

---

## 4. 落地顺序与分批

排序原则：**纯数值 → 组件尺寸 → 语义色 → 描边状态 → 字体语义 → 光标 → 文档/死代码**。
每一批都要「改完就能过分析 + 能看一眼」，不合并成大爆炸。

### 批 1 · 纯数值替换（低风险，可批量）

- 范围：`EdgeInsets` 225 + `SizedBox` 130 + `fontSize` 177（只换标量，不动样式）+ `Radii` 9 + 描边宽度 1。
- **约 542 处 / 32 个文件**。
- 前置：在 `tokens.dart` 加 `FontSizes`（10/12/13/15/18/24，**D1 = A：值不变，不整段换 `Tx.*`**），`Insets` 已有。
- 方式：脚本生成 diff，按文件逐个人工过一遍（每屏都能一眼看出「间距没变」）。
- 校验：`flutter analyze`（error 0）+ 一张首页/画廊/预览截图对比。

### 批 2 · 组件尺寸单一来源（低–中）

- 范围：3.3 表 17 项 + `Control.*` / `Chrome.*` 两组 token。
- **D3 = A**：壳高收敛为四档 `24 / 28 / 32 / 38`（`Control.xs/sm/md/lg`）；本批只把**已经是这四档的值**换成 token，
  26/27/30/31/34 这几种「非四档」不在本批硬改（留给批 4 的视觉验收，因为会改变行高）。
- 约 60 处、8 个文件（`shell`/`sidebar`/`toolbar`/`common`/`filter_chips`/`batch_meta`/`collections`/`meta_editor`）。
- **⚠ 本批已按用户二次收窄（只改首页）重新切分**：表格里凡是**文件视图**（画廊/列表/文件夹/时间轴/月历/集合页）
  的几何条目**全部移到 §9 冻结（F3/F4/F6）**，本批只保留：工具栏/侧栏/状态栏/浮层等 **chrome 尺寸** + **首页**几何。

- **D6 = B 的落地拆分**：底部留白「列表 48 / 页面 64」中，
  `home`（首页）与 `settings`（非文件视图）照做；`gallery_view`/`virtual_grid`/`month_grid`/`timeline_day`
  的底部值**冻结**（§9 F6）。
- **D6 新增 R21：滚动区预留 `ScrollGutter`（12 视觉 / 24 命中）**——**只做首页那 2 处**，其余冻结：

  | 视图 | 滚动实现（文件:行） | 现状右侧 | 本批动作 |
  | --- | --- | --- | --- |
  | 画廊（瀑布/行式/网格） | `ScrollMemory`（`gallery_view.dart:120`） | 自绘 `SlimScrollbar`，`right: rightInset+2`、视觉宽 12（`scroll_memory.dart:509-516`） | ❄ 冻结（F3） |
  | 画廊列表视图 | `ListView.builder`（`list_view.dart:43`），padding 右 20 | 同上（经 ScrollMemory 包裹） | ❄ 冻结（F3） |
  | 文件夹视图 | `SingleChildScrollView`（`folder_view.dart:50`），padding 右 16 | Flutter 桌面默认 overlay 滚动条 | ❄ 冻结（F3） |
  | 时间轴 / 月格 | `SingleChildScrollView`（`month_grid.dart:77`、`timeline_day.dart:53`），padding 右 20 | 默认 overlay | ❄ 冻结（F3） |
  | 内容集合页 | `ScrollMemory` + `CustomScrollView`（`collections.dart:51/78`） | 同画廊 | ❄ 冻结（F3） |
  | **首页** | `ScrollMemory` + `SingleChildScrollView`（`home.dart:108/112`） | 同画廊 | ✅ `rightInset` 读 `ScrollGutter` |
  | 设置页 | `ListView`（`settings.dart:24`） | 默认 overlay，越出 20 gutter | ✅ 右 padding + `ScrollGutter`（非文件视图） |
  | 信息面板 | `SingleChildScrollView`（`inspector.dart:176`），padding 右 14 | overlay 压住内容右缘 | ❄ 冻结（预览/检查器侧，属"点进去之后"） |
  | 任务面板 | `Scrollbar` + `ListView`（`task_panel.dart:174-175`） | 显式 `Scrollbar`，宽度取主题 6 | ✅ 换 `ScrollGutter` + 预留（属于 chrome） |
  | 批量编辑 | `SingleChildScrollView`（`batch_meta.dart:484`） | 默认 overlay | ✅ 右 padding + `ScrollGutter`（属于对话框） |
  | 预览：胶片条（横向） | `SingleChildScrollView`（`preview.dart:159`） | overlay，压住最后一张 | ❄ 冻结（预览视图） |
  | 预览：信息列 / 文档页 | `preview.dart:593`、`2328`、`3283/3285`、`3359`、`3460` | overlay | ❄ 冻结（预览视图） |
  | 侧栏（展开/折叠/盘符面板） | `ListView` ×3（`sidebar.dart:96/342/1357`） | overlay | ✅ 右 padding + `ScrollGutter`（侧栏是 chrome） |

- 校验：`chrome_alignment_test.dart` 三条断言保留并加三条（第二行左缘 = 标题左缘；控件壳高 = `Control.*`；
  滚动区断言 A10）。
- **A10（新增）**：可滚视图的内容右边界 ≥ `ScrollGutter`；**验收必须拍「有滚动条 / 无滚动条」两态**，
  两态下正文左缘、卡片列数、行宽一致（不允许左右跳）。**本批只对首页/设置/侧栏/任务面板/批量编辑生效**。
- **另加：首页卡片比例 + `aspect` 口径修复（见 §7.4.1）**：先做 V0–V5、V10/V11（口径与行式公式，
  七个尺寸常量零改动，验收数字见 §7.4.3），再做 V6/V7（集合卡 4 格压进 `1/3–3`）、
  V8（媒体带同档等高）、V9（首页网格不再写死 0.78）、V16/V17（首页间距）；V6/V7 是**把四行/四列违规 case 替换成合规的 L2/L3**。
- **另加：弹出菜单几何（见 §8.5）**：`Overlay.menuSm/Md/Lg/Xl` 四个宽度 token、面板 padding 4、
  菜单项 `Control.sm`(28)/`Control.lg`(38)、内容基线 12（N2/N5/N6/N13/N15/N18/N19）。

### 批 3 · 语义色收敛（中，必须逐屏看）

- 范围：328 处颜色，104 个值 → 目标 ~20 个 token（`Pal` + `Ink` + `State`）。
- 优先顺序：琥珀 10 处 → 蓝 8 处 → 红/绿/橙/黄重复档 20 处 → 冷蓝底 6 处 → 白 alpha 200+ 处。
- 风险最高的一批（会改变「哪里是重点」），建议先只做「同一语义两种值」的合并，再动色相。

### 批 4 · 描边与状态（中）

- 范围：64 处 `Border.all/BorderSide`，删掉「常驻分层」那一半，只留四类（R3）。
- 与批 3 有耦合（浮层边界色），建议同一次视觉验收。
- **另加：菜单浮层与高亮（见 §8.5）**：面板统一 `bg3 + sheet + 1px line + 0x99000000/24/(0,10)`、
  删除重复的 `menuStyle()`、`MenuItemButton` 统一 `styleFrom`（28/38 高、7 圆角、h8 内边距）、
  分隔线 `height:1 + indent 12`、hover 与选中两档填充（N1/N3/N4/N8/N9/N11/N14）。

### 批 5 · 字体语义（中）

- 范围：213 处 `fontSize` 里的「整段样式」部分 + 59 处 `FontWeight.wNNN` → `Tx.*` / `Fw.*`；
  接通 `FontStack.resolve`。
- **更正**：接通 `resolve` 本身**像素零变化**（`pubspec.yaml` 只有 400/700，引擎已按同一规则匹配）。
  批 5 拆成两步：
  - **5a 接线 + 语义化（零视觉）**：换成 `Fw.*`、接上 `resolve`、清掉 7.5/8.5/9/11/17 五档野字号（这一步有视觉）。
  - **5b 补字重文件（有视觉，需前置条件）**：先把 `gallery_view.dart:430`、`list_view.dart:108`、
    `timeline_view.dart:375`、`timeline_picker.dart:111` 这 4 处「选中态只靠 `w600 vs w400`」改成
    「字重 + 填充/颜色」，否则补 600 后选中对比会从 700 vs 400 掉到 600 vs 400。
    准入门槛不满足，5b 不合入。

### 批 6 · 光标（低）

- 32 处声明全部改 `basic` + `HoverBuilder` 默认值改 `basic`；白名单清零（`click` 出现次数目标 = 0）。
- 补 §3.5 里标「偏弱」的 hover 态：`media_card:313/350`、`month_grid:147`、`timeline_picker:94`、`collections:409`。
- 断言：`src/app`、`src/ui` 内 `SystemMouseCursors.click` 出现次数 = 0（`resizeColumn/grab/grabbing` 除外）。

### 批 7 · 文档与死 token（低）

- `设计系统.md` 11 处漂移；删 29 个零引用 token（或补齐实现：焦点环、stagger、Elevation）。

### 断言清单（建议直接落成 `test/design_tokens_test.dart`）

- **A1** `src/app`、`src/ui` 不含 `EdgeInsets.<ctor>(数字…)`、`SizedBox(width|height: 数字)`、`BorderRadius.circular(数字)`、`Duration(milliseconds: 数字)`。
- **A2** `fontSize:` 只取 `FontSizes.*`；`src/ui` 不含 `FontWeight.wNNN`。
- **A3** `src/app`、`src/ui` 不含 `Color(0x…)`（颜色只能来自 `Pal/Ink/State`）。
- **A4** `Border.all/BorderSide` 只出现在四类白名单（输入框/选中环/浮层/校验）。
- **A5** `SystemMouseCursors.click` 只在 5 类白名单。
- **A6** 每个 token 至少被引用一次（死 token 会让下一个人选错）。
- **A7** 页面根 padding：`left == Insets.xl`、`bottom == Insets.x6l`。
- **A8** chrome 几何（沿用 `chrome_alignment_test.dart`）：标题左缘 / 第二行左缘 / 状态栏左缘 / 网格左缘四条线相等；折叠轨所有中心 = railWidth/2。
- **A9** 音频三级（R12）内容与出现条件。

---

## 5. 是否引入第三方主题库

**不建议。** 理由：

1. 现有 `Radii` 已经把硬编码从 179 降到 9 —— 说明「按角色命名 + 一条断言」这套办法对本项目有效，不需要换框架。
2. 真正的缺口只有三组：字号标量、白色 alpha 阶梯、控件尺寸族。加起来 ~20 个常量。
3. 引入 Material 3 `ThemeExtension` 或 shadcn 类主题会把颜色/尺寸决策推到运行时，而本项目的性能约束（大量卡片、逐帧取证）
   更希望是 `const` 值；`Pal`/`Tx` 全是 `const`，这是现状的优点。
4. 唯一值得借的机制是「死 token 检测 + 字面量白名单断言」，用 `flutter_test` 里的源码扫描就能做，不需要依赖。

---

## 6. 决定记录（已拍板）

6 项已由用户拍板，记在 **§0.1**。这里只留状态与后续：

| 编号 | 状态 | 备注 |
| --- | --- | --- |
| D1 | ✅ A | 只加字号标量，值不变（批 1） |
| D2 | ✅ A | 琥珀全删，状态色唯一值（批 3） |
| D3 | ✅ A | 四档 24/28/32/38（批 2） |
| D4 | ✅ C | 单色中性面 + 保留图标与扩展名；图标来源已核实（§3.7），可直接执行 |
| D5 | ✅ 改口径 | 全部回默认光标，白名单**清零**（批 6）；补 §3.5 的 hover 态 |
| D6 | ✅ B | 列表 48 / 页面 64；新增 R21 `ScrollGutter`（批 2） |

> 执行顺序：批 1 → 批 2 → （看一眼）→ 批 3/4 → 批 5 → 批 6/7。
> 批 1+2 不改变任何视觉（D6 的滚动区预留只改「预留宽度」，需按 A10 拍两态截图），可以同一条构建一起过门禁。

---

## 7. 卡片宽高比例（范围：**仅首页**）

> 用户症状原话：智能首页有些卡片「宽太长」；集合卡里的预览是四行卡片竖向堆在一起，所以「宽高比例特别大」；
> 没发现「高很长」的，但有也要杜绝。要的不是死尺寸，是「在可以操作的地方智能识别合适的宽高比例」——
> 例如首页某一栏今天推的都是竖屏比例，就把**整栏**高度拉长，而不是把竖图塞进横条里留白。

> **硬边界（用户 2026-12-18 二次收窄，写死的条款）**
>
> 用户原话：「我只叫你改首页的那些视觉效果。你别给我改全部文件点进去，以及视觉听觉那些点进去的视图类型。」
>
> **本节只做首页（智能首页各栏）。「全部文件」以及「视觉 / 听觉」点进去之后的视图类型与排布，一律不动。**
>
> 冻结范围（本节的改动不得触及）：
> 1. **不改视图种类**：瀑布流 / 行式 / 方形网格 / 时间轴 / 文件夹 / 月历，一个都不加、不删、不改默认。
>    ——**已作废（2026-12-23）**：「一个都不加」这一句不再成立，`table`（表格）视图由业主明确授权列入允许种类，见 §10.2。
> 2. **不改排序**：`kSorts`、`setSort`、分组方式全部不碰。
> 3. **不改列数**：`targetColW 208`、`target 172`、`targetH 260`、`2..12` 这些目标值与上下限都不动。
> 4. **不改骨架**：骨架屏结构、数量、尺寸不动。
> 5. **不改末行摆法**（文件视图内）：行式/瀑布流的末行填充逻辑冻结；首页自己的栏内摆法可以改。
>
> 因此下面两项**先后被解冻**（用户逐条放行，见 §7.5 P5/P6）：
> **F1** `aspect` 两套互逆口径的修正（「有真问题你就修，不要动这些文件视图的标准」）；
> **F2** 集合卡 4 格比例压进**对称区间 `1/3 – 3`**（「集合页就取消 4:1 吧。最多来个 3:1。横竖都一样。」）。
> 仍冻结的是 **F3**（文件视图滚动区预留）、**F5**（登记项）、**F6**（文件视图内边距微调），见 §9。
>
> **每条改动都标了「范围」**：`首页` = 本批执行；`冻结` = 移入 §9，等批准。§7.4 按这个口径一分为二。

> 补充澄清：这是**修首页的视觉 bug**，不是换布局。首页网格仍是网格（列宽目标 150、2–8 列都不动），
> 只是把写死的 `w × 0.78` 换成内容档位；首页媒体带的固定 218 高换成按内容档；首页内部间距层级统一。

> **F1 已解冻（用户 2026-12-18 放行）**：「行式排布固定高度，只能通过降低宽来保证缩略图比例的呈现，
> 这个本来就是无可争议的事……有真问题你就修。不要动这些文件视图的标准。」
>
> **修法边界（验收条款，逐条可查）**：
> 1. **行高不变**：`targetH = 260`、`maxH = targetH × 1.8 = 468`、`minRowHeight 150`、`maxRowHeight 302` 这些**参数一个不改**。
> 2. **列数算法不变**：`targetColW 208`、`target 172`、`home 150`、`2..7 / 2..12 / 2..8` 的 clamp 一个不改。
> 3. **骨架不变**：`GallerySkeleton` 用固定 `cardW/cardH` 排（`gallery_view.dart:242-259`），**不读 `aspect`**，
>    所以改动前后骨架逐像素相同。
> 4. **视图种类、排序、列数默认值不变**；瀑布流/方形/月历/时间轴的公式与参数一律不碰。
> 5. **行式**：固定行高，**宽度按比例收缩**（`w = h × aspect`）——这正是现状缺的行为：
>    竖图被算成 1.39 横放，等于「用拉宽凑行高」。
> 6. **末行不拉伸**：按已定的**留白**处理，保持列宽/档位宽。
> 7. **口径统一 `aspect = w/h`**（`models.dart:142`、`classify.dart:221`、`preview.dart:1728`、`AspectRatio` 都是这个口径）；
>    默认值归一：`image 0.75 / svg 0.8 / video 1.778 / pdf 0.71 / text 0.75`。
>
> 验收：同一张竖图（0.72）在行式里**不再被横放**；行式与瀑布流对同一张图**朝向一致**；
> 行高参数、列数、骨架的实测值**改动前后相同**（数字见 §7.4.3）。
>
> **集合页四行竖排（F2）仍然冻结**，等单独点头。

### 7.1 现状测绘

计算基准：**内容宽 W = 1340**（1920 窗口 − 侧栏 236 − 页面 gutter 20×2，未开信息面板），
`density = 1.0`。换窗口宽度时按公式缩放。

先说一个前提事实：**`aspect` 字段今天有两套互逆的口径**（详见 §7.4 V0/V1），
所以下表「实测比例」在行式与瀑布流下会差一个倒数。表里的区间按代码里的**实际输出**算。

| # | 类型 | 宽由谁决定 | 高由谁决定 | 比例区间（宽:高） | 典型值 | 问题 |
| --- | --- | --- | --- | --- | --- | --- |
| C1 | 主网格·行式（`galleryLayoutRows`） | 行内分配，**最后一张吃剩余宽** | 目标行高 260，按行宽反解后 clamp ≤468，超过回退 260 | 0.48 – 2.38；**末行剩 1–2 张时 3.74 – 5.15** | 1.39 | **宽过长**（末行结构性拉宽） |
| C2 | 主网格·瀑布流（`galleryLayoutCols`） | 列宽 208 目标，2–7 列 | 列宽 ÷ 比例 | 0.42 – 2.40 | 0.72（竖图） | 竖图正常；口径反了会翻成 1.39 |
| C3 | 主网格·方形（`galleryLayoutSquare`） | 172 目标，2–12 列 | = 宽 | 1.00 | 1.00 | 无 |
| C4 | 音频行（全部是音频时的行式） | 176–620，**按时长**编码 | 固定 `kAudioRowHeight` = 124 | 1.42 – 5.00 | 3.40 | **宽过长为设计意图**（宽度=时长） |
| C5 | 分区/时间轴行式（`sections.dart _planRows`） | 高 ÷ 比例 | 150 – 302 | 0.48 – 2.38 | 1.39 | **宽过长**（竖图变宽条） |
| C6 | 月历日期格（`month_grid.dart`） | `(W−36)/7` ≈ 186 | 固定 144 | 1.29 | 1.29 | 格本身合理；内嵌预览 0.87 – 1.46 |
| C7 | 集合卡封面（`CollectionCard`） | 列宽（`AspectRatio(1)`） | = 宽 | 1.00 | 1.00 | 无 |
| C8 | 集合卡封面里的 4 格（`CoverMosaic`） | 见 §7.3 | 见 §7.3 | **0.25 / 0.60 / 1.00 / 1.20 / 4.00** | 4.00（`layout 2`） | **宽过长 4:1**；反向 **高过长 0.25** |
| C9 | 首页媒体带（`_StripBody`） | `flex 22` + 4×`flex 10` | 固定 `Rows.strip` = 218 | hero **2.13**，其余 **0.97** | 2.13 / 0.97 | 同行参差 2.2× |
| C10 | 首页网格（`_GridBody`） | 列宽目标 150，2–8 列 | `w × 0.78` | 1.28 恒定 | 1.28 | 与内容无关（竖图被裁） |
| C11 | 首页列表行（`_ListBody`） | 撑满 | 内容行数 | — | — | 不涉及 |
| C12 | 重复项瓦片（`dups_view.dart`） | 固定 64 | 固定 64 | 1.00 | 1.00 | 无 |
| C13 | 检查器缩略图（`inspector.dart:185`） | 面板宽 − 28 ≈ 284 | `4/3` | 1.33 | 1.33 | 横图被裁、竖图更甚 |
| C14 | 预览胶片条（`preview.dart:77-78`） | 单元 66 | 66×96，内部 58×88 | 0.66 | 0.66 | 竖条恒定，横图被裁 |
| C15 | 预览视频舞台（`preview.dart:1726`） | 真实 `width/height` | 回退 16:9 | 内容真实值 | 1.78 | **唯一口径正确的消费者**，可作基准 |

**已确认的现状事实（不是形容词）**：

**范围标记**（按二次收窄后的口径）：**只有 C9 / C10 / C11 属于首页，本节处理**；
C1–C8、C12–C15 全部 `冻结`（记录，不改）。其中 C1–C6 是「点进去之后」的视图，C7/C8 是集合卡内部，
C12–C15 在预览/检查器/重复页里，都不在本次授权范围内。

- 行式（C1/C5）在 `W=1340`、统一比例 a 时输出 `卡片比例 = 1/a`。竖图 a=0.72 → 卡片 **1.39**（横着放）；
  末行剩 1 张 → `1340×260` = **5.15**；剩 2 张 → `971×260` = **3.74**。
- 瀑布流（C2）在 a=0.72 时 `216.7×301` = **0.72**（竖着放）。**同一个文件在两种模式下一横一竖。**
- 集合卡 4 格有 **25%** 的概率落在 `layout 2`（四行竖排，每格 4:1），**25%** 落在 `layout 3`（四列竖排，每格 0.25）。
- 首页媒体带 hero 2.13 与旁边四张 0.97 **在同一行**。
- 视频默认比例 `0.5625`（=`defaultAspect` 的 video 档，实际是 9:16 竖屏）与 `preview` 的 16:9 回退互相矛盾。

### 7.2 比例规则（R22）

**R22 比例档位化，整栏变档**。卡片比例只允许取下列**档位**之一，且**同一栏/同一组只能用一档**：

```
1:1   = 1.000     4:5 = 0.800     3:4 = 0.750     2:3 = 0.667
4:3   = 1.333     3:2 = 1.500     16:9 = 1.778
```

#### 7.2.1 为什么量化成七档，而不是「每张图用自己的真实比例」

这不是审美选择，是**行式布局的数学约束**：

1. **行式是等高的**（`geometry_engine.dart:328-349` 一行只有一个 `h`）。真实比例连续变化时，
   要在同一行里塞下不同比例的图，只能让**宽度**连续变化；而宽度和必须精确等于行宽，
   于是最后一张吃剩余宽（现 `:336-338`）。只要比例连续、行宽不整除，右缘就必然对不齐——
   49.7 / 51.3 / 48.9 这种宽度在 165Hz 屏上肉眼可见「参差一列」。
2. **等高 + 连续比例 = 至少一张被拉伸**。要么最后一张变 4:1（现在的 bug），
   要么所有卡按同一比例裁切（那等于放弃了「按内容识别」）。量化档位让「同一行同高、同档同宽」同时成立，
   宽度取整误差只落在最后一张，且 ≤2px。
3. **七档覆盖真实素材**：手机竖拍 3:4 / 4:5、竖屏视频 2:3、相机横拍 3:2、屏幕截图与视频 16:9、方形 1:1。
   相邻两档相差 **15%–20%**（0.667→0.75→0.8→1.0→1.333→1.5→1.778），
   小于这个间隔人眼分辨不出「为什么这两张不一样高」，大于这个间隔又不够用——七档是这个区间的自然解。
4. **七档能和现有列宽整除**：`targetColW 208`、`home 150`、月历 186、集合 S 在这些宽度下，
   七档产生的高度都是整数像素（208×1.5=312、208×0.75=156、150×1.333=200），不需要亚像素对齐。
5. **防止「连续比例」带来的抖动**：真实比例是随缩略图陆续到达而变化的（一张 1.41 的图解码后可能变成 1.39）。
   连续比例会让整栏高度每来一张图就重排一次；量化 + 中位数 + 命中率阈值 + **连续两次一致才生效**，
   才能做到「滚动中不跳」。

对应的算法约束（与本节下方算法的第 1–10 条一一对应）：中位数选档（抗极端值）+
命中率 ≥55% / 35–55% 折中 / <35% 取较方档（抗混排）+ 样本 <8 回退默认（抗冷启动）+
连续两次一致（抗抖动）+ **只许整栏/整组变档**（抗参差）。

每类的允许区间（超出即视为违规，不是「可接受偏差」）。
**本批只有 C9 / C10 / C11 三行生效（✅）**，其余保留为目标值、随 §9 一起冻结（❄）：

| 类型 | 允许档位 | 范围 | 说明 |
| --- | --- | --- | --- |
| C1 主网格行式 | 2:3 … 16:9，且**单卡 0.6–1.8** | ❄ 冻结 | 末行也要守住，不许 3.7+（§9 F4） |
| C2 瀑布流 | 2:3 … 3:2（0.667–1.5），**允许竖图单独到 1:2** | ❄ 冻结 | 瀑布流的竖图是意图 |
| C3 方形 | 1:1 | ❄ 冻结 | 不变 |
| C4 音频行 | 2:1 … 5:1 | ❄ 冻结 | 宽度编码时长，是唯一例外 |
| C5 时间轴 | 2:3 … 16:9 | ❄ 冻结 | 同 C1 |
| C6 月历格 | 4:3 … 3:2（格），内嵌预览 0.75–1.5 | ❄ 冻结 | 日历格必须等宽等高 |
| C7 集合封面 | 1:1 | ❄ 冻结 | 不变 |
| C8 封面 4 格 | **1/3 – 3**（对称，护栏） | ✅ **已解冻** | 4 种拼法 L0–L3 全部合规（§7.3）——**已作废（2026-12-23）**：最终 2 种，见 §10.3 |
| **C9 媒体带** | 4:5 … 3:2 | ✅ **首页** | hero 与其余**同档** |
| **C10 首页网格** | 4:3 … 3:2 | ✅ **首页** | 由内容档决定，不再写死 0.78 |
| C12 重复瓦片 | 1:1 | ❄ 冻结 | 不变 |
| C13 检查器 | 4:3 … 3:2 | ❄ 冻结 | 由内容档决定 |
| C14 胶片条 | 4:5 … 1:1 | ❄ 冻结 | 不变（0.66 落在 2:3），登记即可 |
| C15 预览视频 | 真实值 | ❄ 冻结 | 基准 |

**「内容驱动栏高」算法**（以栏/组为单位，不是逐卡）：

1. **取样**：取该栏当前可见 + 下一屏共 `N` 个条目里**已解码**的 `aspect`（w/h）。
   未解码、`null`、默认值来源的不进样本（否则默认值会污染档位）。
2. **清洗**：丢弃 `< 0.4` 或 `> 2.5` 的异常值；剩余为有效样本 `S`。
3. **不足回退**：`|S| < 8` → 用该类型默认档（媒体 3:4，文档 4:3，音频横条）。
4. **求中心**：取 `S` 的**中位数** `m`（不用均值，避免一张全景图拉偏）。
5. **判档**：在允许档位里取 `|log(m / 档)|` 最小的一档 `B0`。
6. **命中率校验**：统计落在 `B0 ± 0.08` 内的样本占比 `p`。
   - `p ≥ 0.55` → 采用 `B0`；
   - `0.35 ≤ p < 0.55` → 采用 `1:1`（横竖混排的折中档）；
   - `p < 0.35` → 采用 `B0` 与该栏上一档之间的**较方**者（防止一张极端图定调）。
7. **整栏生效**：栏高 = 列宽 ÷ 档位；**同一行内所有卡片用同一个高度**，宽度按 `w = h × 档` 分配，
   取整误差只落在最后一张（且不超过 ±2px）。**禁止同一行内逐卡参差。**
8. **抖动抑制**：档位切换需要连续两次计划一致才生效；滚动中不重排（沿用现有
   `_widthSettleMs = 150` 与「缩略图 aspect 到达不重排」的原则，`sections.dart:38-39`）。
9. **边界**：比例仍 clamp 在 `[0.42, 2.4]`（引擎现有范围），但**档位本身**必须落在上表区间；
   单张超宽/超高的图用 `BoxFit.cover` 裁切表达，**不许拉宽或拉高容器**（与 R2 一致）。
10. **不得逐卡参差**：任何「最后一张吃剩余宽」的实现都要加 `max(1.0, 档位上限 × h)` 上限，
    超出部分留白或重新分档，而不是把卡片拉成 5:1。

### 7.3 集合卡四格预览（✅ 已解冻，4 种合规拼法）——**已作废（2026-12-23）**：最终 2 种，见 §10.3

> 用户 2026-12-18 三次拍板演变（每一步都取代前一步，最终 P8）：
> 1. 「集合页就取消 4:1 吧。最多来个 3:1。横竖都一样。」→ P6（对称 `1/3 – 3` 护栏，保留 4 种拼法）
> 2. 「去除四竖和四横。」→ P7（临时方案：直接删除，只留 2 种）
> 3. 「集合卡多几种拼法吧」→ **本条 / P8**（最终：恢复 4 种，替换违规 case 为合规的 L2/L3）
>
> **P8（最终）**：集合卡有 **4 种拼法**，每拼法的每一格比例都在对称区间 `[1/3, 3]` 内。
> 四种视觉各不相同，不会被误认成同一种。
> **不动**：封面 `AspectRatio(1)`、集合页网格列数、卡片高度、骨架、间距、排序。
> `1/3 – 3` 继续作护栏——**任何新增拼法必须先满足此约束**才能进入。
>
> **已作废（2026-12-23）**：P8 的「4 种拼法」被业主推翻——他本人删掉了「四行竖排 / 四列竖排」
> 两个 case，最终态是 `% 2` 的 **2 种拼法**；本节 4 种方案只作历史记录，见 §10.3。
> `1/3 – 3` 护栏对剩下的 2 种仍然有效。

现状（`collections.dart:768-809`）：拼法由 `(seed ~/ 7) % 4` 决定，四选一。
——**已作废（2026-12-23）**：现为 `(seed ~/ 7) % 2`，只剩 2 种拼法，见 §10.3。

#### 改前：4 种里 2 种违规

| 拼法 | 每格尺寸（封面边长 S） | 单格比例 | 概率 | 判定 |
| --- | --- | --- | --- | --- |
| `layout 0` 2×2 | `S/2 × S/2` | **1.00** | ~25% | ✅ |
| `layout 1` 左一右三 | 左 `0.6S × S` / 右 3 格 `0.4S × S/3` | **0.60 / 1.20** | ~25% | ✅ |
| `layout 2` 四行竖排 | `S × S/4` | **4.00** | ~25% | ❌ 超上限 |
| `layout 3` 四列竖排 | `S/4 × S` | **0.25** | ~25% | ❌ 低于下限 |

#### 改后：4 种全部合规（几何穷举）

约束：1:1 封面、4 张小图、每格 `w/h ∈ [1/3, 3]`。
在 `S × S` 正方形里，能切出的"每格比例合规且视觉可辨识"的切法正好有这 4 种
（几何上证明：**等距四行/四列恒等于 4.00 / 0.25，无解**；
可行解只有"不等距切割"——即每行/每列 flex 不同）。

| ID | 切法（Flutter 结构） | 各格比例（精确） | 视觉特征 |
| --- | --- | --- | --- |
| **L0** | `Column([ Row([E,E]), Row([E,E]) ])`，flex 全 1 | 1.00 × 4 | 4 格均等 |
| **L1** | `Row([ E(flex:3, cell), E(flex:2, Column([E,E,E])) ])` | 0.60（左）+ 1.20 × 3（右） | 左 1 大竖块 + 右 3 细横条 |
| **L2** | `Column([ E(flex:2, Row([E,E])), E(flex:1, Row([E,E])) ])` | 0.75 × 2（上）+ 1.50 × 2（下） | 上两格偏竖 + 下两格偏横 |
| **L3** | `Column([ E(flex:2, Row([E,E,E])), E(flex:1, cell) ])` | 0.50 × 3（上）+ 3.00（下） | 上 3 细竖排 + 下 1 满幅横条 |

全部落在 `[1/3, 3]` 区间内。

**前后对比**：

| 指标 | 改前 | 改后 |
| --- | --- | --- |
| 拼法总数 | 4 | 4 |
| 合规拼法数 | 2 | **4** |
| 违规 | L2=4.00, L3=0.25 | **无** |
| 概率分配 | 各 ~25% | 各 ~25%（`% 4` 保留） |
| 图数/封面 | 4 张 | **4 张**不变 |
| 尺寸来源 | `AspectRatio(1)` | **不变** |
| 集合页列数 | — | **不变** |
| 骨架 | — | **不变** |

#### 为什么几何上解不唯一

- 四行**等距**：每行高 `S/4`、宽 `S` → 比例恒 `4.00`，无解。要 ≤3，只能用 flex 把每行变矮（flex > 1），那就是 L3 的"上 3 + 下 1"而不是"四行"。
- 四列**等距**：每列宽 `S/4`、高 `S` → 比例恒 `0.25`，无解。同理，L1 就是把它变成"左 1 + 右 3"。
- 任何"n 等份横排或竖排"只要 n≥4 就必违规，因为 `n≥4 → 1/n ≤ 0.25 → 比例 = n ≥ 4`。
- 所以"4 格 4 种拼法 + 全部合规"的解空间只有：**L0（均等分）、L1（左大右三小）、L2（上宽下窄 2×2）、L3（上三小下一大）**——正好 4 种，没有第 5 种。

#### 代码改动

`collections.dart:739-809`：
- `layout` 由 `(seed ~/ 7) % 4` **保留**（概率不变，四种拼法各 ~25%）
- 重写 `switch` 的 4 个分支：L0 一行不动，L1 一行不动，L2 / L3 新增两个 case 替换原来的 L2（四行）/ L3（四列）
  ——**已作废（2026-12-23）**：最终 `switch` 只有 2 个 case，见 §10.3。
- 取样仍是 `_pick(view)` 取 4 张（`sample[0..3]`），**不变**
- gap=2.0 **不变**
- cell 闭包、`shade(idx)` 明度轮换、`SizedBox.expand` 全部不动

#### 验收

- 任一集合卡封面 4 格比例实测值 ∈ `[1/3, 3]`
- 4 种拼法全部存在（`switch` 4 个 case），概率各 ~25%
  ——**已作废（2026-12-23）**：验收改成 2 个 case，见 §10.3。
- 集合页网格列数、卡片高度、封面尺寸来源、骨架、间距、排序均未在 diff 中出现
- `git diff` 不含 `AspectRatio(1)`、`GridView.count`、`cell(4)` 这类行

#### 7.4.1 本批执行（首页 + F1 口径修复）

| # | 文件:行 | 现状 | 应落到 | 方向 | 风险 |
| --- | --- | --- | --- | --- | --- |
| V0 | `thumbs.dart:673`、`thumbs.dart:787` | `aspect = h / w`（与 `models.dart:142` 的 `w / h` 相反） | 统一 `aspect = w / h` | — | **P0**（F1 已解冻） |
| V1 | `media_card.dart:413` | `item.aspect = result.aspect`（把 h/w 写回字段） | 配合 V0 改写入口 | — | P0 |
| V2 | `geometry_engine.dart:340`（行式） | `w = h / aspect`（比例被取倒数） | **`w = h * aspect`**：固定行高、宽度收缩 | 宽过长 | **P0** |
| V3 | `sections.dart:52`（行式·时间轴） | 同 V2 的 `h / aspect` | `h * aspect` | 宽过长 | P0 |
| V4 | `geometry_engine.dart:374-377` | 末行 1–2 张回退 260 高、最后一张吃满宽 → 3.74 / 5.15 | **留白**：保持列宽/档位宽，不拉满整行 | **宽过长** | P1 |
| V5 | `geometry_engine.dart:336-338` | 最后一张 `rest.clamp(1, width)` | 上限 = `h × 档位上限`（≤16:9），超出留白 | 宽过长 | P1 |
| V10 | `sections.dart:215-225` | `video 0.5625` / `pdf 1.32` 两套口径 | `video 1.778`、`pdf 0.71`、`image 0.75` | **高过长** | P1 |
| V11 | `sections.dart:213` | `audioAspectOf = 1.9` 用于混排行 | 混排行用 4:1（`audioWidthOf` 已编码时长） | 高过长 | P2 |
| V6 | `collections.dart:795-801` | `layout 2` 四行，单格 4.00 | **替换为 L2**：上 flex:2 下 flex:1 的 2×2（0.75 / 1.50） | **宽过长** | P1 |
| V7 | `collections.dart:802-808` | `layout 3` 四列，单格 0.25 | **替换为 L3**：上 3 细竖 + 下 1 满幅（0.50 / 3.00） | **高过长** | P1 |
| V8 | `home.dart:1131-1143` | `flex 22` vs 4×`flex 10`，同行 2.13 与 0.97 | 栏高按内容档；hero 与其余**同档等高**（§7.2 第 7 条） | 宽过长 / 参差 | P1 |
| V9 | `home.dart:1186` | `height: w * 0.78` 写死 | 内容档驱动（4:3 / 3:2），列宽目标 150 与 2–8 列**不动** | 无（但违反 R22） | P2 |
| V16 | `home.dart` 各栏之间 | 栏间距 40 / 32 / 8 混用（`home.dart:70/77/100`） | 统一到 `Insets` 两档：栏间 `x5l`、栏内 `sm` | 无 | P2 |
| V17 | `home.dart:1441` 等 | 媒体带名字层内边距 `8,18,8,6`，网格卡是 `12,0,12,8` | 首页内统一 12 / 8（R22 附带的间距层级） | 无 | P3 |

> V18（新增，随 F1 一起）：`geometry_engine.dart:307-311` 的 clamp 区间 `[0.42, 2.1] / [0.42, 2.4]`
> **保留不动**（它是「标准」的一部分），只改公式方向与写入口径。

#### 7.4.2 冻结（等用户批准，见 §9）

| # | 文件:行 | 现状 | 应落到 | 方向 | 冻结原因 |
| --- | --- | --- | --- | --- | --- |
| V12 | `inspector.dart:186` | `4/3` 固定 | 登记 | 无 | 预览视图 |
| V13 | `preview.dart:77-78` | 胶片条 66×96（0.69） | 登记 | 无 | 预览视图 |
| V14 | `month_grid.dart:120` | 格 144 固定（1.29） | 登记 | 无 | 文件视图 |
| V15 | `dups_view.dart:348-349` | 64×64 | 登记 | 无 | 重复页 |

#### 7.4.3 验收数字：口径修复前后（证明「标准没动」）

条件：内容宽 `W = 1340`、gap 8、竖图 `aspect = 0.72`（手机竖拍）、density 1。

| 指标 | 改前 | 改后 | 结论 |
| --- | --- | --- | --- |
| 行式目标行高 `targetH` / 上限 `maxH` | 260 / 468 | 260 / 468 | **参数不变** |
| 行式·单行容纳张数 | 4 | 8 | 变（宽度收缩后每张更窄，行装得下更多——不是标准变化） |
| 行式·实际行高 | 238.5 | 229.9 | 在 260 目标带内，仍是「贴近 260、不超 468」 |
| 行式·竖图单卡 | `331 × 238.5` = **1.39（横放）** | `165.5 × 229.9` = **0.72（竖放）** | **bug 修复点** |
| 行式·末行剩 1 张 | `1340 × 260` = 5.15 | 宽 = `260 × 1.778` ≈ 462，其余留白 | 不再拉伸 |
| 瀑布流·列数（208 目标） | 6 | 6 | **不变** |
| 瀑布流·列宽 | 216.7 | 216.7 | **不变** |
| 瀑布流·竖图高度 | 301（扫描期）/ 156（被判成横图时） | 301 | **朝向与行式一致** |
| 方形网格·列数（172 目标） | 7 | 7 | **不变** |
| 首页网格·列数（150 目标，2–8） | 8 | 8 | **不变** |
| 骨架（`GallerySkeleton`） | 固定 `cardW/cardH` 占位 | 同 | **不读 aspect，逐像素相同** |
| 视图种类 / 排序 / 分组 | — | — | **不变** |

> 一句话：**参数表（260/468/150/208/172/2..8）一行没改**；变的只有「按这些参数算出来的宽度」——
> 这正是用户说的「固定高度，用降低宽来保比例」。



**落地顺序（本批）**：**V0 → V1 → V2/V3 → V4/V5 → V10/V11**（口径修复，先做，否则首页档位读的是翻转过的数据）
→ **V6/V7**（替换违规 case：四行→L2、四列→L3，4 种拼法全合规）→ V8 → V9 → V16 → V17（首页）。V12–V15 只登记。

**改动性质与范围**：

| 性质 | 条目 | 范围 | 说明 |
| --- | --- | --- | --- |
| 口径（`aspect` 定义/写入） | V0、V1、V10、V11 | ✅ **已解冻** | 只改定义与写入；`defaultAspect` 归一 |
| 比例公式（乘除方向） | V2、V3 | ✅ **已解冻** | 固定行高、宽度收缩；`targetH/maxH/208/172` 全部不动 |
| 末行/上限 | V4、V5 | ✅ **已解冻** | 末行留白、不拉伸 |
| 首页栏高按内容档 | V8、V9 | ✅ 首页 | 列宽目标 150、2–8 列、排序、骨架全部不动 |
| 首页间距层级 | V16、V17 | ✅ 首页 | 只改首页内部的 padding |
| 卡片内部比例 | V6、V7 | ✅ **已解冻** | 替换违规 case：四行→L2（flex:2+1 上宽下窄）、四列→L3（上三细竖+下一大幅）；封面、列数、骨架不动 |
| 仅登记 | V12–V15 | ❄ 冻结 | 预览/检查器/重复页/月历 |

> **口径（F1，已解冻并执行）**：统一为 `aspect = w/h`。它同时符合 `models.dart:142`（扫描期 `w/h`）、
> `classify.dart:221` 的分桶阈值（`<0.75` 记为竖）、`preview.dart:1728`（`w/h`）与 Flutter `AspectRatio` 语义
> ——四处已经是这个口径，只有 `thumbs.dart` 的两处写入与行式的两条公式是例外。
> `defaultAspect` 一起归一：`image 0.75 / svg 0.8 / video 1.778 / pdf 0.71 / text 0.75`。
> **用户已知情并认可**：全部文件里竖图/视频的朝向会翻转一次——那正是修 bug 的结果，不是副作用。

**断言建议**：

- **A11**（✅ 本批）`aspect` 的定义只有一处：`ThumbResult.aspect` 与 `MediaItem.aspect` 都必须 `== w/h`，
  源码里不再出现 `height / width`。
- **A13**（✅ 本批）任一布局产出的 `cardWidth / cardHeight` 落在该类型区间内（几何单测：竖图 0.72、
  横图 1.778、方形 1.0，各跑末行 1/2/3 张）。
- **A14**（✅ 本批）首页同一栏内所有卡片 `cardHeight` 相等，偏差 ≤0.5px。
- **A19**（✅ 本批）行式单卡 `w/h` 与输入 `aspect` 之差 ≤1%；同一 `aspect` 在行式与瀑布流下
  产出的 `w/h` 同向（都 <1 或都 >1）。
- **A20**（✅ 本批）`targetH 260 / maxH 468 / minRowHeight 150 / maxRowHeight 302 / targetColW 208 /
  target 172 / home 150` 这七个常量在 diff 中**零改动**（用 `git diff` 断言这些行没被碰）。
- **A21**（✅ 本批）集合卡**4 种拼法全部合规**（`switch` 4 个 case 全在）；
  实测比例：`L0 1.00×4` / `L1 0.60 + 1.20×3` / `L2 0.75×2 + 1.50×2` / `L3 0.50×3 + 3.00`；
  所有值 ∈ `[1/3, 3]`；源码中不再存在「满幅 S 宽 + S/4 高」的行切或「满幅 S 高 + S/4 宽」的列切
  （grep 断言：无 `S*0.25` 尺寸写死的格子）。
  ——**已作废（2026-12-23）**：A21 改为只断言 2 种拼法，见 §10.3。

### 7.5 决定记录（已拍板）

| # | 决定 | 状态 |
| --- | --- | --- |
| P1 | 集合卡有 **4 种拼法，全部合规**（L0 2×2 / L1 左大右三 / L2 上宽下窄 2×2 / L3 上三小下一大） | ✅ **已解冻执行**（P8：`1/3–3` 护栏 + 4 种视觉可辨识拼法）；**已作废（2026-12-23）**：最终 2 种，见 §10.3 |
| P2 | **七档够用**；且**不改视图**（种类/排序/列数/骨架） | ✅ |
| P3 | 末行剩 1–2 张 = **留白** | ✅ **已解冻执行**（行式 V4/V5） |
| P4 | **范围收窄：只做首页**；「全部文件 / 视觉 / 听觉」的视图类型与排布一律不动 | ✅（§7 顶部硬边界，§9 冻结清单） |
| P5 | **F1 解冻**：`aspect` 口径修复（有真 bug 就修，但不动文件视图的标准） | ✅ 执行，验收见 §7.4.3 |
| P6 | 集合页取消 4:1，最多 3:1（对称区间 `1/3 – 3`）——**保留为护栏** | ✅ |
| P7 | 一度考虑「直接删除四行/四列」（P7 临时方案） | ✅ **后来成为最终态**（2026-12-23 业主自己删的，见 §10.3） |
| P8 | **最终**：集合卡有 **4 种拼法全合规**（L0–L3）；`switch` 保留 4 个 case、概率各 ~25% | ❌ **已作废（2026-12-23）**：最终 2 种（`% 2`），见 §10.3 |

---

## 8. 弹出菜单 UI（批 2 / 批 4 追加）

> 用户原话：「弹出菜单里面的 UI 也得优化。高亮显示的直接就是选中区域，而且选中区域里面对于内容是没有 padding 的，
> 就导致很丑。把选中高亮区域变成有圆角的形式。试着发现其他问题并把这些问题也解决。」
>
> 拆成两条明确缺陷：**①高亮是整行矩形、左右直贴菜单边缘；②高亮区内的内容没有内缩。**

### 8.1 弹层清单（按实现分三类）

| # | 位置 | 实现 | 宽度 | 内边距 | 行高 | 高亮 | 键盘 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| M1 | 工具栏·筛选（`filter_chips.dart:6`） | 自绘 Column + chip | **292** 写死 | 10/8/10/12 | chip 23、按钮 30 | chip 自绘（`0x06FFFFFF`→`accent2`） | **无** |
| M2 | 工具栏·排序（`toolbar.dart:188`） | `MenuItemButton` | child 写死 **210** | 框架默认 12 | 框架默认 **48** | 框架默认（4 圆角） | 有 |
| M3 | 工具栏·分组（`toolbar.dart:222`） | `MenuItemButton` | child 写死 **240** | 框架默认 12 | 框架默认 **48** | 框架默认 | 有 |
| M4 | 侧栏·关注度（`sidebar.dart:601`/`618`） | 自绘 Column | **246** 写死 | 10/8/10/6 | 内容驱动 | **无** | **无** |
| M5 | 侧栏·类型（`sidebar.dart:853`） | 裸 `GestureDetector` 行 | **286** 写死 | h10 v7 | ≈27 | **无圆角、无 margin、无 hover** | **无** |
| M6 | 侧栏·盘符树（`sidebar.dart:1320`） | Column + ListView | **304×420** 写死 | ListView 4/6/4/8 | `_FolderNode` 自定 | 行自带填充 | **无** |
| M7 | 集合卡·菜单（`collections.dart:844`） | `MenuItemButton` | 内容自适应 | 框架默认 12 | 框架默认 **48** | 框架默认 | 有 |
| M8 | 检查器·菜单（`inspector.dart:255`） | `MenuItemButton` | 内容自适应 | 框架默认 12 | 框架默认 **48** | 框架默认 | 有 |
| M9 | 任务面板·菜单（`task_panel.dart:54`） | `MenuItemButton` | 内容自适应 | 框架默认 12 | 框架默认 **48** | 框架默认 | 有 |
| M10 | 右键上下文菜单（`context_menu.dart:129`） | 自绘 Overlay | **198** 写死 | 面板 6、项 margin 4 + padding 8 | 30 | **有**：margin 4、radius `Radii.control`、hover `0x0FFFFFFF` | 仅 Esc |

**M10 是目标形态的范本**（`context_menu.dart:255-262`：`margin: horizontal 4`、`padding: horizontal 8`、
`borderRadius: Radii.control`、悬停填充）。问题集中在这张表里其余 9 处，尤其 M2/M3/M7/M8/M9 用的是 Material 默认值。

### 8.2 规则（R23 菜单项几何 / R24 浮层一致性）

**R23 菜单项高亮几何**

1. **高亮块距菜单边缘 4px**（面板 padding = 4，不再用 8）。
2. **高亮块圆角 = `Radii.control`**（7），与控件同一档；不再用框架默认的 4。
3. **内容与高亮块共享同一套左右内边距**：高亮块内 `padding: horizontal 8`；图标与文字之间 `8`；
   文字左缘 = 面板左缘 + 4 + 8 = 12，**标题、分组头、分隔线都以这条 12 为基准线**。
4. **hover 与选中是两档**：hover = `Ink.hover`（`0x12FFFFFF`）；选中 = `Ink.selected`（`0x1FFFFFFF`）**加**前景提到 `Pal.accent2`。
   现状排序/分组菜单只有文字变色 + 对勾，没有填充档 —— 补上。
5. **分隔线不跨满高亮块**：`margin: horizontal 12`、`height: 1`、`Pal.line`；不得用 `Divider(height: 12)` 靠高度凑间距。
6. **首尾项**：第一个 item 顶部距面板边 4（与项间一致），最后一个同理；不得留 8/10 的额外空白。
7. **项高落进 D3 四档**：单行 = `Control.sm` 28；带副标题/两行 = `Control.lg` 38；图标 14 / 文字 12。
8. **宽度只用 token**：`Overlay.menuSm 210 / menuMd 240 / menuLg 292 / menuXl 304`；禁止在 child 里 `SizedBox(width: 210)` 撑宽度
   （那会让高亮块宽度随内容变化，菜单宽度抖动）。

**R24 浮层一致性**

- 面板：`Pal.bg3` + `Radii.sheet`(12) + **1px `Pal.line` 边界** + 阴影 `0x99000000 / blur 24 / offset (0,10)`。
  `MenuAnchor` 现在的 `elevation: 24`（框架阴影、无描边）与右键菜单（有描边+自定义阴影）是两套，统一成一套。
- 画布外点关闭、Esc 关闭、**上下键移动 + Enter 触发**：三项对所有菜单都要有。
- 菜单不得比触发按钮更左/更上（现有 `context_menu.dart:176-181` 的翻边逻辑保留，抽给所有弹层）。

### 8.3 实际发现的问题

| # | 文件:行 | 现状 | 建议 | 风险 |
| --- | --- | --- | --- | --- |
| N1 | `toolbar.dart:309`、`collections.dart:1003` | **两份 `menuStyle()`**，内容相同（bg3 / elevation 24 / sheet / padding 8） | 删一份，收进 `theme.dart` 的 `Overlay.menuStyle` | 中（改一处漏一处） |
| N2 | `toolbar.dart:316` | 面板 padding 8 | 改 4（R23.1） | 中 |
| N3 | `toolbar.dart:314`、`context_menu.dart:203-208` | `elevation: 24` vs `border + BoxShadow` | 统一为 R24 的面板 | 中 |
| N4 | `toolbar.dart:196`、`230`、`collections.dart:847`、`inspector.dart:259`、`task_panel.dart:66` | `MenuItemButton` 全部无 `style:` → 最小高 **48**、水平内边距 **12**、高亮圆角 **4** | 统一 `MenuItemButton.styleFrom(padding: h8, minimumSize: (0,28), shape: radius 7)` | **高**（用户看到的高亮就是这个） |
| N5 | `toolbar.dart:199`、`233` | `SizedBox(width: 210 / 240)` 在 child 里撑宽 | 移到 `MenuStyle.minimumSize` 或面板 `SizedBox`，用 `Overlay.menuSm/menuMd` | 中 |
| N6 | `toolbar.dart:192`、`226` | 菜单标题 `Padding h8 v6` | `h12 v6`（与 R23.3 的 12 对齐） | 低 |
| N7 | `sidebar.dart:882-893` | 类型菜单：裸 `GestureDetector` + `Container(width:286, padding h10 v7)`，**无圆角、无 margin、无 hover、无键盘** | 换成统一 `_MenuRow`（margin 4 / radius 7 / padding 8 / hover 填充 / 可聚焦） | **高** |
| N8 | `sidebar.dart:913` | `Divider(height: 12)` 撑满内宽，用高度当间距 | `Divider(height: 1, indent 12)` + 上下 `Insets.xs` | 中 |
| N9 | `sidebar.dart:733` | `Divider(height: 12)` 同上 | 同上 | 中 |
| N10 | `sidebar.dart:1324-1326` | 盘符树 `SizedBox(width: 304, height: 420)` 写死 | `Overlay.menuXl` + 高度按内容 `min(420, 屏幕 70%)` | 中 |
| N11 | `sidebar.dart:1355-1358` | `Divider(height: 1)` 满内宽 + `ListView padding 4/6/4/8` → 行高亮距边 12、首项距顶 6 | 面板 4、列表 `horizontal 0 / vertical 4`、分隔线 indent 12 | 中 |
| N12 | `sidebar.dart:867-870` | 关注面板 `Padding 10/8/10/6`、`SizedBox(width: 246)` | 对齐 R23（4 + 12 基线，宽度 `Overlay.menuMd`） | 中 |
| N13 | `filter_chips.dart:12-15` | 筛选面板 292 + 内边距 10/8/10/12 | `Overlay.menuLg` + 4/12；分组头对齐 12 | 中 |
| N14 | `filter_chips.dart:49-56` | 「清除筛选」按钮 `Pal.bg3` 底，**放在同样是 `Pal.bg3` 的面板上等于不可见** | 改 `Ink.hover` 或 `Pal.bg2`（也违反 R2 的层级递进） | 中 |
| N15 | `context_menu.dart:145-147` | 宽 198 / 项高 30 / 面板 padY 6 写死；30 不在 D3 四档 | `Overlay.menuSm` + `Control.sm`(28) | 低 |
| N16 | `context_menu.dart:250` | `SystemMouseCursors.click`（D5 要清零） | 改 basic | 低 |
| N17 | `context_menu.dart:162-168` | 键盘只有 Esc，无上下键/Enter | 与 MenuAnchor 对齐（R24） | 中 |
| N18 | `sidebar.dart:891`、`context_menu.dart:256` | 垂直墨迹：类型行高度由内容决定（≈27），右键行固定 30 + 12px 文字（行高 1.3 → 墨迹 15.6）→ 视觉中线偏上约 0.5px | 统一 `Control.sm` 28 + `Center` + `height: 1.2`，用与 `FieldBox` 同一套「容器高 − 墨迹高」居中 | 低 |
| N19 | `sidebar.dart:896-908`、`toolbar.dart:202-204` | 图标-文字间距：8 / 9 / 7 / 6 四种 | 统一 8 | 低 |
| N20 | 全局 | 只有 M2/M3/M7/M8/M9 有键盘导航；M1/M4/M5/M6/M10 **完全不可键盘操作** | 抽一个 `MenuRow`（`Focus` + `InkWell` + `onKey`），六个菜单共用 | **高**（可达性） |

**汇总**：菜单面 10 处、宽度 7 种写死值（198/210/240/246/286/292/304）、
行高 6 种（23/27/28/30/38/48）、内边距 5 套（4/6/8/10/12）、图标间距 4 种、高亮圆角 2 种（4 / 7），
**没有一处高度落在 D3 的 24/28/32/38 上**（除 `Control` 改造后才会出现 28/38）。

### 8.4 断言

- **A15** `src/app`、`src/ui` 不出现 `SizedBox(width: 1xx/2xx/3xx)` 直接作为菜单内容宽度；菜单宽度只来自 `Overlay.menu*`。
- **A16** 所有 `MenuItemButton` 必须带 `style:`（统一工厂），否则 `minimumSize` 会回到框架的 48。
- **A17** 菜单内 `Divider` 必须是 `height: 1` + `indent: 12`（禁止用 `height:` 当间距）。
- **A18** 菜单项可聚焦：每个菜单至少有一个 `Focus`/`MenuItemButton`，且 `MenuRow` 支持 ↑↓/Enter/Esc。

### 8.5 批次归属

- **批 2（几何）**：N2、N5、N6、N13、N15、N18、N19 + `Overlay.menu*` / `Control` 两项 token。
- **批 4（描边与浮层）**：N1、N3、N4、N8、N9、N11、N14（统一面板、分隔线、高亮几何）。
- **批 6（光标）**：N16。
- **批 7（可达性）**：N7、N12、N17、N20（抽 `MenuRow`、补键盘导航）。

---

## 9. 冻结：等用户批准

用户二次收窄范围（「只改首页，别动全部文件点进去、以及视觉听觉点进去的视图类型」）之后产生这份清单。
后续已按用户逐条放行更新：

- **F1 已解冻**（`aspect` 口径修复）→ 进 §7.4.1 / 批 2。
- **F2 已解冻**（集合卡替换违规 case，恢复 4 种合规拼法 L0–L3）→ 进 §7.3 / 批 2。
  ——**已作废（2026-12-23）**：业主删掉四行/四列，最终 2 种拼法，见 §10.3。
- **F4 已解冻**（行式末行留白、不拉伸）→ 进 §7.4.1（V4/V5）。
- **F3 / F5 / F6 仍冻结**（都在「点进去之后」的视图里）。

| # | 冻结项 | 涉及位置 | 为什么冻结 | 批准后的影响 |
| --- | --- | --- | --- | --- |
| ~~F1~~ | ~~`aspect` 两套互逆口径统一为 `w/h`~~ | — | **已解冻**（用户：「有真问题你就修，不要动这些文件视图的标准」） | 已进 §7.4.3 验收表 |
| ~~F2~~ | ~~集合卡 4:1 / 0.25 压回比例~~ | — | **已解冻**，改为对称区间 `1/3 – 3`（P6） | 已进 §7.3 前后对比表 |
| **F3** | 文件视图的滚动区预留 `ScrollGutter` | `gallery_view.dart:120`、`list_view.dart:43`、`folder_view.dart:50`、`month_grid.dart:77`、`timeline_day.dart:53`、`collections.dart:51/78`、`virtual_grid.dart:727` | 会让文件视图行宽变化（内容右边界让出 12px），属于文件视图标准 | **已作废（2026-12-23）**：业主 D6 要求所有视图右侧留滚动区，`ScrollGutter = 12` 对文件视图同样生效，见 §10.4 |
| ~~F4~~ | ~~行式/瀑布流末行摆法~~ | — | **已解冻**（行式：末行留白、不拉伸） | 已进 §7.4.1（V4/V5） |
| **F5** | 文件视图比例目标值登记（C1–C6、C12–C15） | 见 §7.1 表 | 同上 | 仅作为断言基准，不产生视觉变化 |
| **F6** | 文件视图几何的其余微调（底部 48→64、`filter_chips` 22→20 的页面侧） | `gallery_view.dart:201`、`virtual_grid.dart:727` | 属于文件视图内边距 | 底部多 16px 留白 |

> **首页范围内不受冻结影响的**：`home.dart` 的栏高、卡片比例、间距层级、首页自己的滚动区预留（§7.4.1 V8/V9/V16/V17）。
> 也就是说：F3 冻结的只是「文件视图」那 9 处，首页那 2 处照做。
>
> **已作废（2026-12-23）**：上面这条「只冻文件视图」不再成立——D6 要求所有视图右侧都留
> `ScrollGutter = 12`，文件视图那 9 处一并执行，见 §10.4。

---

## 10. 业主授权变更（2026-12-23）

以下六条**由业主明确授权，不算违规**。与前面条款冲突时以本节为准；被否掉的旧条款保留原文，
只在旁边标「已作废（2026-12-23）」，不删，便于追溯「为什么改」。

### 10.1 门禁绕过：业主允许（但必须留痕）

- **授权**：由业主本人明确授权，不算违规 —— `.gate-bypass` 允许存在，提交时用 `--no-verify` 跳过 pre-commit 门禁也允许。
- **理由**：旁路是业主自己开的，代价他认。
- **约束不变**：每次绕过都要在 `_gate_audit.log` 留一行 `NO-GATE <hash>`，由 `.githooks/post-commit` 调
  `test/gate_note.ps1 -RecordCommit` 自动追加（post-commit 是 `--no-verify` 跳不过的钩子，所以「绕」和「留痕」不冲突）。
- 一句话：**允许绕，不允许「绕了没痕迹」**。

### 10.2 表格视图 `table` 合法

- **授权**：由业主本人明确授权，不算违规 —— `table`（表格）列入允许的视图种类，与瀑布流 / 行式 / 方形网格 / 时间轴 / 文件夹 / 月历并列。
- **理由**：这个视图是业主加的。
- 原「不改视图种类……一个都不加」中「不许新加视图」那半句**已作废**（2026-12-23）；「不删、不改默认」仍然有效。
- 表格视图的既有形态视为标准：缩略图独立成列、表框与列线、表头排序、双击就地改元数据、
  左三列冻结 + 其余列横向滚动。

### 10.3 集合卡只留 2 种拼法（`% 2`）

- **授权**：由业主本人明确授权，不算违规 —— 集合卡拼法只留 `% 2` 的 **2 种**，是最终态。
- **理由**：业主本人删掉了「四行竖排 / 四列竖排」两行，4 种没有存在必要。
- P8 的「4 种合规拼法」方案**已作废**（2026-12-23）；§7.3 与 §7.5 里关于 4 种拼法的内容只作历史记录。
- `1/3 – 3` 的对称区间护栏对剩下的 2 种继续有效。

### 10.4 文件视图右侧 `ScrollGutter = 12`

- **授权**：由业主本人明确授权，不算违规 —— 文件视图同样在右侧留滚动区，`ScrollGutter = 12`（视觉）/
  `24`（命中），与首页一致。
- **理由**：业主 D6 原话要求「所有视图右边都给滚动区留出来」，文件视图也在「所有视图」里。
- 因此 F3「文件视图滚动区预留冻结」**已作废**（2026-12-23）；画廊、列表、时间轴、月历、文件夹、集合页、表格一并适用。

### 10.5 列表紧凑行高 48

- **授权**：由业主本人明确授权，不算违规 —— 列表视图紧凑档行高定为 **48**。
- **理由**：48 与 `Rows.compact` 同一个值，一处定义两处复用，不再出现 44/48 两套。
- `Rows.compact` 由 44 改为 **48**，任务面板的最小行高与列表最大高度随之一致。
- **这一条只写进规则**：代码由另一条线同步，本节不代表代码已改。

### 10.6 版本号可简写四段

- **授权**：由业主本人明确授权，不算违规 —— 版本号允许简写成四段 `x.y.z.N`。
- **理由**：`N` 就是通道标识 `-alpha.N` / `-beta.N` 后面那个序号的简写，`x.y.z.N` 与 `x.y.z-alpha.N`、
  `x.y.z-beta.N` 指同一个构建，两种写法等价，不必强行写成五段。

### 10.7 全局 RSS 判据改为峰值口径

- **授权来源**：业主 2026-12-23 明确授权放宽「全局 RSS 漂移」这条口径（允许改 `test/stress.ps1` 的判定方式），不算违规。
- **旧口径作废**：全局内存不再按「热身后同进程漂移 ≤ 25%」判 PASS/FAIL。原因：分母取的是采样最低点，
  进程越早被系统回收过一页、基线越低，同样的绝对增长就会算出越大的比例——同一份代码两轮分别是
  42.9% 与 57.7%，峰值却没变（365MB → 358MB），说明它量的是基线噪声，不是泄漏。
- **新口径**：`RSS 峰值 ≤ 420 MB`。依据：实测峰值 365MB（0.1.1.1）/ 358MB（0.1.2.1），取 `365 × 1.15 ≈ 420MB`，
  留约 15% 余量；比原来 1536MB 的「进程还没炸」硬护栏严格得多。
- **证据不删**：漂移比例、最低点、末值、单步最大跳变与完整采样序列继续写进压测报告的
  「内存采样序列（抖动 / 锯齿证据）」一节，**PASS 时也写**，只作证据、不参与判定。
- **例外**：S13 soak 段内部仍按 ≤ 15% 判——那是固定时长的同进程窗口，与全局口径不是一回事。
