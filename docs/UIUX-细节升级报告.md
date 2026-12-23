---
doc: research
status: historical
drafted: 2026-12-04
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# UIUX 细节升级报告（2026-12-04）

> **📌 仅历史记录** — 内容反映 2026-12-04 的状态，不再维护，不得作为事实依据。

本轮不改设计方向，只做**细节层**的收敛：占位、排序、数字、动效、令牌。每一项都能指出

「改之前什么样、改之后什么样、为什么这样更好」，并附可复现的验证方式。



***

## 一、调研：外部同类产品的做法与取舍

选型标准是「本地媒体库 / 大图墙 / 有真实用户量」，不看概念图。以下五条是真正影响本轮

决策的机制，其余（配色、品牌调性）不适用本项目，不列。



| 案例                                                        | 关键机制                                                       | 本轮怎么用                           |
| --------------------------------------------------------- | ---------------------------------------------------------- | ------------------------------- |
| **Immich**（immich-app/immich，Flutter 移动端 + SvelteKit Web） | 时间轴 scrubber、justified 布局、缩略图**低成本占位**、事件驱动刷新正在看的条目        | 占位要「安静」：一屏上百个占位不能各自动一下。→ 换成整片扫光 |
| **Image Browse Opus**（fastbone，.NET/WPF + Avalonia）       | 虚拟化画廊、SQLite 缩略图缓存、**shimmer 占位**、预扫描、**文件名自然排序**、按文件夹记住排序 | shimmer 占位 + 自然排序，两条直接落地        |
| **GalleryHub**（Obsidian 插件）                               | 真瀑布流（导入时记宽高防跳动）、列数随面板宽度自适应、筛选条件逐块可移除                       | 我们已有瀑布流与滤镜条；本轮不重复造              |
| **Meguri**（本地视频 / 图片库）                                    | 搜索条件做成可逐个移除的 badge、保存搜索为 smart collection                  | 我们已有「已隐藏类型」chips，思路一致，不新增       |
| **HomeGallery / Pixtale / Piktosaur**                     | 10 万条靠虚拟滚动撑住、cursor 分页、嵌套文件夹自动展开                           | 我们已是窗口化 + 分页；确认方向没错，不动          |

**没采用的**：Immich 的 justified 行式布局参数（我们是行式 / 列式双模式自研，换算法会推翻

已验证的滚动条长度模型）；主题配色仓库（Pal 已定，改色不是本轮目标）。



***

## 二、落地清单

### 1. 占位从「小转圈」改为「色块 + 扫光」



* 改前：`src/ui/common.dart` 的 `MiniThumb` 在没拿到字节时画 14×14 的

  `CircularProgressIndicator`（`strokeWidth 1.4`，`0x33FFFFFF`）；`src/ui/content_thumb.dart`

  的 `_body` 同样是 14px 小圈。

* 改后：两处都换成 `src/design/shimmer.dart` 的 `Shimmer`（一道低对比高光斜扫，周期 1.6s，

  高光 `0x14FFFFFF`）。

* 理由：120 个 14px 的圈同时转，视觉上是一片噪点，读者读到的是「很多小东西在动」，而不是

  「这块地方马上有图」。扫光在一次扫动里把整片区域表达成「正在来」，安静得多，这也是

  Immich 与 Image Browse Opus 的共同取舍。

* 副作用可控：`Shimmer` 在系统开启「减少动画」时直接不画，底下的 tint 渐变自己就是占位。

### 2. 文件名自然排序



* 改前：`kSorts` 的 name-asc/desc 用 `a.name.toLowerCase().compareTo(b.name.toLowerCase())`，

  `img10` 会排在 `img2` 前面。

* 改后：新增 `src/core/sort/natural.dart`（纯函数、无依赖），`kSorts` 改用它。

* 规则：大小写不敏感；连续数字整段按数值比；前导 0 归一（`a01 == a1`）；其余逐字符比。

* 自检：`dart run tool/natural_sort_check.dart` → 输出 `ALL PASS`。



```
img2.jpg  <  img10.jpg
a01.png  =  a1.png
截图 9.png  <  截图 10.png
file (2).txt  <  file (10).txt
v1.2.9.zip  <  v1.2.10.zip
```

### 3. 数字改等宽（tabular figures）



