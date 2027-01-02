# 提示文字清空后的空洞：修复报告

- 起草：2026-12-24
- 工作区：`C:\Users\qq_25\Desktop\Mediary`（`main`，HEAD `af41c13` ＋ 其它会话未提交改动）
- 本轮只改 `app/lib`，未提交、未推送、未改版本号；未碰 `docs/UI-全量规则与违规清单.md`、`test/stress.ps1`、`test/README.md`、`frames.dart`
- 验证：`flutter analyze --no-pub` → **error 0**（128 条 info/warning 均为既有）；`flutter test` → **164 项全过**

---

## 1. 前提核实（不靠转述）

事实来源：`git show 86d7bf6`（release 0.1.1.1，「UI 文案清洗」）。

- 该提交自述：**删 41 处说明/引导/解释性文字，27 处收进自绘 `InfoDot`**（14px 圆 + 衬线 i）。
- `settings.dart` 在该提交里的三处结构性改动，正是空洞的来源：
  1. `_Group` 的 `caption:` 全改成 `info:`，但 `build` 里 `SizedBox(4) + [caption?] + SizedBox(10)` 两段间距没动 → 标题下固定多出 **14px** 缝隙。
  2. `_Row.subtitle` 是**必填非空** `String`，清文案时用 `subtitle: ''` 占位（6 处字面量 + 2 处条件分支）→ 每行恒定渲染 `SizedBox(1) + Text('')`，即 **约 16px 空行**。
  3. `_MuteGroup` 的开关行 `subtitle: lib.muteSink ? '' : '…'` → 开关「开」时是一行空、关时有字，**高度不变、内容跳**。
- 另外查到两处**不是**「被删掉」而是本次清理的副作用，照实写：
  - `status_bar.dart` 右端：原来是文字「空格预览 · ←→ 切换 · / 搜索 · F 收藏」，清成一颗 i 标后**只剩一颗 14px 圆点**，没有任何线索说这里能点。
  - `folder_view.dart` 空态：标题「还没有接入任何驱动器」+ 同义句「当前「X」下没有可展示的文件。」+ 直出「已按设置隐藏 …」+ 又一颗 i 标说同一件事 —— **同一件事说了三遍**。

---

## 2. 逐处清单（文件:行 / 症状 / 改法 / 为什么）

### 2.1 设置页（重点）

| # | 位置 | 症状 | 改法 | 为什么这样改 |
| --- | --- | --- | --- | --- |
| 1 | `ui/settings.dart:371` `_Group.build` | 分组标题下恒定 14px（4+10）缝隙，说明行已收进 i 标 | 有 `caption` 时 `Insets.xs`+文+`Insets.sm`；无 `caption` 时只留 `Insets.sm`(8) | 8 是《设计系统》§3「section-label 到它自己的内容 8」；14 是两段历史间距相加，不对应任何一档 |
| 2 | `ui/settings.dart:393` `_Row.subtitle` | 空串占位导致每行多一条 16px 空行（6 处字面量 + 2 处分支） | `subtitle` 改 `String?`，为 null 时**不渲染** `SizedBox(1)+Text` | 删掉文字就该把**位置**一起删掉（R25「不许用空串占位撑排版」）；行高回落、标题在行内自然居中 |
| 3 | `ui/settings.dart:166` 增量更新 | `lastChangeSet == null` 时空串 | `null`（解释已在该行 i 标里） | 同上，且不再需要「换行占位」撑高度 |
| 4 | `ui/settings.dart:189/199/221/227/233/275` 裁剪、默认布局、三个自动开关、数据边界 | 6 处 `subtitle: ''` | 直接删掉该参数 | 行高从 ~50 → ~33，开关/按钮与标题在同一条中线 |
| 5 | `ui/settings.dart:599` 不关注条目计数行 | 「这些条目仍在索引里，也会出现在搜索结果中」与分组 i 标重复 | 只在 `muted == 0` 时留状态句，否则 `null` | 同一信息说两遍，分组 i 标已覆盖；行高也不再忽高忽低 |
| 6 | `ui/settings.dart:649` 规则输入行 | 常驻「支持 * 和 ?，大小写不敏感；只加规则，不动文件。」占掉整行右半 | 换成行末一颗 `InfoDot` | 属字段解释（R25 ③）；删掉后输入行右半边不再吊着一句灰字 |
| 7 | `ui/settings.dart:677` 规则清空空态 | 「规则已清空，所有文件都按普通文件对待。」后半句是解释 | 只留「规则已清空」 | 空态允许一句状态，后半句是「以后会怎样」（R25 ④）|
| 8 | `ui/settings.dart:679` 沉底开关 | `? '' :` 空串分支 | `? null :`（并删掉「方便核对」） | 去掉空行位；顺便把空态说明压到最短 |
| 9 | `ui/settings.dart:994/1007` 元数据写入两行 | 两段字段解释常驻 | 收进各自行标题的 i 标 | 字段解释（R25 ③）；范围数字仍在 i 标里，没丢 |
| 10 | `ui/settings.dart:1181` 磁盘权限 | 末端「启动服务后点「重新检查」。」= 操作提示，且按钮就在旁边 | 删掉该行 | 操作提示属 R25 ②，而真入口已经是那颗「重新检查」按钮 |

