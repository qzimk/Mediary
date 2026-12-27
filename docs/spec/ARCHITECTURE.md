---
doc: spec
status: active
drafted: 2026-12-06
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# Mediary 系统架构（PRD 2.1 + 本机静默扫描）

这两件事要分开看：



1. **IMPS 是后台引擎**，不在界面上暴露成功能或术语。

2. **File Access Layer 有两个后端**：桌面用本机索引服务静默读盘；浏览器用文件夹选择器。

## 1. 分层



```
Presentation Layer
  Home / All Files / Collections / Search / Preview / Player
        ↓ 只消费处理后数据
IMPS Engine
  File Intelligence / Thumbnail / Classification / Grouping
  Adaptive Layout / Discovery / Preference / Preview Runtime
        ↓
Media Data Layer
  File Index / Metadata / Features / Thumbnail Cache / Collections / Preferences
        ↓
File Access Layer
  ┌─────────────────────────┬──────────────────────────┐
  │ Local index service     │ Browser folder picker    │
  │ (desktop, silent)       │ (webkitdirectory, manual)│
  └─────────────────────────┴──────────────────────────┘
```

代码映射：



| 层                    | 代码                                                                                |
| -------------------- | --------------------------------------------------------------------------------- |
| File Access・桌面后端     | `service/bin/mediary_service.dart`、`lib/src/imps/local_service.dart`              |
| File Access・浏览器后端    | `lib/src/imps/file_access.dart`、`web_io.dart`                                     |
| Pipeline / 增量 / 任务状态 | `lib/src/imps/pipeline.dart`                                                      |
| 索引、集合、发现、偏好          | `library.dart`、`classify.dart`                                                    |
| 缩略图与预览资源             | `thumbs.dart`、`pdf_thumb.dart`、`ui/content_thumb.dart`                            |
| 预览运行时                | `ui/preview.dart`                                                                 |
| Presentation         | `ui/home.dart`、`gallery.dart`、`collections.dart`、`inspector.dart`、`settings.dart` |

## 2. 为什么不是 “装个 VS Build Tools 就完事”

Flutter Windows 桌面只解决**构建目标**，不解决**能力**。现在这些能力都由浏览器内核提供：



| 能力           | Web 实现                | 原生重写成本               |
| ------------ | --------------------- | -------------------- |
| PDF 缩略图与整页渲染 | pdf.js                | 换 pdf 渲染插件，重做分页 / 缩放 |
| 视频帧缩略图       | `<video>` + canvas    | 需要 FFmpeg / 原生解码     |
| 视频音频播放       | `<video>` / `<audio>` | 需要播放器插件，编解码支持退化      |
| HTML 预览与沙箱运行 | `sandbox` iframe      | 需要内嵌浏览器内核            |
| 文本 / 代码缩略图   | canvas 绘制             | 需要自绘字体管线             |

也就是说，Windows 桌面版要重写整个预览层，macOS / Linux 还要各自再验证一遍 —— 这与 “一套设计覆盖多端” 相反。

**选定的做法**：界面与引擎保持一份 Flutter Web 代码，文件访问落到一个用 `dart:io` 写的本地服务。同一份服务源码在 Windows /macOS/ Linux 上行为一致，预览能力全部保留。

## 3. 本机索引服务



```
启动器 → mediary_service（127.0.0.1:8790–8799）
            ├─ 首次：全盘扫描 → 写缓存
            ├─ 之后：读缓存秒开 → 后台增量比对（size + mtime）
            └─ HTTP
                 GET  /api/health    服务标识、平台、文件数
                 GET  /api/index     索引分页；支持 q= 全盘搜索
                 GET  /api/scan      扫描进度
                 POST /api/rescan    触发重新扫描
                 GET  /api/file?p=   文件字节，支持 Range
```

安全边界：



* 只监听 `127.0.0.1`，不对外网开放。

* `/api/file` 只服务**索引里登记过**的路径，任意路径返回 403。

* 服务不写任何源文件，只读 + 本地缓存。

跨平台启动：



| 平台            | 启动方式                                         |
| ------------- | -------------------------------------------- |
| Windows       | `启动 Mediary.bat` → `service\run_service.ps1` |
| macOS / Linux | `service/run_service.sh`                     |

## 4. 扫描规则



* 范围：Windows 所有存在的盘符；macOS `/Users` + `/Volumes`；Linux `/home`、`/media`、`/mnt`。可通过 `service/config.json` 覆盖。

* 跳过系统与缓存目录：`Windows`、`Program Files`、`ProgramData`、`AppData`、`$Recycle.Bin`、`System Volume Information`、`node_modules`、`.git`、`__pycache__`、`.pub-cache`、`build`、`dist` 等。

* 跳过垃圾文件：`desktop.ini`、`thumbs.db`、`.DS_Store`、`~$*`、`*.tmp`、`*.crdownload`。

* 只收可直接看／听／读／打开的内容（v3.6 边界）：图片／SVG／视频／音频；PDF／Markdown／纯文本（含 .log）／EPUB；Office 与文档套件；可展示网页；设计稿；三维模型。**不收**源码／样式／脚本、配置、JSON／CSV 等结构化与表格数据、压缩包、字体、可执行与程序文件（详见目标书 v3.6 剔除清单；服务端 `_mediaExts` 白名单＋前端 `kExcludedExts` 双重拦截）。

* 上限 20 万条，超过后停止遍历并在日志里说明。

## 5. 增量与首屏



1. 启动先读 `.cache/index.json.gz`，界面立刻有内容。

2. 服务在后台跑一次全盘增量比对，完成后 App 自动重新拉取索引。

3. App 只合并差异：新增建行、变化递增 `revision` 并失效缩略图、未变不动、删除清理。

4. App 默认只载入最近 8000 条；**搜索走服务端&#x20;**`q=`，覆盖整个索引，不要求先载入全部。

## 6. 一次全盘扫描的实测

本机（C: 812 GB + E: 499 GB）首次扫描：**72,465 个目录、200,999 个可浏览文件、约 85 秒**，缓存 gzip 后约十几 MB。第二次启动直接读缓存，界面在 1 秒内可用，增量比对在后台完成。

## 7. 任务状态与能力模型

批次状态：`pending / processing / completed / failed / skipped / cancelled`。

文件能力彼此独立：Indexed、Metadata、Thumbnail、Previewable、Playable、Executable、Editable。界面只显示 “预览已就绪 N / 暂不可用 N”。

## 8. 智能封面选择（`imps/cover.dart`）

不是 “按格式给一张图”，而是为每个文件挑最能代表它的画面：



* **视频多候选选帧**：按时长取 1/3/4/6 个候选时间点，避开开头 6%（黑场、片头）与结尾 14%（淡出、字幕）。每帧在 64×64 画布上打分，选最高分的一帧作为封面；全部取帧失败时退回旧的 8% 启发式，不让文件没有封面。

* **六维评分**：多尺度锐度 30%、曝光质量 18%、对比度 14%、色彩丰富度 12%、亮度熵 10%、主体集中度 16%。黑场、平场、空白帧有额外降权，避免单一指标把坏帧抬上去。

* **多尺度锐度**：细尺度梯度 + 4 倍降采样后的粗尺度梯度。噪点帧在细尺度很 “锐”，降采样后结构消失，分数会掉；真实边缘在两个尺度都保留。

* **图片主体焦点**：对 96px 分析图计算显著性图（梯度能量分布）的质心，写入 `MediaItem.focalX/focalY`，`MiniThumb` 在 `BoxFit.cover` 裁剪时以该点为对齐中心，避免把主体切在边上。焦点偏移限制在 ±0.7，防止过度贴边。

* **智能裁剪窗口**：`bestCrop()` 在显著性图上滑动目标比例窗口，取细节质量最高且略偏中心的区域，供后续自由比例缩略图使用。

* **可解释与可测试**：每次选择生成 `coverNote`（内部调试信息，如 `3.2s · sharp, well-lit`），不进 UI。评分为纯 Dart，`tool/cover_check.dart` 含 21 项断言，覆盖黑场、过曝、平场、噪点、主体、焦点方向、裁剪位置和候选时间点。

其他格式沿用各自最合理的封面语义：PDF 取首页（文档封面的行业惯例）、SVG 矢量渲染、Markdown 抽标题正文做排版卡、代码保留语法样式。

## 9. 三中心呈现结构（`centers.dart`）

分类口径不是「按格式贴标签」，而是**按人怎么欣赏它**：能不能产出可辨识的画面并在封面墙里呈现内容。

* **视觉中心**（看缩略图）：图片、SVG、视频、PDF、演示文稿（ppt/pptx/pps/ppsx/key/odp）、三维模型、以及被判定为可直接展示的 HTML。
* **听觉中心**（试听片段）：音频。出不了可辨识封面，因此不进封面墙，改用真实波形卡＋一键试听。
* **其它可预览**（看名与描述）：Markdown、文本、阅读类文档、网页源码 HTML 等。文件名常显且为第一信息，描述次之，内容透视淡化在下层。（v3.6 起源码、JSON/CSV、字体、压缩包等已不在收纳范围；下列分组枚举保留以备将来重新开放，当前计数为空。）

判定函数 `centerOfKind` 与 `htmlLooksDisplayable` 不依赖 Flutter（`kinds.dart` 亦已解耦），因此可用 `dart run tool/center_check.dart` 直接断言，无需浏览器。HTML 证据不足时返回未知并落入其它类——宁可少算一个媒体文件，也不污染欣赏流。

### 9.1 音频选段（`imps/audition.dart`）

与视觉封面算法同一地位。先把解码样本归约为 96 条包络（峰值 0.55＋RMS 0.45 后归一化），再用 8 秒滑窗打分：能量 0.45＋动态范围 0.35＋活跃占比 0.20，稳定嗡声与静音降权，轻微偏前。结果写入 `auditionStart/End`，卡片与预览页高亮该窗口，点击即从该处播放。

波形一律来自真实解码；解码失败时画平线，**不生成伪波形**。

### 9.2 三维模型缩略图（`imps/mesh.dart`）

自写软件光栅化，避免为每张卡片开 WebGL 上下文：解析 STL（二进制＋ASCII）／OBJ／GLB，按**投影后**包围盒适配画幅（按原始尺寸适配会裁掉旋转后的轮廓），z-buffer 深度测试＋双面 Lambert 着色，输出 RGBA 后转 PNG。三角形数上限 24000，超出按步长抽稀。

不支持 FBX、外部 .bin 的 glTF、量化压缩的 GLB —— 这些落回占位卡，不假装出图。

### 9.3 演示文稿缩略图（`imps/zip.dart`）

不渲染幻灯片，而是读取包内**作者工具已写入的内嵌预览**：解析 ZIP 中央目录定位 `docProps/thumbnail.*`、`Thumbnails/thumbnail.png` 等，stored 直接取、deflate 交浏览器原生 `DecompressionStream('deflate-raw')` 解压。EMF/WMF 预览不可解码，拒收。取不到预览就落回占位卡。

### 9.4 中心内部的类型分组（`MediaGroup`）

中心决定用哪种感官，**类型决定各自成组**。同一中心里图片、视频、展示文档、可展示网页、三维模型不合并成一面墙。

* `MediaGroup{id,label,center}` 与 `groupOfKind(kind, ext, {htmlDisplayable})` 同样不依赖 Flutter；断言穷举 kind × ext × html 组合，要求 `group.center == centerOfKind`，不允许跨中心。
* `Library.sections()` 在中心页按类型分段（`type='group'`），在全部文件／搜索页用两级分段（「中心 · 类型」）。
* `Library.filterGroup` 叠加在中心页之上，缓存 key 含 `filterGroup?.id`；换页清空。开关方法叫 `toggleGroupFilter`（`toggleGroup` 已被按天分组占用）。
* `GroupFilterBar` 渲染类型 chip，计数取 `groupCounts(center)`（全库口径，不随当前筛选缩水）；类型少于 2 个不显示；**空结果也保留 chip 行**，否则选中空类型后无法回退。

### 9.4.1 全部文件不预设中心（`kGroupModes`）

三中心是三个入口，**不是全局排序规则**。全部文件／搜索／集合页是通用文件视图：

* `_computeFiltered` 只按 `sortId` 排序，不做隐式中心分区。`_centreFirst` 仅在用户把分组方式选成 `center` 时调用。
* `groupId` ∈ `none / day / month / type / folder / center`，默认 `day`；`sections()` 按它分支。`type` 用 `MediaGroup.values` 平铺，不带中心前缀。
- 旧 `groupByDay` 保留为 getter/setter（`day ⇄ none`），持久化同时写 `group` 与 `groupMode`，读时优先 `groupMode`。
* 中心页走自己的类型分段，忽略 `groupId`，因此工具栏在中心页隐藏分组按钮。

### 9.5 可展示网页的渲染缩略图

段头写「看渲染结果」就必须真的渲染，不能贴源码。