* 改后：`Tx.num`（theme.dart）与卡片内部若干 style 加 `FontFeature.tabularFigures()`；

  落在：卡片信息行「图片・3.40 KB」、时长角标、底栏「显示 120 / 已匹配 6784」「本机 184461」

  「预览就绪 7976・暂不可用 37」。

* 理由：这些数字每秒都在变，比例字形下每一次进位都会让整行文字轻微左右挪动，眼睛要重新

  找位置；等宽后只有数字自己变宽，文字位置不动。

### 4. 缩略图解码完成时淡入 160ms



* 改后：`MiniThumb` 的 `Image.memory` 加 `frameBuilder`：首帧未到时 opacity 0，到帧后 160ms

  淡入；`wasSynchronouslyLoaded` 时不做动画。

* 理由：解码完成的瞬间直接替换掉渐变底，观感是「闪了一下」。160ms 淡入把这一下抹平。

  同步命中缓存不做动画，否则滚动回收复用时，已经出图的卡会再淡一遍。

### 5. 尊重系统「减少动效」



* 改后：`MediaQuery.disableAnimations == true` 时


  * 卡片悬停不再上浮（`Motion`/`Elevation` 走零时长、零位移），只保留边框与阴影终态；

  * 新批次入场 `_RevealIn` 直接返回终态（动画仍在跑，因为它负责通知「这批已落地」）；

  * `Shimmer` 不绘制。

* 理由：整屏卡片一起上浮对前庭敏感用户是真实不适，而这个动作不携带任何信息。

### 6. 新增设计令牌层（`src/design/tokens.dart`）



* 内容：`Insets`（间距 2/4/8/12/16/24/32）、`Radii`（card 13 / cardInner 12 / control 8 /

  pill 6 / sheet 14）、`Motion`（hoverIn 150 /hoverOut 110 /overlay 180 /reveal 240 /

  stagger 16 /batch 380 /hint 420 + 两条曲线）、`Elevation`、`FocusRing`。

* 理由：真正让界面「显脏」的不是配色，而是随手写出的 7 / 11 / 13 / 18 —— 单张卡看不出，

  铺满一屏就散。色板与字阶仍留在 theme.dart，这里只补它没覆盖的三类。

* 现状：本轮新增 / 改动的代码已经走令牌；历史代码里的 `13 / 150 / 180` 字面量**尚未全量替换**

  （见第四节）。



***

## 三、验证



| 项      | 方法                                                             | 结果                                       |
| ------ | -------------------------------------------------------------- | ---------------------------------------- |
| 编译（静态） | `flutter analyze --no-pub`，按 `^\s*(info\|warning\|error) -` 抓行 | 62 条，其中 **error 0**（余下全是历史 info/warning） |
| 编译（真实） | `flutter build web --release`                                  | `√ Built build\web`，42s                  |
| 排序     | `dart run tool/natural_sort_check.dart`                        | `ALL PASS`                               |
| 占位     | 1600×900 截图 + 最近邻 2× 裁切                                        | 卡片呈现为由左上向中右的斜向亮带（扫光），无转圈                 |
| 底栏数字   | 同上截图                                                           | 「显示 120 / 已匹配 6784」等计数等宽，无抖动             |

截图：`u1-home.png`（整屏）、`u2-crop.png`（占位 2× 裁切）。



***

## 四、明确没做的（技术债，按优先级）



1. `src/library.dart`**&#x20;仍有 2932 行**（Library 控制器）。方法按业务分散、彼此共享私有字段，

   硬拆收益低于风险，本轮只把 models /demoFiles 拆出去。

2. **列表 / 时间轴 / 文件夹三视图仍是&#x20;**`ListView.builder`：行高不齐时滚动条位置有外推误差。

   彻底解法是与瀑布流共用同一套「已测量高度 + 估计高度」模型（Immich 的 justified 也是这么做的），

   属于结构性改造，不在细节轮。

3. **历史字面量未全量令牌化**：`13 / 12 / 11` 圆角、`150 / 160 / 180 / 240` 时长仍散落在

   gallery /inspector/collections 里。做法是「碰到就换」，不做一次性批量替换 —— 批量改会

   让 diff 无法逐条复核。

4. **仓库根目录仍是杂物区**：100+ 个 `_*.png` 调试截图、`_cdp.ps1`、`_t.ps1`、`_serve.log`

   等。归档方案见 `目录结构与分文件策略.md` 第五节，**尚未执行**（批量移动需你确认）。