### 2.2 设置页之外

| # | 位置 | 症状 | 改法 | 为什么这样改 |
| --- | --- | --- | --- | --- |
| 11 | `ui/home.dart:171` 欢迎行 | 招呼语 + 统计两行被删后只剩一行日期，上 24 / 下 40 照的是原来三行的重心，首页顶部一块空白 | 上 `Insets.xl`(20) / 下 `Insets.x2l`(24)，`crossAxisAlignment.center` | 只剩一行时 40 是空洞；日期 13px 与右侧 30px 控件居中对齐才是同一视觉带 |
| 12 | `ui/collections.dart:97` 页签行 | 清文案后只剩一颗 i 标浮在页签与封面墙之间，上下还撑着 12 / 16 | i 标移进页签行尾（`Insets.inline`），去掉 12/16，只留 `Insets.lg`(16) | 解释的对象就是这三个页签，跟着页签走；一条 14px 的带宽从 42px 收到 16px |
| 13 | `ui/gallery/folder_view.dart:161` 空态 | 标题 + 同义句 + 直出隐藏类型 + 又一颗 i 标说同一件事；删句后 10+22 成空带 | 删同义句、删直出那句；隐藏类型的 i 标并入标题行；间距收成 `Insets.x2l` | 同一件事只说一遍；空态「一句状态 + 真入口」 |
| 14 | `ui/gallery/sections.dart:358` 分组头 | 副标题为空时仍留 `SizedBox(width: 8)` | 间距挪进 `if (sub != null)` | 横向 8px 空当没有承担任何内容 |
| 15 | `ui/gallery/table_view.dart:701` 表格操作提示带 | 4+14+8 的带状区只放一颗右对齐 i 标，还套了一层单孩子的 `Row` | 上下都 `Insets.xs`(4)，`Row`→`Align` | 带宽 26 → 22px，且不再为一个孩子做主轴对齐 |
| 16 | `ui/meta_editor.dart:382` 面板底部 | 底部提示被删后，`SizedBox(8)` ＋ 空 Column 恒留 8px | 间距并入 `_footer`，无内容时整块 `shrink` | 8px 下面什么都没有，是纯空洞 |
| 17 | `app/sidebar.dart:174` 侧栏文件夹空态 | 只剩一颗 i 标，没有一句状态 | 加回最短状态句「还没有添加文件夹」＋ i 标同行 | 空态允许一句状态（R25 空态口径）；一颗孤零零的 i 既不说「空」也没线索说能点 |
| 18 | `app/sidebar.dart:694` 关注度面板 | 阈值 0 时该行是一颗孤零零的 i 标，阈值 >0 时是一句 10px 字 → 两种状态高度/内容都跳 | 两种状态都用同一行 10px 文案（0 → 「不隐藏：低关注度只排到每组末尾」，`Pal.text4`） | 这句是**状态**（例外③），不是界面解释；直出比藏起来更清楚，也消除跳动 |
| 19 | `app/sidebar.dart:798` 低关注度询问卡 | 标题下 5px + 一颗 i 标 + 11px，读完标题先撞上一片空 | i 标并入标题行尾 | 同上，标题与解释同一行 |
| 20 | `app/shell.dart:640` 添加盘符对话框 | 正文第一行是一颗 i 标，下面 10px 再跟状态句 | i 标移进 `AlertDialog.title`，状态句只留「索引服务还没报回任何盘符」，「连上再试」并进 i | 一段两行话被拆成「图标 + 空白 + 残句」；合并后正文直接从列表开始 |