* 页面放进 `sandbox="allow-same-origin"` 的 iframe（**不给 allow-scripts**），按 1000px 宽排版后整体 `Transform.scale` 到卡片尺寸，`pointerEvents:none`。
* `srcdoc` 没有自己的目录，相对路径资源会 404 并渲染成无样式白页。`_inlineHtmlAssets` 按文件真实所在目录取回同目录样式表与图片并内联（样式 ≤8 个／每个 ≤512KB，图片 ≤12 张／每张 ≤256KB），支持 `..` 归一化，拒绝带 scheme 与 `//` 的外链。
* **渲染后证据复核**：读 `contentDocument.body.innerText` 与图形元素数，文本 <12 字且无 img/svg/canvas/video 的，判定为空壳，当场把 `htmlDisplayable` 置否、退回「网页源码」并交回其它中心。
* 分类变化（含 `_textThumb` 首次判定与渲染复核）通过 `markDerivedChanged()` 触发 **400ms 合并**的 `Library.notifyListeners()`，让计数与分组跟上，而不是每张卡片刷一次。钩子 `onDerivedChange` 在 `main.dart` 注入，缩略图引擎不反向依赖库。

需要执行 JS 才有内容的 SPA 不出渲染图；跨目录与远程 URL 资源不内联。

## 10. 网格虚拟化与卡顿治理

原实现只虚拟化「分段」，段内用 `Wrap` 一次建出该段全部卡片——一个月份段几千文件就是几千 widget 与几千次解码；每张缩略图加载完还对整段 `setState`。

* `VirtualGrid` 把分段摊平成表头行／数据行交给 `ListView.builder`，只构建可见行。
* 宽高比变更用 180ms 定时器合并，避免逐张重排。
* `Library.filtered()`／`counts()` 按版本号缓存，一次 build 内多处调用不再重复过滤全库。
* 后台扫描通知改为每帧最多一次 `setState`（`SchedulerBinding.scheduleFrameCallback`）。

实测（8009 条已载入、真实滚轮输入）：平均帧耗时 9.6ms，最长 158ms，>33ms 仅 2 帧。

类型分组＋网页 iframe 渲染落地后重测（真实滚轮、页面可见）：视觉中心平均 **11.1ms**、最长 41.8ms、>100ms 0 帧；其它可预览 7003 条平均 **19.6ms**、最长 76.3ms、>100ms 0 帧。文本卡密集页高于视觉中心，约 51fps。

全部文件页改为用户自定义分组后（8000 条、按天）：冷滚动平均 20.8ms／最长 118.1ms／>100ms 1 帧；稳态平均 **21.4ms**／最长 97.4ms／>100ms 0 帧。混排页每屏同时构建图片卡与文本透视卡，成本高于纯封面墙，约 47fps。

## 10.1 缩略图与交互解耦（2026-12-02）

用户投诉：加载缩略图与用户交互互相阻塞。双侧根因与治理：

* **服务侧**：`Scanner._walkRoot` 原为同步遍历（C:/+E:/ 约 85 秒独占事件循环，扫描期间所有 HTTP 请求排队超时）。改为 `list()`/`stat()` 异步遍历并按目录 `await` 让出；`IndexStore` 增加排序缓存（`sortedByModified`），`/api/index` 不再每次全量重排；`_saveCache` 分块拼 JSON + `Isolate.run` 独立 isolate 做 gzip。实测扫描期间 `/api/scan` 1–65ms、`/api/file` 3–12ms、`POST /api/rescan` 67ms（改前分别为 15s 超时 / 超时 / 5s 无响应）。
* **UI 侧**：图像只解码一次（同一次 rawRgba 产出缩略图/主色/分析探针）；`_breathe()` 协作让位（`SchedulerBinding.scheduleTask(Priority.idle)` 空闲槽 + 200ms 兜底）；mesh 软光栅分批（`renderMeshRgbaChunked`，批间让位，与同步版逐字节一致）；zip 只解析中央目录元数据、payload 按需拷贝；文本/HTML 资源用 Range 限量读。真实滚轮滚动 10s 事件循环响应 p50/p90/max：32.3/77.6/157ms → **14.7/31.9/75.1ms**。

回归工具：`tool/mesh_check.dart`（含 chunked 一致性断言）、`tool/zip_check.dart`、`tool/cover_check.dart`、`tool/center_check.dart`、`tool/pipeline_check.dart` 全部通过。

## 10.2 标签集合：标签与内容集合打通（2026-12-02）

内容集合新增第三种形态「标签集合」，与智能/手动集合同一套浏览动线：

* **聚合口径**：`buildCollections()` 按标签实时聚合，每个标签一个集合（id `tag:<标签名>`，显示名 `#<标签名>`），成员 = 手动标签 ∪ `autoTags()` 自动标签（同名去重）。手动标签即刻成组（1 个文件也出集合），自动标签沿用「至少 2 个文件」门槛。`Collection.tag` 字段区分，pin/hide 复用 `smartPinned/smartHidden` 通道。
* **入口**：集合页「标签集合」tab；侧栏标签区点击、信息面板标签 chip 点击均进入 `col:tag:<标签名>` 集合页；加标签后 toast 提示已加入对应标签集合。
* **实现文件**：`library.dart`（聚合与 `Collection.tag`）、`ui/collections.dart`（三 tab）、`main.dart`（侧栏）、`ui/inspector.dart`（chip 点击与 toast）。

## 10.3 数据版本缓存与布局冻结（2026-12-02）

对齐手机相册 / 文件管理应用的主流做法：

* **布局冻结**：`VirtualGrid` / `SectionBlock` 的行计划只随「内容 + 宽度」重建，缩略图 aspect 到达不触发重排（占位先行、格位宽度计划期固化，图到了只填充画面）。
* **数据版本缓存**：`Library._touchData()` 只在数据本体变化时递增；`filtered` / `counts` / `sections` / `buildCollections`（双口径）/ `groupCounts` / `similarClustersCached` 全部按数据版本缓存。选中 / hover / toast / 扫描进度通知不再使缓存失效——此前每次点击都全量过滤 + 排序 + 重建集合。
* **单元格独立合成**：卡片 `RepaintBoundary`，hover 阴影 blur 14；`ListView.scrollCacheExtent` 420px 预取。

## 10.4 文件类型显隐（展示层，2026-12-02）

「收纳」与「展示」两层语义：`kExcludedExts` 永不收纳；`kDefaultHiddenDisplayExts = {md, markdown, txt, log}` 为**收纳但默认不展示**，用户可在 设置 → 文件类型 按扩展名逐个开关（持久化在 `mediary.prefs.v2.hiddenTypes`）。过滤挂 `_matchFilters`（普通页 / 集合页 / 搜索全覆盖），`counts` / `groupCounts` / 集合与首页同口径；过滤 chip 显示已隐藏类型，点 × 全部展示。入口位于设置页最顶层的「文件类型」组，语义是**全局**（对所有页面、集合、搜索与计数同时生效）。

## 10.5 点击响应与计算的线程模型（2026-12-03）

问题定性：此前所有缓存都挂在「重算结果」上，冷 miss 时 `filtered` / 排序 / `buildCollections` / `counts` 仍同步跑在 UI isolate，等于「点一下 = 冻结几秒」。缓存无法解决冷启动，必须让**点击响应**与**数据计算**走两条路径。

* **视图 job 化**：`filtered()` 退化为「比对 key + 返回 `_viewVisible`」。key = 页面 | 搜索 | 排序 | 分组 | 各筛选 | 数据版本 | 集合是否就绪。key 变了就 `_startViewJob()`：清空可见集、置 loading、`Future.delayed(Duration.zero)` 把重活推到下一轮事件循环，本轮先绘制骨架（`GallerySkeleton`）。
* **协作式执行 + 取消**：`_runViewJob` 分批扫描（每 1024 项让出，每 2048 项报一次进度）→ `_sortCooperative` 归并排序（每 16384 次比较/搬移让出，≤256 项走原生 sort）→ `_centreFirst` → 一次性提交 `_viewAll` 与首批 120 项。generation 号做取消，新页面接管时旧任务抛 `_CancelledJob` 静默退出。
* **本地增量展开**：`_firstBatch = _nextBatch = 120`，仅在滚动停下且 `extentAfter < 900` 时追加（250ms 节流）。这不是联网分页（数据全在本机），目的是限制行计划、Widget 数、缩略图解码并发与内存峰值；网格尾部有「继续滚动载入更多 · 已显示 X / Y」，分组头计数在增长期带 `+`。
* **派生数据后台化**：`counts` / `groupCounts` / `buildCollections` / `similarClustersCached` / `homeModules` 冷 miss 只调度、返回旧缓存，算完再 notify；`collectionById` 读缓存 + `_awaitCollection`，集合未就绪时集合页保持骨架。
* **失效面收窄**：`markViewed` 只在「最近」页、`toggleFav` 只在「收藏」页、`addTag/removeTag` 只在 `col:tag:` 页触发 `_touchData()`，其余页面只失效 counts（此前开个预览会让背后网格闪一次骨架）。
* **缩略图滚动窗口**：`ThumbEngine.beginScroll()` 把 `_pausedUntil` 推到 800ms 后，`scrollPaused` 依**截止时间**判断（避免 ScrollEnd 漏发导致解码永久锁死）；窗口内冷请求立即返回 `deferred` 占位且不入缓存。停下后 `scrollSignal` 唤醒在屏卡片，收到 `deferred` 的卡片另自排 200ms 重试。
* **视口预取**（2026-12-25）：`VirtualGrid` 按滚动方向把视口前后最多两屏的条目交给 `ThumbEngine.prefetch()`，在 `prefetch` 档（6 并发，交互期也放行）里生成成品字节，只进内存/磁盘缓存、不碰纹理。滚动期的在屏请求也立刻走预取档解码，成品先落缓存；纹理入场交给 `ThumbPace` 按光栅耗时自适应（快速档 8/16/32/64ms）。代价是后台解码、内存缓存 256MB/3000 条、磁盘缓存 1.5GB，成品宽 360px。
* **小图原图直用**：`≤320 KB` 且长边 `≤1600` 且 jpg/jpeg/png/webp/bmp 的图片直接返回原文件字节，跳过解码→重编码；主色/重心用一次 32×32 canvas 采样；`MiniThumb` 用 `LayoutBuilder` 给 `Image.memory` 传 `cacheWidth`，保证只按卡片尺寸解码。

## 10.6 时间轴视图：月历 + 日时间轴（2026-12-03）

旧 `TimelineView` 是「月标题 + 该月方形缩略图 Wrap」，只按到月分组、没有时间刻度，视觉上等价于网格，因此与网格视图高度重合。重构为两级时间尺度：

* **数据层**：`Library.daysByDate` → `Map<DateTime, List<MediaItem>>`，对**排序后的匹配全集** `_viewAll` 按本地日（`y/m/d`）分桶，`identical(_daySource, _viewAll)` 判断是否失效。不能拿 `items`（首批 120）建桶，否则月历数量会严重失真；滚动展开不改变 `_viewAll` 身份，因此分桶只算一次。
* **月历态**（`_monthMode = true`）：每月一个 `_MonthBlock`（`2026 年 12 月 · N 个`），周一起始 7 列、格高 84、gap 6；格内＝日号 + 当天数量 + 前 3 张 `MiniThumb`；今天用强调色描边；空格不可点，有内容的格点进去进当日态。
* **当日态**：`_seg` 按小时倒序分组，左侧 `HH:00` 标尺（宽 46）＋竖直轨道与节点，右侧 `MiniThumb` 横排；单小时默认最多 12 张，超出显示「还有 N 个 · 展开」，`_openHours` 记录展开的小时，点开就地展开、再点收起（`收起 · N 个`）。切换日期时清空 `_openHours`。
* **形态约束**：时间轴里不使用带标题、徽标的 `MediaCard` 大卡，只用 `MiniThumb`，避免重蹈「退化成网格」；日视图必然在小时数少、单小时多时表现为网格状，这是数据形状决定的，用默认折叠把这种形态压住。

取舍判断（同轮结论，详见《改进目标书》纠偏 v4.1）：地图不做——索引链路无 GPS 提取、瓦片需联网、与本地离线定位冲突；动态不做——信息增量等价于列表换皮，且缺社交字段；时间轴保留——它是唯一提供「时间定位」维度的视图。

## 10.7 侧栏导航模型与集合页形态（2026-12-03）

侧栏分四段：`媒体库`（固定页面）、`分类`（视觉/听觉/其它可预览）、`集合`（**只列钉固**）、`文件夹`（索引源）。旧的 `标签` 段已移除——标签集合仍在「内容集合 → 标签集合」与信息面板里，只是不再占用导航。

* **pin 的语义收敛为「出现在侧栏」**。`Collection.pinned` 是构建时快照，改钉固若走 `_touchData()` 会 `_version++`、触发整轮集合重算（8000 条规模约 3–4 秒）。因此钉固改走**偏好路径**：`toggleCollectionPin` 只改 `smartPinned` / `ManualCollection.pinned` → `_persistCollections()` → `notifyListeners()`，界面统一用 `Library.isPinned(id)` 读实时值，侧栏与卡片在下一帧更新。集合重算里的 `pinned` 只影响集合页默认排序，晚一拍无影响。
* **侧栏区块是「品类」**：`集合` 与 `分类` 同级，右侧有管理入口跳 `collections`；无钉固时渲染一块可点击空态（说明机制 + 跳集合页），而不是把区块整体隐藏。
* **集合页单一形态：封面墙**（`CollectionsPage` + `CollectionCard` + `CoverMosaic`）。
  * 自适应 2–4 列（列宽 268 起），卡高 176 = 封面 94 + 文字 82。
  * `CoverMosaic` 取 `hasFrameThumb` 的前 4 个成员：1 张铺满、2 张左右分栏、3 张左大右二、4 张 2×2；纯文档集合退化为深色底。
  * 卡片不承担浏览，只承担「这是什么 / 有多少 / 要不要钉住」；内容浏览仍在 `col:<id>` 页，那里复用全库五种视图（瀑布流 / 网格 / 时间轴 / 文件夹 / 列表）。
  * 判断依据：容器层（几十个集合）不需要第二套视图，多视图的维护成本（封面、空态、排序、钉固）与收益不成比例；真正需要多视图的是内容层。
  * 钉固即时置顶在页面侧补排序，避免依赖重算。
