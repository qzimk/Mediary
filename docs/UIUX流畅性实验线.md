# UIUX 流畅性实验线（muse/uiux-fluid）

- 分叉点：`8dec8ed`（0.3.5+12，`muse/linux-desktop` 头），2026-12-31 建。
- 目的：UIUX 精美度与操作流畅性自主推进一修订版范围；主对话只挑
  已验证节点 cherry-pick 回主线，不整分支合并。
- 规则：每节点量化指标+截图汇报；指标同口径复测（探针
  `app/test/uiux_baseline_test.dart`）；不碰桌面主仓库；额度克制，
  一主题一节点。

## 指标基线（2026-12-31，云端合成场景实测）

| 指标 | 基线 | 口径 |
|---|---|---|
| 网格滚动 pump 墙钟 p50/max | 15.4ms / 35.0ms | 合成 600 格 jumpTo 30 步，widget test |
| 左栏收展首帧 pump / settle | 17.6ms / 33ms | 合成 AnimatedContainer 236↔56 |
| 缩略图一屏 60 张冷/热 | 122ms / 5ms | ThumbEngine 并发请求，合成 PNG |
| 集合封面 80 张冷/热 | 64ms / 1ms | 常驻 pin 分区 |
| 集合墙首帧 / settle | 228ms / 234ms | 20 集合×4 格 CoverMosaic |
| 探针进程 RSS | 246.7MB | flutter test 进程，非应用本体 |
| 既有预算 | 全过 | perf_budget+cover_speed+thumb_memory 10 项，36s |

## 缺口（未测，不编）

- 真机帧时间（滚动/影幕切换/左栏收展）：云端无 Windows 实机，
  widget pump 墙钟只作同机相对对比；真机需 profile 模式
  FrameTiming 或 DevTools，用户手测时采集。
- 启动到可交互：云端 Linux GUI 未跑；需桌面冷启动计时。
- 应用本体内存（空载/大索引）：探针 RSS 是测试进程；需桌面
  任务管理器或服务 /api 诊断口径。
- 真实照片冷解码：合成小 PNG 偏乐观；既有 perf_budget 合成
  JPEG 40 张冷 <4s/热 <300ms 门槛仍是硬线。

## 节点1：集合墙首帧（2026-12-31）

- 探针口径修正：集合墙预热 1 次 + 冷引擎重复 5 次取中位
  （单跑含 JIT 预热 757ms 不可比）；优化前中位 237ms。
- 改动：MediaSmallCard radius=0/无 overlay 去 DecoratedBox+
  ClipRRect(0)+Stack 三层（一墙 80 格少 240 元素）；
  ThumbEngine.pinItems 建条目→宽档键索引，消每钉一张全扫
  缓存表（80×500 前缀比较），真 O(批大小)。
- 复测：集合墙首帧 229ms / settle 232ms（优化前 237/241，
  噪声内小幅）；全基线同跑受机器负载噪声大（左栏 84ms），
  不作结论。首帧大头仍是 80 个 MiniThumb 初始化+骨架文本
  布局，后续节点攻。
- 验证：analyze 改动文件 0 error（既有 info）；baseline+
  cover_speed+thumb_memory+media_visual_thumb 16 项全过。