### 2.3 i 标规格与 token（R25 / §2.4.1）

| 项 | 改法 |
| --- | --- |
| `design/tokens.dart:41` | 新增 `Insets.inline = 6`。依据：仓库里原有 **5**（`_Row` 行标题）与 **6**（分组标题）两个字面量，统一取较大的 6 —— 5 在 12.5px 行标题上圆边会蹭到字 |
| `design/tokens.dart:46` | 新增 `Chrome.infoDot = 14`、`Chrome.infoDotHit = 24` |
| `design/tokens.dart:59` | 新增 `OverlayStyle.infoMaxWidth = 280`。**命名与规则文档不同**：`Overlay` 被 Flutter 的 `Overlay` 控件占用，同文件 import material 会二义引用，故加 `Style` 后缀（语义不变）。这条要麻烦规则维护方在 §2.4.1 里改个名 |
| `ui/common.dart:1044` `InfoDot` | 默认尺寸、浮层宽、命中区全部走 token；命中区用自定义 `RenderProxyBox` 只重写 `hitTest`（±5px 内命中、位置夹回 14 框交给内部 `GestureDetector`），**布局尺寸不变** —— 若按「外层加透明 padding 撑到 24」，设置页每行标题行都会从 17 长到 24，刚收掉的行高又回来了 |
| 19 个调用点 | 都不传 `size`，默认值即 token；`settings.dart` 两处、`table_view.dart` 列头一处改用 `Insets.inline` |

---

## 3. 12 条直出提示的逐条判定

| # | 位置 | 判定 | 理由 |
| --- | --- | --- | --- |
| 1 | `preview.dart:3737` `_MessageStage` 7 类「暂不支持预览」 | **收**（标题留，解释进 i 标） | 标题是用户必须看见的判断；7 段长解释（最长约 70 字）是「为什么打不开 / 用什么打开」，属 ① 说明句。带原因的句子仍在 i 标里逐字保留，没有丢信息 |
| 2 | `sidebar.dart:653` 关注度分数口径 | **收** | 纯 ① 说明句 |
| 3 | `shell.dart:652` 「等它连上再试」 | **前半留，后半并入 i 标** | 状态句属例外③；「怎么处理」是操作提示 |
| 4 | `batch_meta.dart:477` 「没有选中条目：…」 | **前半留，后半收 i** | 空态状态句留；「怎么进批量编辑」是 ② |
| 5 | `settings.dart:649` 规则语法 | **收 i 标** | 字段解释（③） |
| 6 | `settings.dart:677` 「规则已清空，…」 | **删后半句** | 前句是状态，后句是 ④ |
| 7 | `settings.dart:994/1007` 超时/重试解释 | **收 i 标** | 字段解释（③），范围数字随句进 i |
| 8 | `settings.dart:1181` 权限页 | **原因留（caption），操作提示删** | 异常原因属例外①；「启动服务后点重新检查」是 ②，且按钮就在旁边 |
| 9 | `settings.dart:599/679` subtitle 里的解释 | **收 / 删** | 前者与分组 i 标重复 → 删；后者是状态 → 留最短 |
| 10 | `file_panel.dart:1053` 「没有明显的高低信号…」 | **收 i 标** | ① 说明句；有信号时仍直出信号（数据） |
| 11 | `folder_view.dart:161` 三遍同义 | **删到一遍** | 见 §2.2 #13 |
| 12 | `meta/spec.dart` 15 处 `hint:` | **不收（本轮不动）** | 它们渲染成输入框占位，只在空值时出现；其中 5 条是整句解释，要改需要先给字段加「字段级 i 标」的位置（现在 `_fieldRow` 的标签列只有 74px），属独立一批。**建议下一批做**，本轮不塞进来 |