* **钉固入口三处**：卡片封面右上图钉、卡片 `⋯` 菜单、集合页头部图钉（`Toolbar` 内按 `page.startsWith('col:')` 注入）。

## 10.8 集合卡片形态、两条最近时间线、每视图类型过滤（2026-12-03）

**集合卡片**：`CollectionCard` 从横条卡改为「正方形封面 + 下方两行文字」，无卡片底与边框；封面 `CoverMosaic` 按成员数 1/2/3/4 走铺满、分栏、左大右二、2×2。列数由内容宽算出（列宽 ≥176，最多 6 列）。悬停才显图钉与 `⋯`，钉固项图钉常驻。判断依据写在上一节 10.7。

**两条最近时间线**：

* `detailSeen`（最近查看）与 `recent`（最近预览）是两个独立 map，各自落盘（`mediary.detailseen.v1`、`mediary.recent.v1`），各自 300 条上限。
* 触发点：`_MainState._onLibraryChanged` 在选中项变化时调 `markDetailViewed`；`_openPreview` / 翻页调 `markViewed`。同一条目 1.5s 内重复查看去重，防止通知回环。
* 页面口径由 `recentMode`（`viewed|previewed`）决定 `_inPage` 与排序比较器；`recentMode` 进 `filtered()` 的 key，切换即重算。
* 计数：`counts()` 同时产出 `recent`（预览数）与 `recentViewed`（查看数），侧栏角标按 `recentBadgeCount` 取当前口径；`_NavItem` 的计数因此不再直接读 `counts[page]`。

**每视图类型过滤**：

* `viewHiddenKinds: Map<viewName, Set<kindName>>`，`_viewHiddenExts(view)` 把 kind 展开成扩展名并缓存（key = view + 排序后的 kind 列表）。
* 生效点只有 `_matchFilters` 的 `isExtShownHere`），即**视图层**；`visibleItems`、集合构建、`counts` 仍走全局 `hiddenTypes`。
* `filtered()` key 加入 `view.name` 与该视图 hide 集合的签名：无覆盖时切换视图不重算，有覆盖时才会重算一次（避免把"切视图"变回重活）。
* 持久化进 `mediary.prefs.v2` 的 `viewKinds`；`recentMode` 同样落 prefs。

## 10.9 关注度：打分、视图阈值、手动判定（2026-12-03）

**打分**（`src/attention.dart`，纯函数、无模型、不联网）：基线 55，按路径噪声（`AppData`、`node_modules`、`build`、`dist`、`Temp`… 每命中 -15，封顶 -30）、常用目录（桌面/文档/图片/下载 +14）、文件名（素材词 -10、哈希 -8）、体积与尺寸（<6KB -14，<20KB -8，≤256px 且 <80KB -6，≥200KB 或宽 ≥800 +8）、时长（音视频 ≥20s +8）、同目录基数（素材类且 ≥100 个 -8 / ≥30 个 -4）、行为（打开 +6×n 封顶 16、看过 +8、收藏 +25）累加后 clamp 0..100。<30 记为"低关注"。

**三个状态**：

* `attentionOverrides: rel -> keep | mute`：手动判定，直接返回 100 / 0，不参与打分。
* `viewAttentionCut: viewName -> 0..100`：视图阈值，0 表示不隐藏。
* `attentionSink` / `attentionShowHidden`：沉底开关与"显示隐藏"（对应 Windows 勾选显示隐藏文件）。

**生效点**：`_matchFilters` 里的 `isAttentionHidden` 与 `_runViewJob` 的沉底分区。两者都只影响展示列表，`visibleItems` / `counts` / 集合构建仍走全局口径，避免"换视图集合数量就变"。

**缓存**：`_attnCache` 按 rel 缓存，`_touchData`、收藏、查看、手动判定时逐条失效；`_dirFanout` 按数据版本重建。

**性能**：8000 条全量打分约十几毫秒（字符串匹配为主），与排序、分组共用同一次协作式 job，单独一次 job key 里带 `cut / show / sink / _attnVersion`，因此改阈值、翻开关、逐条判定都只触发一次视图重算。

**首次询问**：`_runViewJob` 结束时记录 `_attnLowInView`，若该视图未回答过（`attnAsked`）且阈值为 0，则设置 `attnOfferView`；主壳渲染 `AttentionOfferCard`，回答写入该视图的阈值并持久化。卡片只在提问时的那个页面显示（`_offerPage`），15 秒后自动收起。

**两个入口（2026-12-03 追加）**：

* **排序项**：`kSorts` 里的 `attention`（关注度 · 高→低）。`SortOption.compare` 是拿不到 Library 的纯函数，所以排序在 `_runViewJob` 里按 `sortId == 'attention'` 特判（`attentionOf` 比分数，同分按修改时间）。此模式下沉底自动失效（`shouldSink` 里排除），否则会把刚排好的顺序再打乱。关注度面板里也放了同一个开关。
* **集合**：`_computeCollectionsAsync` 追加 `attn:low / 低关注 · 待整理 / 规则=关注度`，成员 = `mute` 或（非 `keep` 且分数 < `kAttentionLow`）。`_bumpAttn()` 会置 `_collectionsVersion = -1`，手动判定后集合随之重算。

## 10.10 滚动位置记忆与自绘滚动条（2026-12-03）

**症状**：滚到中段经常被弹回顶端，越滚越容易触发。

**根因**：不在滚动组件，而在数据管线把滚动视图整个替换掉了 —— `filtered()` 的 key 只要变化就 `_startViewJob()`（首行 `_viewAll = [] / _viewVisible = []`），`GalleryView` 的 `viewLoading && items.isEmpty` 随即渲染 `GallerySkeleton`，`ScrollPosition` 随之销毁，数据回来从 0 开始。key 里带 `_version`，缩略图陆续到达的 `notifyDerived()` 就会让它变化，所以"图出得越多越容易弹回"。

**修正一：同页刷新不清空**。`_startViewJob` 先算身份 `页面|搜索|视图|最近口径`；身份相同 = 刷新，保留 `_viewVisible` 与 `_viewLimit`，新结果算完整体替换；身份不同才清空。骨架屏只留给"第一次进这个页面"。

**修正二：`ScrollMemory`（`src/ui/scroll_memory.dart`）**。

* 槽位 = `页面|视图`（`Library.scrollKey`），偏移写 `mediary.scroll.v1`（节流 400ms，`flushScroll` 在 dispose 时补写）。
* 深位置恢复要配合增量：先 `loadMoreItems()` 分批补内容，够长了再 `jumpTo`；「像素到位 + `maxScrollExtent` 到位」连续两拍才收工（`jumpTo` 会先把 pixels 设成目标值，真正可滚长度要等下一次布局）。恢复期间不写盘（否则会把夹住的值当作用户选择存档），收到方向明确的 `UserScrollNotification` 立即放弃。
* `setSort` 会 `resetScroll` 一次（新顺序里旧位置没有意义）。

**修正三：自绘滚动条**。`AppScrollBehavior.buildScrollbar` 直接返回子树（关掉框架/浏览器默认条），`SlimScrollbar` 在右侧 12px 热区里画：静止 5px 淡影、滚动/悬停 8px 亮条，支持拖拽、点轨道。覆盖五种视图 + 内容集合页 + 智能首页。

**实测**：14 轮滚轮，偏移 7625→19000 单调递增无回零；重载后回到 20250 并补到 360 条；页面/视图来回切换各槽位互不影响；拖滚动条 0→3788。

## 10.11 选中态通知拆分与缩略图复用（2026-12-03）

**症状**：点卡片要"等一下"才有边框；点开信息面板后，面板里的缩略图还停在上一个文件。

**根因三条，都在交互链上**：

1. `GestureDetector.onDoubleTap` 一旦存在，单击就必须等 `kDoubleTapTimeout`（300ms）判负才发 `onTap` —— 这是"点下去没反应"的**主因**，与渲染快慢无关。
2. 选中走的是 `Library.notifyListeners()`，主壳的 `_onLibraryChanged` 里还带 `markDetailViewed` + `setState`，于是**一次点选等于整壳重建**（侧栏 + 工具栏 + 整片网格 + 面板）。
3. `MiniThumb` 只在 `initState` 里取字节，面板被复用（Element 打补丁而非重建）时永远显示旧图；`ContentThumb` 同理。

**修正**：

* **自写双击**（`_DoubleTap`，`windowMs = 280`）：第一下立刻选中，第二下才 `onOpen`；`register(key)` 记住上一次的文件 id，点完 A 立刻点 B 不会被误判成双击。列表视图共用一个模块级 `_rowDbl`。
* **选中态独立通道**：`Library.selectionRev`（`ValueNotifier<int>`）。`select / clearSelection / selectAll` 不再 `notifyListeners()`，只 bump；`MediaCard` 自己订阅并比对 `_selected`，**只有真变的卡才 `setState`**（一次点选 2 张）。主壳只订阅"面板显不显示"，面板已开时点别的卡不再重建任何东西。
* **边框不进动画**：外层 `TweenAnimationBuilder` 只负责 hover 抬升与阴影，border/底色直接按最终值给。
* **缩略图跟随**：`MiniThumb` / `ContentThumb` 加 `didUpdateWidget`（`item.id` 变了就清缓存重取），`_load` 里捕获 `item` 并在 await 后校验 id，过期结果直接丢弃；面板预览块加 `key: ValueKey(item.id)` 强制换子树。
* `markDetailViewed` 首次记录只把 `recentViewed` +1，不再让整份计数缓存失效（旧实现每次点选都在后台重扫 8000 条）。

**实测（1600×900，8000 条）**：`recognize` 1–2ms、`select` 0–1ms、单次点选只重画 2 张卡（`card` 0–3ms）、面板体 0ms、`shell` 0 次重建；headless 预览里可用的整帧 tap→帧末为 22ms / 70ms。点 A 再点 B，面板缩略图依次为 `aa5abeef…` → `d2b8a0bc…` → `83dfbf80…`；文本/HTML 走 `ContentThumb` 同样跟手（`side_panel.html` → `popup.html`）；80ms 内的两次点击仍能正常打开预览。

**测量陷阱**：headless Chromium 会把 `requestAnimationFrame` 节流到约 1Hz（实测 1.2s 内 3 个回调、间隔 995/1000ms），此时 `tap→帧末` 恒在 400–1000ms、FrameTiming 的 `build` 报 80–128ms，都是假象。判断"快不快"要看应用内 span 与重建次数，不要看这个环境里的墙钟时间。

**调试开关**：`src/perf.dart`，URL 加 `?perf=1` 才生效，结果推到 `window.__mediaryPerf`（先装 `window.__mediaryPerfPush`）。

## 10.12 浮层信息面板、侧栏双形态、字符流归并（2026-12-03）

**面板改浮层**。原先信息面板是 `Row` 的第三格，打开/关闭等于改变画廊宽度 → 整片网格重排一次。现在它是 `Stack` 里的 `Positioned(right: 0, width: 312)`，压在画廊之上（`InspectorPanel(floating: true)` 加向左投影）。代价是最右一列和自绘滚动条会被盖住，属于显式取舍。

**侧栏双形态**。`Sidebar(collapsed:)` 两个分支：展开态沿用 `_NavItem`（图标 + 名称 + 计数），折叠态用 `_NavIcon`（40×40 图标 + tooltip）。宽度由主壳的 `AnimatedContainer` 在 236 / 64 间过渡，状态写 `mediary.ui.v1`，跨会话记住。

**字符流归「文本」**。`.md/.markdown` 接入 `MediaKind.text`，与 `txt/log/text/nfo/srt/vtt/ass/ssa` 同类；`kTextStreamExts` 是这条规则的单一入口，`extKindMap` 按它指向 `text`。`MediaKind.markdown` 仅作为历史档位保留（旧 `viewKinds` 兼容，加载时 `markdown → text` 迁移）。渲染侧不能再靠 kind 判断，`_DocStage._markdown` 改成看扩展名。

## 10.13 集合卡单入口、滚动条抓取模型、全量索引（2026-12-03）

**集合卡**：`CollectionCard` 只保留一颗常驻按钮（`_MiniMenu`），承载钉固 / 隐藏 / 重命名 / 删除；钉固状态映射为「图标变图钉 + 描边转 accent」，不再单独放 `_PinButton`。悬停的「打开」提示删除。