---

## 4. 另两处（工具栏右缘 / 面板与高亮条）

### 4.1 信息面板开关没有靠到最右

- 像素账（代码实测）：顶栏右侧 = `Insets.xl`(20 右内边距) + `SizedBox(width: 8)` + `ToolPanel`。`TaskPanel` 空态返回 `SizedBox.shrink()`，但**前面那 8px 仍然占位** → 按钮右缘距内容区右缘 **28px**；有任务胶囊时 8px 被胶囊用掉，所以截图上看不出差。
- 改法：把 8px 挪进 `TaskPanel` 内部（`Padding(left: Insets.sm)`），空态不渲染 → **28 → 20px**，与左缘 gutter 20 对称。
- 剩下的 20px 不是 bug：顶栏左右同宽 20 是《设计系统》§3「页面左右边距 20，全站统一」。若业主要求 0，就得连左侧一起破例，需要单独授权。

### 4.2 信息栏与拖拽高亮条之间的缝

- 像素账：`PaneGhostOverlay` 的右偏是 `w + kHandleW/2 − 1.5` = `w + 4 − 1.5` = `w + 2.5`。
  - 面板左缘在 `窗口宽 − w`；条宽 3px，于是条子占据 `[窗口宽−w−5.5, 窗口宽−w−2.5]`。
  - **条子右缘比面板左缘少 2.5px** —— 松手后条子消失、面板落位，这 2.5px 就是那条「小缝」。
- 根因：条子按「把手分隔线中心」定位（把手 8px 居中 = 面板左缘左 4px，再减半条宽 1.5），而它的语义是「面板将来的左缘」。
- 改法：右偏直接取 `w`，条子右缘与面板左缘重合（缝 2.5 → 0），条子向左盖住 1px 分隔线，静止时看不到双线。

---

## 5. 截图

| 文件 | 说明 |
| --- | --- |
| `shots/b3_settings_top.png` | 改前：设置页顶部 |
| `shots/a3_settings_top.png` | 改后：设置页顶部 |
| `shots/cmp_before_grouptitle.png` | 改前放大 3×：分组标题 → 第一行间距 |
| `shots/cmp_after_grouptitle.png` | 改后放大 3×：同上 |

**没拍到的三处，原因是环境限制，不是没检查**：

1. 设置页中下段（展示 / 自动化 / 缓存与隐私，正是 8 处空行最集中的地方）：离屏截图只能拍到当前视口，本机 `SetForegroundWindow` 被前台锁拒绝，合成的滚轮 / PageDown 都到不了窗口（点击也没生效，见 `a4` 与 `a3` 完全相同）。
2. 行列空行的前后对比：同上，需要滚到那一段。
3. 拖拽高亮条：需要真实按住拖动，同样卡在输入到不了窗口。

若要看这三处实图，最省事的做法是加一条 trace 开关下的调试命令（如 `settingsscroll=<dy>`、`ghostw=<w>`），照 `inspectorw=` / `railw=` 的先例，下一轮我补上再出图。

---

## 6. 验证

- `flutter analyze --no-pub`：**error 0**（info/warning 128 条，与本轮无关的既有项）。
- `flutter test`：**164 项全过**（含 `virtual_grid_widget_test` 的「拖面板改宽：拖动窗口内一次都不重排」）。
- 改动仅 `app/lib`：`settings.dart`、`common.dart`、`tokens.dart`、`home.dart`、`collections.dart`、`folder_view.dart`、`sections.dart`、`table_view.dart`、`meta_editor.dart`、`sidebar.dart`、`shell.dart`、`batch_meta.dart`、`file_panel.dart`、`preview.dart`、`toolbar.dart`、`task_panel.dart`、`resizable_pane.dart`。