**滚动条**（`ui/scroll_memory.dart`）：`_SlimScrollbarState` 采用「按下记录基准 + 相对位移换算」模型——`_dragScale = maxScrollExtent / travel` 在按下时冻结，`目标 = _dragStartPixels + (pointerY - _dragStartY) * _dragScale`。`dragStartBehavior: DragStartBehavior.down` 消除 kTouchSlop；thumb 宽度变化只改 `width`、`right` 固定。`_onController` 改为无条件 `setState`（旧版拖动期间不重绘）。

**全库计数**（`Library._runCounts`）：按 16ms 时间片让出而不是每 256 条 `delayed(1ms)`（后者在 18 万条时是 720 次让出、十几秒纯等待）；热循环用枚举 key 累加；`MediaItem.ext` 改为 `late final` 缓存。

**全量索引**：`_localLimit` 支持 `?limit=all`（0 = 服务端不限），`loadLocalAll()` 走真全量。`perf.dart` 新增 `perfMark` 打点：`index`（rows/fetch/merge）、`counts`（ms/yields）。

## 10.14 瀑布流双形态：行式自然宽 + 列式谷底放置（2026-12-03）

`gallery.dart` 的 `VirtualGrid` 由「方形 / 行式」二态改为 `GridMode { rows, cols, square }` 三态，`library.dart` 新增 `waterfall`（列宽瀑布流）视图，布局枚举顺序 masonry（行式瀑布流）在前：

* **行式（rows，高度一致）**：行高固定 280，卡片宽 = 行高 ÷ aspect（aspect = 高/宽，clamp 0.42–2.1），即图片按行高等比缩放后的自然宽——不再解方程把行拉伸到刚好满宽（拉伸必然裁切图片）。单卡宽度封顶「半宽 − 一个间距」，保证每行至少容两张；行满时自然占满，未满的行（含末行）从左排，不居中。`_RowEntry.heights` 携带逐卡高（未来非均匀行高复用）。
* **列式（cols，宽度一致，小红书逻辑）**：列宽 208 目标推导列数（2–7），卡片高 = 列宽 ÷ aspect（clamp 0.42–2.4）。落点规则是**每张卡放进当前高度最小的列**（找谷底），不轮转；item 顺序不变、落点由前缀唯一决定，增量加载只追加不漂移。
* **渲染仍走 ListView**：完整布局按纵向连通区切成「列带」`_BandEntry`（每列 0..k 张连续卡 + 顶部留空 `leads`，切片不切断卡片，带间接缝 ≤ 一个间距），虚拟化、滚动记忆、SlimScrollbar 全部照常工作。计划是 O(n·列数) 纯算术，配合 `_planToken` 缓存只在数据或视口宽度变化时重算。
* `GalleryView` 调用处按视图枚举映射 `mode`；`FolderView` 显式 `mode: GridMode.rows`；设置页默认布局 chips 同步。
* **视图图标全部手绘**（`main.dart` 的 `ViewGlyph` + `_ViewGlyph`）：六个形态——列宽瀑布、行式瀑布、网格、时间轴、文件夹、列表——共用 15×15 画布、圆角 1.1、块间距 1.5–2.4。不再混用 Material 图标：Material 在 14px 下实际笔画只有 11–12px，与 15px 手绘块并排会小一号；且 `calendar_view_month` / `grid_view` / `view_list` / `folder_open` 在 14px 下都退化成「一排小方块」，彼此糊。时间轴画成月历本（两个装订钉 + 装订条 + 3×2 日期格），和网格的 2×2、列表的「方块＋文本条」一眼分得开。

## 10.15 大跨度拖动滚动条：scrub 降级态（2026-12-03）

拖滚动条跨很多屏时的卡顿来自三层叠加：每跳一次 `jumpTo` 就重建一屏 `MediaCard`（实测 190ms 级）、每跳都派发 ScrollStart/ScrollEnd 导致全屏缩略图重新请求、ScrollEnd 上的 `loadMoreItems()` 反复换数据重建布局计划。

* **跳转合并**（`ui/scroll_memory.dart`）：拖动中只更新目标像素 `_dragTarget`，落地由 `seekSoon()` 排到下一帧的起始回调（`scheduleFrameCallback` + `scheduleFrame`），同一帧内的多次指针移动合并成一次 `jumpTo`；滑块位置直接画 `_dragTarget`，所以「跟手」不依赖落地速度。按下轨道那一下仍用 `seekNow()` 立即落地。
* **整段拖动算一次滚动**（`thumbs.dart`）：静态 `ThumbEngine.beginScrub()/endScrub()` 带 `_scrubbing` 开关与 `scrubSignal`（`ValueNotifier<bool>`）。期间 `scrollPaused` 恒真（冷解码返回占位并记 `decodeStarts`）、`endScroll()` 直接返回（不唤醒卡片）、`gallery.dart` 的 ScrollEnd 分支拦下 `loadMoreItems()`（记 `loadMore`）。松手时 `endScrub()` 打 `perfMark('scrub')` 并 `scrollSignal++` 统一唤醒。
* **卡片降级为色块**：`VirtualGrid` 外层 `ValueListenableBuilder<bool>(ThumbEngine.scrubSignal)`，`scrubbing` 为真时两个条目分支都把 `MediaCard` 换成 `_PlainCard`（按 `hueOf(name+ext)` 取色的渐变色块，无手势、无缩略图、无排版）。这是把「一屏真卡重建 190ms」降到个位数的主要手段。
* **只在真的大跨度时降级**：位移超过 `viewportDimension * 1.5` 才 `beginScrub()`；抓远处轨道（按下即跳超过一屏半）也会先降级再落地。微调式短拖动保持真卡与实时解码。
* **收尾两条**：`_SlimScrollbarState.dispose()` 里补关 scrub（静态开关漏关会让卡片永远停在色块）；`_VirtualGridState` 监听 `scrubSignal`，归零后下一帧若 `extentAfter < 900` 就补一次 `loadMoreItems()`——拖动期间所有 ScrollEnd 都被拦，松手时列表可能正卡在已载入窗口末端。

实测（184,430 条、`?perf=1`、帧时序取自 `addTimingsCallback`）：30 步 660px 拖动从「每跳 193ms 重建」变为「全程最多一帧 65–68ms（且发生在松手挂回真卡那一帧）」，拖动期冷解码启动 0 次，展开 30 次全拦、松手补 1 次。

## 10.16 自动展开只认真实滚动：滚动条永不触发（2026-12-04）

约束：拖右边滚动条时列表长度冻结（拉到的位置都有备好元素）；只有滚轮 / 中键滚到底才 `loadMoreItems()`。

通知层面区分不开来源——`jumpTo` 与滚轮都派发带非空 `scrollDelta` 的 ScrollUpdate；贴底再滚轮时 `pointerScroll` 静默返回、连 Overscroll 都不发。故用三层：

* `ThumbEngine.scrollbarSeek`（静态同步标志）：`scroll_memory.dart` 的 `seekNow/seekSoon` 在 `jumpTo` 前后置位/复位；`gallery.dart` reveal 的 ScrollUpdate / Overscroll 展开分支见标志即跳过。拖滚动条任何跨度都不展开。
* reveal 的 ScrollUpdate（正 delta、非 scrollbarSeek）/ Overscroll(>0) 且 `extentAfter<900` → `loadMoreItems()`（250ms 节流）。覆盖滚轮接近底、中键自动滚动、按住内容拖。
* `ScrollMemory` 外层 `Listener.onPointerSignal` 抓 `PointerScrollEvent`（滚轮/中键），向下且 `extentAfter<900` 展开——补「已贴底、滚轮无位移」的通知盲区。
* 移除 `_VirtualGridState` 的「松手补展开」监听（拖到底偷偷展开的来源）。restore 补位置仍按需展开，不受约束。

实测：首屏 120，拖滚动条到底仍 120；滚轮向下 → 240。

视图图标整体 15→13px（`_ViewGlyph` 用 `FittedBox` 等比缩 15 设计稿）；`ToolButton` 新增 `iconSize`，详情按钮 16（Material 字形 ~80% 名义 → ~13px），与视图图标视觉等大。

## 10.17 滚动条长度来自布局计划，不是外推（2026-12-04）

**症状**：大列表里滑块忽长忽短、拖动严重不跟手。

**根因**：`ListView.builder` 底下的 `SliverList` 对未建子项用
`trailingScrollOffset + 平均子项高 × 剩余条数` 外推 `scrollExtent`
（`rendering/sliver_list.dart:299-328` → `widgets/sliver.dart:_extrapolateMaxScrollOffset`）。
平均值随「滚到哪、建了哪几条」变化，实测同一份 120 条内容，`maxScrollExtent`
在顶部 ≈4,800、往下两屏 ≈18,400；滑块 159px → 42px。拖动换算
`_scale = maxScrollExtent ÷ travel` 冻结的是这个假数，于是指针与内容脱钩。
叠加早期 `minThumb = 42` 把真实 20px 的滑块撑长一倍，观感就是「它以为范围就这么多」。

**改法**：
* `_VirtualGridState._buildPlan` 累加 `_contentHeight`：行/列带取计划高度 + 间距；
  分组头/日期头固定 58、末尾「继续滚动载入更多」固定 48，渲染用同一个 `SizedBox`
  撑开，计划与布局只有一套数字。
* `ListView.custom` + `_PlanDelegate extends SliverChildBuilderDelegate`，覆写
  `estimateMaxScrollOffset(...) => contentHeight`。非 null 时 `SliverList` 直接把它
  当 `scrollExtent`，不再外推。
* 滑块 `thumbH = trackH × viewport ÷ (maxScrollExtent + viewport)`；`minThumb` 42→8，
  只作可见性下限。
* 滚动条外层 `Listener.onPointerSignal` → `position.pointerScroll(dy)`：它盖在列表
  上方，命中测试到它即止，滚轮原本到不了下面的 `Scrollable`。

**验证**（1600×900，`geo` 打点）：`extent` 在顶/中/深三处恒为 5,305，滑块恒 108
（814×814÷6,119=108.4）；滚轮展开到 240 条后 `extent` 11,321、滑块 55
（814×814÷12,135=54.6）；抓滑块上移 100px，滑块位移正好 100px、内容 755px
（=100×5,305÷706）；拖到最底 `pixels == extent` 且 `extent` 不变，说明计划总高
与真实布局总高等值。

**未覆盖**：列表 / 时间轴 / 文件夹三视图仍是 `ListView.builder`，行高不齐时仍有外推误差。

## 10.18 浏览器能画的图，别求 Flutter 编解码器（2026-12-04）

**症状**：`.svg` 卡片永久转圈；`.ico` 卡片只有一块渐变底。

**根因是两条不同的路**：
* `MediaKind.svg` 在 `ThumbEngine._build` 的 switch 里没有分支，落到 `default`；`svg`
  不在 `kTextStreamExts`，`isTextLike` 为假 → `_placeholder()` 返回「无 bytes、无
  failed」，`common.dart` 据此判定「还在加载」，于是无限转圈。
* `.ico` 归 `MediaKind.image`，但不在 `_directExts`（只放行浏览器能直接显示的位图），
  继续走 `ui.instantiateImageCodec` —— 它不支持 ICO 容器（内部是一组 BMP/PNG），
  直接抛异常 → `failed: true` → 只剩底色。

**改法**：新增 `_rasterThumb()`，把「浏览器认得、Flutter 不认」的图交给浏览器画：
`_bytesOf` → `objectUrlFor(bytes, mime)` → `_loadImg`（`<img>` 解码，6s 超时）→
`drawImage` 到 `HTMLCanvasElement` → `toDataURL('image/png')` → `_decodeDataUrl` 得到
普通 PNG 字节。之后卡片渲染、缓存、主色/构图采样全按位图走；32×32 小画布另采
`_dominantPixels` + `focalPoint` + `scoreFrame`，与位图路径给出同一套构图数据。

三个坑：无固有尺寸的 svg（只有 `viewBox`）`naturalWidth` 可能是 0，回退解析
`viewBox` → `<svg width/height>` → 256×256；svg 引外链资源会污染画布，`toDataURL`
抛 `SecurityError`，必须 try/catch 降级；`ico` 原先没有 mime 条目，blob 类型是
`application/octet-stream`，补 `image/x-icon` 后 `<img>` 才稳定接受。

**顺手修的通用问题**：`MiniThumb` 增加 `_settled`，结果回来（无论有没有字节）就停
转圈。原来「设计上没有缩略图」的类型会被当成「还在加载」，是一类共性问题。

**验证**：`svg` 816 命中全部渲出矢量画面；`.ico` 400 命中全部出图，`?perf=1` 的
`thumbNull` 打点里 0 条 ico 失败。仍会失败的只有文件自身坏的：`suite-design.svg`
是 `imgLoad`（内部引外部资源）、`bg.svg` 是 `taint`（画布污染）。

**边界**：引外链资源的 svg 无法预览，只能底色 + 文件名；ico 只有源文件那一档分辨
率，32px 图标放大后偏软。

**加载回执**：`Library.viewBatchSignal` 每成功追加一批 +1，`ScrollMemory` 层的
`BatchNotice` 收到即浮出「正在载入下一批 · 已显示 N / 总数」，1.5s 淡出，四个视图
共用一处；`active: () => !_restoring` 避免恢复滚动位置时误报。

## 10.19 高度由元素长出来，预览由滞留换来（2026-12-04）

**症状**：触底加载的瞬间滑块先缩一截、卡片后到，偶发「抓着不跟手」；拖滚动条时一屏
退化色块，连已经解好的图也消失，停住不动也不出图；触底加载观感急躁。

**第一条的根因**：`loadMoreItems()` 同步 `_viewLimit += 120`，`_buildPlan` 同一帧就把这
120 条的**计划高度**累进 `_contentHeight`，`_PlanDelegate.estimateMaxScrollOffset` 立刻
把它当 `maxScrollExtent` 返回。滚动条认了账，元素却一张都没布局。滚动条的比例本该是
布局的结果，这里成了布局的预言。

**改法一（渐进展开）**：`loadMoreItems()` 只登记目标，`_stepReveal()` 每 16ms 加 10 条并
`notifyListeners()`，一批 120 条约 190ms 走完。`_contentHeight` 跟着真实插入的条目爬升，
滑块被内容推着缩短。`_revealing` 是重入闸门（展开期间 `hasMoreItems` 仍为真），换页/
换筛选时立刻作废。

**改法二（入场动画）**：`VirtualGrid.didUpdateWidget` 记下新条目的 key 与 380ms 窗口；
构建到它们时包 `_RevealIn`（240ms 淡入 + 14px 上浮，按 key 哈希错峰）。窗口过期才被滚
到的旧卡不播，避免滚动全程都在淡入。

**改法三（拖动预览）**：`ThumbEngine.peekBytes()` 同步查缓存，不发请求不计 miss；
`_PlainCard` 依次尝试缓存字节 → `Image.memory(cacheWidth:160)`、音频 `peaks` →
`_PlainWave`、都没有才是渐变色块。

**改法四（滞留揭示）**：降级态只在移动时成立。拖动 update 重置 260ms 计时器，到点仍按
着就 `endScrub()`：真卡挂回这一屏、`scrollPaused` 归 false、在屏卡片重取缩略图；屏外卡
片不实例化，「视口内优先」是结构自带的。指针要再走 120px 才重新降级（回滞）。

**必须同时修的一处**：`endScrub()` 里清 `_pausedUntil`（字段改成 static）。`jumpTo` 每帧
的 ScrollStart 都把 800ms 暂停窗口往后推，不清的话揭示出来的一屏仍只会拿到 `deferred`。

**适用范围（2026-12-05）**：渐进展开只属于**文件流视图**——列宽/行式瀑布流、网格、时间轴、
文件夹、列表，以及从集合点进去的文件列表。智能首页（模块墙）与内容集合页（封面墙）是
`ScrollMemory(progressive: false)`：不装触底监听、不弹「正在载入下一批」，`_scheduleRestore`
也不会为补位置去 `loadMoreItems()`。底栏的「显示 X / 已匹配 Y」一并只在这些页面出现
（`Library.isFileStream`），模块墙与封面墙底下不再挂一个与屏幕内容无关的批量计数。

**代价与边界**：渐进展开每帧重算整份计划（O(n·列数)），600 条无感、上万条时 12 帧各多
几毫秒，仍小于一次瞬时插入；拖动只画已缓存的图，没解过的位置必须靠滞留去补。

**卡片角标**：`MediaCard` 里「扩展名与内容不符」的叹号原本是一颗独立的
`Positioned(left:8, bottom:8, 18×18)`，排在名字层之前，悬停浮出的渐变 + 文件名会把它整颗
盖掉。现在它不再定位，而是进入名字层元信息行**行首的内联元素**：`Row` 里条件插入一颗
13×13 圆底（`0xCC3A2A16`）+ 9px `report_gmailerrorred`（`Pal.accent2`），右外边距 4，
`Expanded` 装「图片 · 3.40 KB」那行文字。名字层内边距回到 10，不因角标整块缩进。
这样角标与文字同生共隐：名字层淡入它就淡入、名字层 `IgnorePointer` 时它也不吃点击，
既不会被遮住，也不会为了它把文件名推离边缘。`Tooltip` 不再挂——行内 badge 在
`IgnorePointer` 内本就不会触发悬停；提示文案仍在信息面板 `inspector.dart`。

## 11. 错误与降级



| 故障         | 降级              |
| ---------- | --------------- |
| 服务未启动      | 提示未连接，仍可用文件夹选择器 |
| 空光驱 / 未挂载盘 | 扫描时跳过，不中断       |
| 权限受限目录     | 跳过并计数           |
| 索引文件被删     | 下次启动自动重建        |
| 单文件读取失败    | 该文件显示占位，不影响其它内容 |
| 缩略图失败      | 类型图标 + 主色占位     |
| 视频解码失败     | 播放器错误 + 浏览器打开原件 |

## 12. 平台边界



* 浏览器后端仍受安全模型限制：不能静默读盘、不能跨会话保留目录授权。

* 服务后端没有这个限制，但需要启动器先把服务跑起来；服务不在时 App 自动回退到选择器，不报错。

* 缩略图仍是 640px 单档，预览时读原件。

## 13. 扩展方式



* 新格式：`kinds.dart` 的 `extKindMap`＋服务端 `_mediaExts` 同时加；若属剔除类别则加入 `kExcludedExts`，界面不用改。

* 新扫描规则：`service/config.json` 的 `exclude` / `includeBinary` / `includeArchive`。

* 新预览类型：`preview.dart` 的 provider 分发加一支。

* 新后端（原生桌面版 / 网盘）：实现 `LocalService` 同样的三个方法（probe /fetchIndex/fileUrl），上层无感。
## 14. 源码组织与设计令牌（2026-12-04）

### 14.1 三个巨型文件已按 `part` 拆分

拆分前的 `main.dart`(2056) / `gallery.dart`(2618) / `library.dart`(3200) 在同一个 library 内共享
私有状态，真拆会迫使 `_MediaCardState`、`_VirtualGridState`、`_CancelledJob` 这类成员公开化，
因此选择 `part`：零调用点改动、零 import churn、私有可见性不变。

| 宿主 | 拆后 | part 目录 |
| --- | --- | --- |
| `app/lib/main.dart` | 93 行（import + 5 条 part + main/MediaryApp） | `src/app/`：shell / sidebar / toolbar / filter_chips / status_bar |
| `app/lib/src/ui/gallery.dart` | 28 行（import + 8 条 part） | `src/ui/gallery/`：gallery_view / virtual_grid / sections / media_card / list_view / timeline_view / day_month / folder_view |
| `app/lib/src/library.dart` | 2932 行（仍含 Library 控制器） | `src/core/library/`：models / demo_files |

`part` 路径相对**宿主文件自身**（不是相对 `lib/`），`part of` 路径相对**part 文件自身**；
part 文件里禁止写 import，依赖一律加到宿主。写错的表现是整片
`Undefined name 'widget' / 'Icons' / 'Pal'`，而不是「缺一个 import」。

判据陷阱：本项目 `flutter analyze` 的条目分隔符是 ` - `，用 `Select-String 'error •'` 会漏报，
曾因此在 1461 条真错误下得出「0 error」的虚假结论。可靠判据见 `docs/目录结构与分文件策略.md` §4。

### 14.2 设计令牌

`app/lib/src/design/tokens.dart` 承载 `Insets` / `Radii` / `Strokes` / `Motion` / `Elevation` / `FocusRing`；
`theme.dart` 继续承载 `Pal` 色板与 `Tx` 字阶（新增 `Tx.num` 等宽数字）。
`app/lib/src/design/shimmer.dart` 是统一占位（中性灰底 + 扫光，尊重 `disableAnimations`）。

**2026-12-04 去「AI 味」改版（圆角层级 + 描边策略）**

* 圆角按角色分层，不再全站一个值：`card 10` / `cardInner 10` / `panel 18` / `control 8` /
  `field 10` / `pill 999` / `sheet 16`（旧值 13/12/8/6/14 全站同量级，是「AI 味」的主因之一）。
* 描边只表达状态。卡片常态不描边（旧版悬停还加 `lineStrong` 1px 环），工具按钮、筛选 chip、
  侧栏条目、`Surface` 面板一律改为纯填充分层；搜索框常态无框、聚焦才点亮。新增 `Strokes.hairline/state`。
* 占位与 `KindArtwork` 去色：不再按文件名取 hue，统一中性深灰，消除加载期的「调色板」。
* 参照对象：Immich Web（`@immich/ui`，Material 取向）与 Pixtale（Next.js + shadcn/ui）。
* 2026-12-05 补 `Radii.chip(4)` / `Radii.dot(2)`：小徽章与像素级细节此前只有数字硬编码，
  现全站 `BorderRadius.circular(数字)` 归零。

### 14.2b 索引侧像素解码、结构化检索与重复检测（2026-12-05，索引 v6）

**为什么在索引侧做**：缩略图路径只覆盖「用户滚到的那些图」，既不全也不稳定（缓存踢出、滚动即失效），
而且缩略图本身是降采样后的产物，拿它算哈希等于用二手数据。所以解码放在扫描器里，一次算完写进索引。

* `service/lib/image_probe.dart`：`probeImage(bytes)` 先 `findDecoderForData().startDecode` 只读头拿宽高
  （8192×8192 TIFF 约 23ms），像素数超 `kProbeMaxPixels`(4000 万) 就**只记尺寸不完整解码**——完整解一张
  8K 贴图要 4–8s，Maya 素材库里成片存在，全算会让扫描从分钟级变小时级。否则 `decodeImage` + `bakeOrientation`，
  再缩到 9×8 算 64 位 dHash、平均色与明度。**另算一个「中央 60% 裁切」的 dHash**：同分辨率的不同截图在
  全幅哈希上距离可以是 0（边框、工具栏、留白把内容平均掉了），中央裁切才能把它们分开。
* 字段落盘在 `Entry`：`W/H`（解码真实尺寸）、`x`（全幅 dHash，16 位十六进制）、`x2`（中央 dHash）、
  `g`（平均色 rgb24）、`lu`（明度 0–100）。`kIndexVersion = 6`，旧缓存自动作废。
* 并行度：`_ProbePool` 用 `Isolate.run` 跑 `(cores-2).clamp(2,14)` 个 worker，每批 16 张；主线程攒满 128 张再 flush，
  避免每个文件都写一次索引。
* `service/lib/query.dart`：`IndexQuery` 支持自由词（名称/路径 contains，可 `-` 取反）与谓词
  `w/h/lu/size/year` 比较符、`3840x2160`（`*` 通配）、`横/竖/方`、`暖/冷/灰`、`亮/暗`、`cam:`、`dup`，全部 AND。
  解析失败退化成自由词，不弹语法错误。
* `/api/dups`：汉明 ≤6 **且**中央哈希 ≤4 **且**长宽比差 ≤8% **且**面积比 ≤4 倍，union-find 成组，
  按可回收体积排序，结果按 `generatedAt` 缓存。实测（553 张测试集）收紧到双哈希后误聚从 21 组降到 9 组。
* 客户端相应地：`MediaItem` 用索引里的像素尺寸直接定卡片比例（瀑布流一上屏就是对的，不再回流）、
  占位色按 `luma` 分三档中性灰、搜索命中改由服务端的命中表放行（`_hitPaths`），带谓词的查询不再逐条 `contains`。
  两者共同点不是数值而是层级与「用填充代替线框」。

**2026-12-04 动效体系（三曲线）**

`Motion` 从「一堆时长 + 一条 `easeOutCubic`」改成「时长 + 三条语义曲线」：

| 曲线 | 值 | 用在哪 |
| --- | --- | --- |
| `standard` | `Cubic(0.2, 0, 0, 1)` | 对称位移：悬停抬升、侧栏折叠 |
| `decelerate` | `Cubic(0.05, 0.7, 0.1, 1)` | 出现：面板、Toast、整页进场 |
| `accelerate` | `Cubic(0.3, 0, 0.8, 0.15)` | 离场：迅速收干净 |

新增 `tap(90ms)` / `layout(220ms)` / `sheet(200ms)` 与 `pressScale(0.97)`；旧令牌名全部保留。
落地：`ToolButton` 与视图分段按钮（悬停填充 + 按下缩放）、侧栏折叠、信息面板（28px 位移、
不再整幅横移）、Toast（常驻 `AnimatedSwitcher`，进 180ms / 出 110ms）、全屏预览（淡入 + 0.985→1）、
页面切换 `_PageIn`（只挂首页/集合/设置，画廊不包 `AnimatedSwitcher`，避免过渡期保活旧树）。
全部尊重 `MediaQuery.disableAnimations`。

**2026-12-04 EXIF：拍摄时间进入索引（索引 v3）**

* `kIndexVersion` 2 → 3：版本号一升，旧缓存自动作废（前端无迁移逻辑，首启直接全扫）。
* `Entry` 新增 `shotMs`（JSON key `t`）与 `camera`（key `c`），空值不写。
* `readExif()` 纯 `dart:io`、零依赖：只读前 96KB 头；支持 JPEG `APP1`（`FFE1` 且
  `b[i+4]==0x45`）与裸 TIFF；大小端都处理；取 IFD0 的 `0x010F` Make / `0x0110` Model /
  `0x0132` DateTime / `0x8769` ExifIFD 指针，再进 ExifIFD 取 `0x9003` DateTimeOriginal 覆盖 DateTime。
* HEIC 暂不支持（EXIF 在 ISO-BMFF box 里，不走 APP1），只对 `jpg/jpeg/jpe/tif/tiff` 且 >2KB 的文件读。
* 时间口径统一到 `MediaItem.when => shotAt ?? modified`：时间轴、分组、列表、卡片全部用它；
  「它拍的」与「它改的」在信息面板里分开写。
* 实测（2026-12-04 全盘重扫，184518 条）：1017 个文件拿到拍摄时间，87 个拿到机型；
  典型如 `coast.jpg` 拍摄 2019-06-18、mtime 2026-11-19（`Google Pixel 3`）。

### 14.2c 索引侧音频解码（2026-12-05，索引 v7）

和图片同一套理由：时长、码率、标签这些信息如果等播放器 `<audio>` 去 load 才知道，那没播过的文件就永远
是未知的，搜索也没法按它们筛。所以音频也交给扫描器解码一次，写进索引。

* 依赖 `audio_metadata_reader: ^1.8.1`（`service/pubspec.yaml`），读容器与 ID3/Vorbis 标签，
  `getImage: false` 跳过封面，避免为了一个标题把几 MB 的 APIC 块读进来。
* `service/lib/audio_probe.dart`：`kAudioExts` 覆盖 mp3/m4a/aac/flac/wav/ogg/oga/opus/wma/aiff/ape，
  上限 `kAudioMaxBytes = 160MB`（有声书单文件常见这个量级）。`AudioMeta` 字段：
  `durationMs / sampleRate / bitrateKbps / channels / title / artist / album / year / loudness / wave`。
* 包的 `bitrate` 单位是 bps，PCM 会报出 705600 这种数；`>10000` 时除以 1000 存 kbps，否则保留原值。
  `year` 为 0 视为空。包本身不提供 `channels`，所以声道只有 WAV 手解那一路能拿到。
* **WAV 自己解 PCM**：`_probeWavPcm` 走 RIFF → `fmt ` → `data`，只认 PCM(1) / IEEE float(3)、
  8/16/24/32 bit；算 RMS → dBFS → 响度 0–100，再取 32 段峰值包络（每段 512 帧，输出 32 个十六进制字符）。
  这段包络就是卡片上那条波形——真实数据，不是画出来的示意线。
* 性能教训：初版逐采样点 `seek + read`，一个 5 秒 wav 要 1.4s；改成**每段一次 seek、一次 read，在内存里拆**
  后降到 11–55ms（MP3 14–65ms）。音频文件只有几百个，所以在 `_walkRoot` 记账阶段同步探，不必进 isolate 池。
* 字段落在 `Entry.audio`（JSON key `au`，子键 `d/sr/br/ch/ti/ar/al/yr/lo/wv`），`durationMs/sampleRate/…`
  在 `Entry` 上就地转发到 `audio`。`kIndexVersion = 7`，旧缓存作废。
* 搜索新增 `dur/时长`（`s/sec/m/min/h`，如 `dur>3m`）、`sr/采样率`、`br/码率`（kbps）、`artist:/艺人:`、
  `album:/专辑:`；自由词的匹配面扩到 `name + path + title + artist + album`，取反分支同样扩。
* 客户端 `AudioInfo`（`fromMap` / `bars` / `durationLabel`）进 `MediaItem.audio`：构造体直接用
  `audio.durationMs` 设 `duration`，卡片波形取 `item.peaks ?? item.audio?.bars`，信息面板新增
  艺人 / 专辑 / 码率 / 采样率 / 声道 / 响度 六行。**全程不加载音频文件**。
* 实测（4 个样本）：`Alarm01.wav dur=5572ms sr=22050 br=706 ch=2 lo=59 wv=0110…0000`、
  `notify.wav dur=1295 br=1411 lo=39`、`audio.mp3 dur=3408 sr=48000 br=64`；
  谓词 `dur>3s`=2 / `dur<2s`=2 / `sr>=44100`=3 / `br>200`=2 与预期一致。

### 14.3 文档索引

* `docs/设计系统.md` —— 颜色/字阶/间距/圆角/动效/状态/文案的唯一答案。
* `docs/UIUX-细节升级报告.md` —— 本轮外部案例调研、六项落地与其验证证据。
* `docs/目录结构与分文件策略.md` —— 分层、part 规则、新增文件决策表、根目录归档方案（待确认）。

## 15. 启动链路与「点一下卡很久」的根因

### 15.1 应用空库 = 本地索引服务根本没起来

启动器 `启动 Mediary 桌面版.bat` 原来是 **UTF-8 无 BOM + 文件内 `chcp 65001`**。cmd 会按当前代码页
逐行解释批处理文件本身，于是在切换代码页之前那几行中文注解已经被切碎成命令，实测报
`'引服务在' is not recognized` 之类的错，整个 bat 中途失败——服务进程从未被拉起，应用连 8790 连不上，
用户看到的就是「一个文件都没有」。

现在 bat 用 **GBK(936)** 存盘、`chcp 936`，拉起服务后轮询 `/api/health`（最多 25 次）确认 `scanning`
可读，再启动 `mediary.exe`。应用侧同时加了 `_retryLocalUntilOnline()`：每 2 秒重探一次端口，
启动顺序反过来也能自己接上，不再只在启动那一刻探一次。

### 15.2 卡顿根因：看不见的常驻 Ticker

症状是「界面上点一下要卡很久」，但点击链路本身没问题：CU 真实点击后 trace 里 `HOVER → DOWN → UP`
时序正常，选中框和右侧面板都会出现；`FRAME total=760~1320ms` 的耗时里 `build=0`、`raster≈1215ms`，
说明不在 Dart 构建。空载却有 145–174 fps、1.6 个核，最小化窗口也照样 1.05 核——与呈现无关。

用 `FPS ... trans/sched/shim` 埋点定位到「树上有 1 条常驻 Ticker，且不是 Shimmer」：

* `app/lib/src/ui/scroll_memory.dart` 的 `BatchNotice` 一直挂在树上，靠 `AnimatedOpacity` 淡入淡出，
  内部 11×11 的 `CircularProgressIndicator` 是无限 `repeat()`；透明度 0 时照样按 vsync 要帧。
  修复：外面包一层 `TickerMode(enabled: _show)`，外观/位置/过渡完全不变。
* `app/lib/main.dart` 的 `_watchLocalScan()` 在服务中途消失（`fetchScan()` 返回 null）时只 `break`，
  侧栏「正在更新…」那颗同样 `repeat()` 的转圈就永远留着。修复：补 `lib.localScanning = false; lib.notify();`。

### 15.3 服务扫描策略：24 小时新鲜度 + 增量复用

* `main()`：只有 `--scan-now` 或没有缓存才全量扫；否则 `--reuse-cache` 或 `generatedAt` 在 **24 小时**内
  直接跳过，日志打 `scan skipped · cache N min old`（原来是有缓存也无条件重扫）。
* `_walkRoot()`：stat 之后拿 `store.entries[path]` 比对 `size` + `modifiedMs`，一致就直接复用旧条目
  （不读 EXIF、不解码、不算 dHash），`_run()` 日志追加 `reused N`。
* 实测这台机器 18.5 万文件：全量重扫 20 分钟仍未跑完、服务常驻 6.76 核；增量一轮
  `scan done · 185118 files · reused 184567 · 217.6s`。

### 15.4 取证开关不再常开

`traceLog` 是同步写盘 + flush，指针每动一下都落一次盘，本身即卡顿源。现在统一由环境变量
`MEDIARY_TRACE=1` 控制（`src/plat/trace_io.dart` 的 `traceEnabled`，`trace_web.dart` 同名常量 false），
`main.dart` 的 `kTracePointer` 直接跟随它；正式版默认零写入，要复现时设变量重启即可拿回同一套日志。

### 15.5 验收读数（同机同窗口）

| 项目 | 修复前 | 修复后 |
| --- | --- | --- |
| 空载 FPS 行 | `165.1 ... trans=1 sched=1 shim=0` | `0.1 ... trans=0 sched=0 shim=0` |
| `Get-Process mediary` CPU | 1.61 核（最小化 1.05） | 0.00–0.02 核 |
| 点击后慢帧 | 常见 `FRAME total=760~1320ms` | 无 ≥400ms 行（仅首帧 808ms 建库） |
| 服务启动 | 每次重扫，20 分钟未完 | `scan skipped · cache 737 min old` |

`_trace.log` 在正式版启动后不再被改写（mtime 不动），可作「开关确实关掉」的旁证。

## 16. 扫描期的「不抢核」策略（2026-12-06）

上一章修的是「点一下卡很久」，这一章修的是「扫的时候整机发涩」。两者根因不同：前者是应用自己常驻的无限动画，后者是**索引服务在另一个进程里**把核吃满，把 UI 线程挤到队尾。

### 16.1 三个吃核点

| 位置 | 机制 | 量级 |
| --- | --- | --- |
| `_ProbePool` 默认并发 | `numberOfProcessors - 2`，16 逻辑核 → **14 个解码 worker** | 扫描期整机 6.76 核 |
| 侧栏 `lib.scanning` 那颗 13px `CircularProgressIndicator` | 无限 `repeat()`，只要在树上就按 165 Hz 出整窗帧 | 1.6 核 |
| `LocalIndexPage.parse` / `DupReport.parse` | 在 UI isolate 里同步 `jsonDecode`（`?limit=all` 时 62MB / 18 万条） | 一次性 4s 卡死 |

### 16.2 解法

1. **并发减半并封顶**：`_ProbePool.defaultWorkers() => (Platform.numberOfProcessors ~/ 2).clamp(2, 6)`，另加 `--workers=N` 供对照实验。降并发不是妥协，是**收益递减点已经过了**（见 16.4）。
2. **进程降级**：服务启动即 `SetPriorityClass(GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS)`（`dart:ffi` + `kernel32.dll`）。Windows 是抢占式调度，降级后前台线程永远拿得到时间片，应用侧不用做任何事。
3. **解析搬到 worker isolate**：`fetchIndex` / `fetchDups` 改 `Isolate.run(...)`。`Isolate.run` 走 `Isolate.exit` 的结果转移，不深拷贝。
4. **侧栏状态改静态图标**：`Icons.sync` 替 `CircularProgressIndicator`。信息一点没少（图标 +「正在更新…」），代价是零帧。

### 16.3 关键认知：扫描不碰应用的内存

索引数据全在服务进程，应用只通过 HTTP 取「当前视图要的 8000 条」。所以**扫描期间应用本不该有任何工作**，任何抖动都只能来自「它自己在动」——这就是为什么第 2、4 条改完之后能到 0 核。

### 16.4 并发 6 vs 14 的实测（同机，AMD Ryzen 9 6900HS / 8 物理 16 逻辑核）

解码吞吐（200 张混合图，`Isolate.run` 分批）：

| workers | 2 | 4 | 6 | 10 | 14 |
| --- | --- | --- | --- | --- | --- |
| files/s | 9.3 | 14.2 | **16.3** | 15.9 | 17.2 |

6 → 14 是 **2.3 倍线程换 +5% 吞吐**，多出来的核全变成争用与热。整盘扫描同样如此：

| workers | 首轮全扫 | 二轮（缓存命中） |
| --- | --- | --- |
| 14 | 217.6s | — |
| 6 | **145.3s** | **82.2s** |

并发降低反而更快，说明瓶颈在 I/O 与锁竞争，不在并行度。

### 16.5 验收读数

| 项目 | 修复前 | 修复后 |
| --- | --- | --- |
| 扫描期 `mediary` CPU | 1.6 核（转圈动画） | **0.00–0.01 核** |
| 扫描期 FPS | 连续满帧 | `0.3`（每 3 秒一次轮询帧，`trans=0 sched=0 shim=0`） |
| 扫描期点击卡片 | 有可感延迟 | 立即选中 + 信息面板完整展开 |
| 服务进程优先级 | Normal | BelowNormal |
| 全扫耗时（18.5 万文件） | 217.6s | 145.3s |

### 16.6 为什么不是「改用核显」

本轮压力是 **CPU 侧**（stat + 解码 + 出帧），核显只承接 GPU 光栅与呈现，接不了 CPU 活。且 iGPU 走共享内存（UMA），扫描正大量占内存带宽，切核显反而可能让呈现更抖，还多一层驱动拷贝。真要更凉更省电，正确做法是「降并发 + 进程降级 + 不给它无限动画」（已落地），而不是换图形适配器。

### 16.7 GPU 加速缩略图：为什么不做

`dart:ui` 的 `instantiateImageCodec` 支持 `targetWidth/targetHeight`，那张图在 **UI isolate** 的 GPU 侧解码——正是我们要保住的那个 isolate。索引侧要的是「不占前台、不占显存」的解码，用 CPU 池是对的。GPU 加速只在「已经打开的大图/视频帧」这种呈现路径上值得，`ui.Image` 不能跨 isolate，跨线程等于多一次回读。免费的那一半其实已经拿到了：卡片上那些图由 `ImageFiltered`/GPU 光栅放大，缩略图本身已经在显存里。

## 17. 跨平台：哪些是天然的，哪些要逐个平台写（2026-12-06）

结论先给：**架构是跨平台的，Windows-only 的部分只有十几行系统集成**。完整对照表见 `docs/跨平台.md`，这里是结论摘要。

三层分开看：

| 层 | 平台依赖 | 现状 |
| --- | --- | --- |
| 界面（Flutter） | 引擎自带窗口/输入/IME/光栅化 | 同一套 Dart，三端可编 |
| 索引服务（AOT exe） | `dart:io` + 少量 FFI | 三端都能出原生可执行文件 |
| 系统集成 | 打开文件、选目录、优先级、配置目录、启动脚本 | **唯一需要分平台写的地方** |

`pubspec` 里没有任何原生插件（`web`/`markdown`/`image`/`audio_metadata_reader` 全纯 Dart），所以不存在「某个包不支持 mac」的硬伤。

本轮补齐的三处：

1. **后台降级不再只有 Windows**。原 `_setBelowNormalPriority()` 第一行就 `if (!Platform.isWindows) return;`——等于「扫描时前台不卡」这个承诺在 Mac / Linux 上是空的。现在改成返回实际档位的 `_setBackgroundPriority()`：Windows 走 `SetPriorityClass(BELOW_NORMAL)`，macOS / Linux 走 libc `setpriority(PRIO_PROCESS, 0, 10)`（= nice +10），横幅显示真正拿到的档位。
2. **补 `app/macos` 与 `app/linux` 平台工程**（之前只有 `windows` / `web`，等于在 Mac 上根本编不出来）。`.metadata` 也补了对应条目。
3. **两个 macOS 启动器 / 沙盒要点**：`启动 Mediary 桌面版.command`（LF、无 BOM）、`启动 Mediary 桌面版.sh`；`macos/Runner/*.entitlements` 关闭 App Sandbox——全盘索引器一旦开沙盒，`/Users`、`/Volumes` 全读不到，产品语义直接不成立。

验收：`dart analyze` 服务零问题；`flutter analyze` 无 error（仅历史 warning）；`flutter build windows --release` 通过、UI 无变化；v20 服务横幅 `进程优先级 below-normal`，`Get-Process .PriorityClass = BelowNormal`。

**未验**：macOS / Linux 没有真机，结论来自代码路径与脚手架，实际编译需在有 Xcode / GTK3 的机器上执行——那一步不需要改代码。

---

# 18. 任务分级调度与「卡到闪退」

## 18.1 问题

两次闪退都有明确触发点：最大化/最小化窗口、预览里切下一张。都是「一瞬间很多解码/位图同时存在」的时刻。

## 18.2 根因（三条，按可能性排序）

1. **预览每切一张就塞一张 2400px 位图进全局 ImageCache。** `Image.memory(_bytes!, cacheWidth: 2400)` 把解码结果交给 `PaintingBinding.imageCache`，额度默认 100MB/1000 张——2400×1600 的 RGBA 约 15MB，连切几张就把额度吃满，同时把缩略图挤出去再重解。切得越快，堆得越高。
2. **缩略图管线只有一个 FIFO 闸门 `_Gate(3)`。** 前台（预览/打开文件）和后台（成屏卡片、PPT/模型/PDF/视频首帧）抢同一批槽位，没有优先级，也没有「同一时刻在飞的解码总数」概念。
3. **最小化会拆掉窗口 surface。** 拆建之间如果还有解码/纹理上传在跑，引擎最容易踩空；而当时没有任何「进后台就停解码」的开关。

## 18.3 改法

### 任务队列（`app/lib/src/perf/tasks.dart`）

| 档位 | 语义 | 并发 | 额外规则 |
| --- | --- | --- | --- |
| `interactive` | 用户操作：打开预览、切下一张、点开文件 | 3 | 不排队等后台 |
| `prefetch` | 视口前后几屏的缩略图预热（源文件 ≤4MB） | 1 | 交互期也放行；焦点/安静/内存压力下降为 0；RSS ≥300MB 先停预取，≤260MB 恢复 |
| `visible` | 窗口内正在看的媒体与缩略图（停手后） | 1 | 交互期 0；内存压力下 1 |
| `bulk` | 后台信息解析与其它缩略图（PPT/模型/PDF/视频首帧） | 1 | 串行 + 两次之间 ≥40ms；用户刚有输入时先安静 220ms |

`TaskScheduler.run(tier, body)` 是唯一入口；`noteInteraction()` 由全局 `Listener`（按下、滚轮）触发；`suspend()/resume()` 跟窗口生命周期走（最小化立即停，恢复立即接上）。

### 预览解码改走自己的位图

`_ImageStage` 不再用 `Image.memory`，改为 `ui.instantiateImageCodec(targetWidth: 窗口像素×0.9，封顶 2560)` + `RawImage`，旧位图等这一帧画完就 `dispose()`。动图（gif/webp/apng）保留 `Image.memory`，否则会变静帧。同一时刻最多三张预览位图在飞，切得再快也只是让前一张的结果作废（`_token` 比对），不会累积。

同时：`imageCache` 收口到 320 张 / 128MB；预览背景那层重模糊图的 `cacheWidth` 从原尺寸降到 320。

### 崩溃取证

`installCrashHandlers()`：`FlutterError.onError` + `PlatformDispatcher.onError` 写 `_crash.log`（含前 12 帧栈）；每 20 秒追加一行 `MEM rss / imgCache`。进程被硬件 OOM 带走时，最后一行就是现场。

## 18.4 实测（AMD 6900HS / 165Hz）

| 场景 | 结果 |
| --- | --- |
| 预览里连按 → 15 次（90ms 间隔） | 存活，序号 5→20，图正确 |
| 预览打开状态下最大化/最小化 8 轮 | 存活 |
| 空载最大化/最小化 10 轮 | 存活 |
| RSS | 实测 170–245MB（同一台机器上旧构建长跑后为 255MB） |
| `imgCache` | 10–22MB（预览位图已不在公共缓存里，故不再被它推高） |

日志 `_crash.log` 只有 BOOT/MEM 行，无异常记录。

## 19. 本地预览器（不再外包给系统程序）

以前原生端的 `hostImage` / `hostVideo` 一律返回 null，SVG、视频、PDF、HTML 全部落到
「暂不内嵌预览，用系统程序打开」的降级卡。第 19 章记录把预览做成应用内渲染能力的
过程与结论，细节和选型对比见 `docs/预览器.md`。

## 19.1 已落地

| 类型 | 实现 | 状态 |
| --- | --- | --- |
| 图片 | `ViewerSurface` + 自管位图（非 ImageCache） | 实机验收 |
| SVG | `flutter_svg` 原生渲染 | 实机验收 |
| 视频 | `media_kit`（libmpv）+ 自绘控制条 | 实机验收（38MB MP4） |
| PDF / HTML | pdfium / WebView2 | 未接入，待授权 |

`ViewerSurface`（`app/lib/src/ui/viewer_surface.dart`）是三档缩放内核：`fit` /
`actual` / `fill`，`contentSize` 语义为「逻辑像素 = 物理像素 / dpr」，所以 scale=1
严格等于一个图像像素对一个物理像素。`InteractiveViewer` 自己不处理鼠标滚轮，
`PointerScrollEvent` 由它接管，按 `exp(-dy × 0.0022)` 以光标为锚点缩放；双击在
fit 与 1:1 之间切。旧版首帧 `_apply` 没带 `notify`，导致首帧百分比是假的 100%，
现在补上了。

## 19.2 两个必须记住的坑

**解码宽度只降不升。** `instantiateImageCodec(targetWidth: N)` 的语义是「无论原图
多大都解成 N 宽」，原图更小时就是放大。300×400 的表情包被解成 2560px，白烧十几 MB，
底部百分比还按放大后的尺寸显示成 36%。现在用索引里的短边封顶，同一张图显示 169%，
点 1:1 精确回到 100%。缩略图侧 `_thumbW` 同理（原写死 640）。

**EXIF 方向不要自己转。** 用 400×300 存像素 + `Orientation=6` 的样张实测：引擎
（Skia/Impeller）解码时已经摆正成 300×400；旧代码又手动转了 90°，屏幕上等于转了
180°。预览与缩略图现在都不调 `orientImage()`，`imps/orient.dart` 与
`test/orient_test.dart` 保留作换解码后端时的备用工具。

## 19.3 视频：时长要单独订阅

`_VideoStageState` 用 `Player` + `VideoController`，进预览先停首帧不自动播。控制条
（`_bar`）里的播放态与进度来自 `StreamBuilder(player.stream.playing/position)`，但
**`duration` 是另一条流**：只靠 position 触发重建会让总时长永远 `00:00`。现在
`_durSub` 听 `stream.duration`，到点 `setState`，实测 `00:00 / 00:43`。

## 19.4 与任务分级的关系

预览解码走 `interactive` 档（3 并发），在屏缩略图走 `visible`（1），视口邻域预热走
`prefetch`（1，交互期也放行），其它重活（PPT/模型/PDF/视频首帧）走 `bulk`（1，串行 +
≥40ms 间隔 + 用户刚输入时静默 220ms）。「点开一张图」永远排在「后台补几千张缩略图」
前面，这与第 18 章的档位调度是同一套闸门。

## 20. 行式瀑布流：每行铺满（对齐 Windows 文件管理器「图库」）

`virtual_grid.dart::_justified` 不再用「固定行高 280 + 自然宽度、行尾留空」的老办法。
现在是**先攒够一行的量，再把整行等比缩放到刚好铺满屏宽**，行高是这个等比解出来的
结果，因此各行左右边缘严丝合缝，图片仍然按原比例显示（不裁、不拉扁）。

- 名义行高 `targetH = 260`；每张图的名义宽度 `w = targetH / aspect`（aspect 是
  高/宽，和 `defaultAspect` 同一套口径）。
- 攒行：往里加图，直到「铺满所需行高」`h = targetH × avail / Σw` 落到 `targetH` 以内。
- 切点择优：如果「含这一张」和「退掉这一张」两种都能铺满，取行高更接近 `targetH`
  的那一种——避免出现一条特别窄的行，或者一排队头。
- 定稿时最后一张吃掉取整误差（`avail − Σ前面`），行右边缘不留 1px 缝。
- 段末行（按天分组时每个日期都是一段）也尽力铺满，但只在 `h ≤ 1.8 × targetH` 内；
  一天只剩一两张时退回 `targetH` 并在右侧留白——把两张图放大成整屏大头照更难看。

自检开关：`flutter build windows --release --dart-define=MEDIARY_ROWS_DEBUG=true`
会在标准输出逐行打印 `JUSTIFIED w=… items=… h=… sumW=… avail=…`。实测（1161 宽）
每行 `sumW == avail`（误差 0.0），行高 235–280；最大化（1888 宽）后各行同样贴齐右边。
默认关闭，发布构建无输出。

旧口径（固定行高、不满行左对齐、单卡宽度封顶半宽）已作废：那是「不许拉伸」时期的
规则，与本轮「每行必须铺满」的诉求相反。

## 21. 信息面板：弹出式 → 停靠切换式

面板不再是「浮在画廊右上方的一层」，而是主壳 `Row` 的第三栏，开则占位、关则不建：
展开时把文件板块（工具栏 + 筛选条 + 画廊 + 状态栏）整体挤窄，收起时画廊立刻长回来。

- `shell.dart`：`_showInspector` + `_inspectorW = 312`；`showInspector = _showInspector && isWide`，
  `isWide` 取窗口逻辑宽 ≥ 1120。第三栏写作 `if (showInspector) SizedBox(width: 312, child: InspectorPanel(...))`，
  **刻意不做宽度动画**：宽度逐帧变化会让行式瀑布流逐帧重算行高、重排整屏，
  视觉上是「整墙照片被反复挤压」。开合是形态切换，一次到位。
- 形态跨会话记忆：`mediary.ui.inspector`（`open` / `closed`，默认收起）。
  面板右上角 × 与工具栏开关写同一个 key，重启后回到上次的形态。
- 选中不再牵动外壳：删掉了旧的 `_inspectorAuto` / `_lastInspectId` / `selectionRev` 监听。
  展开态单击文件只更新选中的详情（面板自己订阅 `lib.selectionRev` 刷新），
  收起态单击文件**不会**把面板弹出来——要看得先按开关。
- 面板内仍是「选中任意文件，这里会显示它的格式、尺寸、路径与标签」的空态，
  换选中文件时局部刷新，不重建外壳。

## 22. 工具栏在主列被挤窄后的自适应

面板占位后主列从 1205.6 缩到 893.6 逻辑宽，原来的工具栏放不下，统计文字会和搜索框重叠。
`toolbar.dart` 外层加了 `LayoutBuilder`，以 `box.maxWidth < 1120` 判 `tight`：

- `tight` 时隐藏「N 个文件」统计（`if (!tight) Text(...)`），搜索框 226 → 172。
- 排序 / 分组两个 `ToolButton` 在 `tight` 下转 `iconOnly`，tooltip 保留「排序 · / 分组 ·」。
- 页面标题（「全部文件」）与视图分段、面板开关始终保留——它们是导航，不能省。
- 阈值先设 1280，实测把 1265 宽的常规窗口也压成了图标态，下调到 1120 后该宽度恢复完整标签。

验证（Release，dpr 1.25，窗口 1592×980 px）：

- 展开：`GRID maxW=893.6 → plan=849.6`，工具栏转紧凑，面板显示当前选中项详情；
  点另一张卡只换详情、面板不收起。
- 收起：`GRID maxW=1205.6 → plan=1161.6`，行宽立即铺满，工具栏标签与统计回来；
  点卡片只改选中，不弹面板。
- 重启：`open` / `closed` 各自恢复。

---

## 性能与稳定性：2026-12-06 定点排查

### 1. 启动即闪退 = 深滚动位置还原 × 退化网格单元

现象：进程在启动 5.5s 内 `0xC0000005` 退出，stderr 固定一行
`Impeller validation: The texture descriptor is invalid. The size 16x0 must be nonempty.`

定位方式：把 `%APPDATA%\Mediary\prefs.json` 里 `mediary.scroll.v1` 的
`all|masonry`（当时 147378px）归零后重启 → 20s 稳定存活；恢复该值 → 5.5s 必崩。
即崩溃由「还原极深滚动位置」触发：视口尚未定型时网格先按未定型的宽度算出一批
格子，其中会出现宽十几像素、高 0 像素的单元；这种单元进 `RepaintBoundary` +
圆角裁剪后，Impeller(OpenGLES) 去建 `宽x0` 离屏纹理 → 校验失败 → 栅格线程空指针。

修复：`app/lib/src/ui/gallery/virtual_grid.dart` 增加 `_safeExtent()` 守卫
（边长 < 4px 视为 0），退化条带/行整条不建、退化单元不建。修复后同一份
`all|masonry=147378` 的深还原场景 25s 稳定存活，`16x0` 仍会打印一次但不再致命。

### 2. 每帧省掉两类离屏图层

- `content_thumb.dart` `DescriptionCard`：`Opacity(0.34)` 包内容缩略图改为
  「内容照常画 + 盖一层 66% 卡片底色矩形」，观感一致，但不再给每张文档卡开图层。
- `common.dart` `MiniThumb.frameBuilder`：`ThumbEngine.scrollPaused` 为真时直接出图，
  跳过 160ms `AnimatedOpacity`——滚动中一屏几十张新图不再各开一个透明度图层；
  松手 180ms 后仍恢复淡入。

### 3. 安静链路下的帧时间（Release / dpr1.25 / 165Hz / 无抢前台）

`PostMessage` 滚轮投给 `FLUTTERVIEW`，不动光标、不抢前台：

| 场景 | p50 | max | buildMax | rasterMax |
| --- | --- | --- | --- | --- |
| 全部文件·深位滚 30 格（改前） | 20.1ms | 29.3ms | 6.6ms | 18.0ms |
| 全部文件·深位滚 30 格（改后） | 16.3ms | 23.6ms | 3.4ms | 13.0ms |
| 内容集合·静置/切页 | 17.3ms | 44.6ms | 27.7ms（仅切页那一帧） | 11.0ms |

结论：UI 线程不再是被占住的那一环（buildMax 3.4ms、零 `SLOWFRAME wait`），
剩余的 p50≈16–17ms 是呈现节奏（vsync→buildStart 的 wait），与绘制量无关。

### 4. 集合视图不加载成员预览图（验收）

静置 10s 与滚轮 30 格期间 `THUMB` 计数均为 0；封面由 `CoverMosaic` 纯绘制
（`seed` 决定的四套版式 + 明度梯度），截图 `_shotF.png` / `_shotG.png` 可验。

### 5. 视频缩略图：桌面端本来就没有实现（2026-12-06 补上）

现象：视频卡永远只有占位，预览视口下方那条胶片条（`_stripH = 96`）里视频格也
永远空白，看起来像「迟迟加载不出来」。

真因不在"慢"，而在**这条路根本没写**：`plat/thumbs_io.dart` 的
`openVideo()` 是 `async => null` 占位，`thumbs.dart` 的 `_videoThumb()` 拿到
null 立刻返回 `failed: true`，卡片和胶片条（都走 `MiniThumb → thumbs.request`）
于是同时定格在失败占位。

实现（桌面，无新依赖，用本机 ffmpeg）：

- `openVideoPath(path)`：`ffprobe -show_entries stream=width,height:format=duration
  -of json` 取宽高与时长（一次进程）；`ffmpeg -ss t -i path -frames:v 1 -vf "thumbnail=60,scale=…"
  -q:v N -f mjpeg -` 出封面（一次进程）。
- `VideoSampler` 新增 `picksOwnCover`：为真时管线**不逐个时刻取帧打分**，交给
  ffmpeg 的 `thumbnail` 滤镜在 8% 起点后的一小段里自选代表帧。桌面每个视频从
  "4 次进程、1.0–2.3 秒"降到"2 次进程、0.3–0.9 秒"（`THUMB video … mode=auto`）。
- `analysisSamples` 仍保留给 Web（`<video>` + canvas，seek 不花钱，给 6 个候选）。
- `openVideo(url)` 保留：能从 `LocalService.fileUrl` 的 `?path=` 里解出本机路径就
  转给 `openVideoPath`；Web 侧 `thumbs_web.dart` 补同签名 `openVideoPath => null`。
- 机器上没有 ffmpeg 时两个入口都返回 null，行为回到"失败占位"，不抛异常。

验证（自截图通道，未干扰桌面）：`_v2.png` / `_v8.png` —— 预览内胶片条的视频格
显示真实画面；`THUMB video mp4 315ms … 1920x1080` 为网格卡片的实测耗时。

### 6. 深位还原崩溃的真正触发点：连续 `jumpTo` + 增量载入（同日二次修复）

`_safeExtent` 挡掉 0 尺寸单元后，`all|masonry=148498` 仍 3 次崩 2–3 次
（`0xC0000005`，约 8–14s）。对照：同一构建把该值归零，3/3 稳定 38s。

真正的触发条件在 `scroll_memory.dart` 的 `_scheduleRestore()`：旧逻辑是
「只要 `max` 比当前像素大就 `jumpTo(min(target, max))`」，回 148498px 要沿途跳
二十多次；每次跳完都要在"半新半旧"的布局里重建整屏卡片（`RepaintBoundary` +
阴影 + 圆角裁剪）。

修复：改成**先补内容、到位后只跳一次**——`max + 1 < target` 时只 `loadMoreItems()`，
`max` 够了才 `jumpTo(target)`；内容再也长不动时贴到底收工。加 `RESTORE t=…px/max`
日志用于下次对照。改后同一份 148498 深位：3/3 稳定 44s，且位置确实落回深处（`_v7.png`）。

调试通道（都只在 `_trace.on` 存在时生效，不碰鼠标/前台）：`_cmd.req` 写
`page=<key>` 切页、写 `openvideo` 把预览打到第一条视频（`Shell.debugOpenFirstVideo`），
`_shot.req` 写输出名触发应用内自截图。

---

## 2026-12-06 补记：桌面调试指向原生 + 七项体验修复 + 全量测试体系

### 1. 入口错位（本轮最重要的一个坑）

桌面快捷方式指到了 `启动 Mediary 调试.bat` → `debug-launcher.ps1` → `flutter run -d web-server --web-port 8891` + Edge `--app`。
也就是说「视频看不了 / 整机文件拿不到 / 音频倍速 >1」这三条，都是在**旧 Web 版**上看到的，原生端本来没有。三条在 Release 上实测均不成立（视频样片 1920×1080/6s 正常出画面；`/api/index` 覆盖 C:/ E:/ 共 185153 条；音频播放器无 >1× 控件）。

处置：`debug-launcher.ps1` 默认改 `flutter run -d windows --no-pub`（`-Web/-WebPort/-Device/-NoLaunch` 保留旧链路）；`启动 Mediary.bat` 改为 `call 启动 Mediary 桌面版.bat`；桌面 `Mediary.lnk` 指向 `启动 Mediary 桌面版.bat`，`Mediary 调试.lnk` 重指原生。**Web 版按 NOCC 要求搁置：`serve.ps1`、`app/web` 一律不动。**

### 2. 图片拖动跳位（`viewer_surface.dart` 整文件重写）

病根是 `InteractiveViewer(constrained: false, boundaryMargin: 240)`：内容小于视口时 `boundaryRect` 把内容夹回左上，第一次拖动就被"吸"回左边。
改为自管 `_s/_o/_fit`：单指严格 1:1 平移 + `_clampOffset()`（强制至少 96px 内容可见，内容 < 192px 时强制居中）+ 滚轮以光标为不动点 `exp(-dy·0.0022)` + 双击 fit ↔ 1:1。渲染链路 `ClipRect > MouseRegion > Listener > GestureDetector > Stack > Positioned`。

### 3. 整设备文件 + 侧栏盘符分组

`library.dart` 加 `driveOf()`（取路径前两位 `X:`）、`drives` getter、`page == 'drive:X'` 分支、`pageTitle` → 「X 盘」；`sidebar.dart` 加「设备」区（放在「分类」之前，折叠侧栏也能看见）。实测侧栏：C 盘 7975 / E 盘 25。

### 4. 音频倍速恒 1.0

桌面 `plat/dom_io.dart` 原来 `openAudioClip` 直接 `null`（桌面根本没有音频播放器），倍速只可能来自 Web 版 `HTMLAudioElement`。改成模块级 `Player`：`open(play:false)` → `setRate(1.0)` → `setVolume(volume*100)`，play 前再钉一次 `setRate(1.0)`。

### 5. 集合卡随机 4 图封面 / 6. 日历缩略图放大

`CoverMosaic` 新增 `thumbs`，`_pick()` 用线性同余最多试 12 次凑 4 张去重，结果按 `id|成员数|首条id` 缓存；四套版式统一 4 格。日历 `_DayThumb` 46→64、月格 84→108、月格内日缩略图 18→32（间距 3→4）。

### 7. 构建期元素无限嵌套导致 `[frame] Stack Overflow`（本轮真正的 bug）

现象：`B4-其它可预览` 21 条、`C1-列宽瀑布流` 2 条 `[frame] Stack Overflow`，Release 下 F1 必 FAIL。

根因（debug 版抓到）：`HtmlRenderThumb` 在桌面端没有 iframe 探测，`hostHtmlProbing()` 返回 null → `_failed = true` → `build` 退回 `ContentThumb`；而 `ContentThumb` 见 `kind == html && htmlDisplayable == true` 又立刻返回 `HtmlRenderThumb`。**两边互相转手，元素一层层嵌套挂载**，最终 `Normal element mounting (9377 frames)` 打穿栈，断言 `'owner!._debugCurrentBuildTarget == this'`。

修复：`ContentThumb` 增加 `htmlRender` 开关，`HtmlRenderThumb` 退回时传 `htmlRender: false`，循环断掉。改后 `F1-无未捕获异常` PASS，两侧场景恢复正常。

### 8. 全量测试体系

`test\README.md`（口径 A–F + 落地断言表 + 环境级不稳定记录）、`test\run_all.ps1`（analyze → test → build → 服务门禁 → 场景表驱动 + 自截图 → 逐场景异常归因 → 页面唯一性 → 日志断言 → F3/F4 分场景预算 → 报告）、`test\gate.ps1`、`test\install-git-hook.ps1`、`test\manual-checklist.md`。

`_cmd.req` 新增的调试动作（均需 `_trace.on`）：`close`、`openfirst=image|audio|pdf|html|doc`、`side=expand`、`scroll=<px>`、`search=<q>`、`view=<mode>`。

**提交即触发（2026-12-06 落地）**：仓库已 git init，core.hooksPath=.githooks，.githooks/pre-commit 调 test/gate.ps1（全量：analyze → 单测 → Release 构建 → 全部行为场景），非 0 退出即拒绝提交。首提交 558d544 是"钩子先跑全量、PASS-WITH-FLAKY 才落地"的实证；另用临时失败钩子验证过拒绝路径（exit 1、HEAD 不动）。.gitignore 只让源码/脚本入库，构建产物、扫描缓存、每次都会变的报告与取证图不入库。runner 自身也按"证据优先"改过一轮：冷启动最多重试 3 次、读不到退出码时用本次启动后新落的 WER dump 佐证原生崩溃、截图 3 次空手时若期间有原生崩溃记 FLAKY 而非 FAIL、日志断言改按行首时间戳筛本轮（应用每次启动会截断 _trace.log，按字节偏移会漏掉早段的 FRAME 行）。判定口径与坑位记录见 test\README.md。

### 9. 偶发原生崩溃（环境级，已定性）

切页瞬间约 1/4 概率进程直接消失、Dart 无异常。`%LOCALAPPDATA%\CrashDumps` 里 4 份 minidump 解析结果：3 份出错模块是 NVIDIA D3D 用户态驱动 `nvwgf2umx.dll`（0xC0000005），1 份在 engine 侧邻域；时间早于本轮改动。已排除内存、集合抽图、截图通道三条假设。runner 因此单列 `R1-原生崩溃`，不再把它误记成产品缺陷。

### 10. Web 形态边缘化（2026-12-07）

产品形态只有 **Flutter Windows 原生 + 本机 Dart 索引服务**。Web 版（`app/web`、`serve.ps1`、项目根 `index.html`、`debug-launcher.ps1 -Web`）全部**保留不删**，但已退出产品路径：桌面快捷方式只指原生 exe，测试体系不覆盖 Web，Web 特有的缺陷不再修。原因很直接——浏览器沙箱里没有盘符、没有内嵌视频、音频倍速跟随浏览器设置，2026-12-06 那三条「缺陷」报告就是入口指错到 Web 造成的假象。边界与恢复条件见 `docs/adr/0004-web-legacy-retired.md`。
