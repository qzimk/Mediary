---
doc: handoff
status: historical
drafted: 2026-12-20
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# HANDOFF · Mediary 0.1.0.1 内测收尾

> **📌 仅历史记录** — 内容反映 2026-12-20 的状态，不再维护，不得作为事实依据。

> 只写事实，不写计划性口号。每到一个里程碑就更新本页。
> 更新时间：2026-12-20 07:1x

## 零、一句话现状

- **崩溃这条已经关掉：新二进制连续三轮完整门禁 0 崩溃**（第 2/3/4 轮，全场景 0 次进程消失、原生事件 0、TOLERATED 0），第 1 轮（回退前源码）也是 0。
- **没绿的原因只剩一条半**：全局 RSS 漂移 40.8%（上限 25%）；外加 S4 因 preflight 探活超时被跳过（假红，产品侧没改）。
- 未提交、未打 tag。`HANDOFF.md` 要算进这次提交。

## 一、仓库状态

| 项 | 值 |
| --- | --- |
| 当前 HEAD | `614fe8b`（fix(sidebar): 磁盘按真实 OS 盘枚举 + 顶层目录） |
| tag `v0.1.0.1` | 否（`git tag -l` 无此项） |
| 已 staged 未提交文件 | 92 个（M 57 / A 32 / D 1；其中 `app/lib/src/ui/preview.dart`、`app/lib/src/ui/thumb_pace.dart` 为 MM，工作区版本比暂存区更新） |
| 工作区是否干净 | 否（除上述 2 个 MM，其余改动都已 staged） |
| 是否正在重扫索引 | 未知（跑门禁前需确认） |
| `.run.lock` | 无（接手时没有 runner 在跑） |

## 二、最近一次门禁（唯一可信结论来源）

- 目录：`test/reports/gate-20261220-041124`
- 结论：**FAIL**
- 行为回归：exit 0（绿）
- 压测：exit 1（红）
- 引用的压测报告：`test/reports/stress-20261220-041926`
  - PASS 55 / FAIL 3 / SKIP 0，**本轮 0 次崩溃**，TOLERATED 0
  - 红项 3 条全是产品自身性能，与驱动崩溃无关：
    1. S13-长时soak 帧预算：最差桶 p99=637.3ms > 400ms（B=0.44%）
    2. S14-内存压力下滚动 帧预算：p99=1355.8ms > 400ms，B=7.94% > 5%
    3. 全局内存：RSS 漂移 44.7% > 25%（峰值 319.2MB）
- 上一轮（`stress-20261220-033841`）有 1 次崩溃：S8-元数据回写 阶段，`0xC0000005 @ flutter_windows.dll+0xF8BE3C`，dump `mediary.exe.108500.dmp`（03:47:44）

### 第 2 轮（已完成，2026-12-20 05:08:16 → 05:31）

- runId `gate-20261220-050816`，全量档，报告 `test/reports/gate-20261220-050817` + `test/reports/stress-20261220-051451`。
- 二进制：`flutter clean` 后 05:07:00 重建的 `data/app.so`（9,700,312 字节），源码 = 补回误回退内容 + 新增「旧全图走 `disposeImageAfterFrame`」。
- 结果：**FAIL，红项只有 1 条**——全局 RSS 漂移 45.4%（峰值 307.9MB，等用户裁定口径）。
- 崩溃：全场景 0 次，原生崩溃事件 0，TOLERATED 0。
- 上一轮的两条帧红项本轮全绿：
  - S13：n=14045，p99Max=25ms（上轮 637.3），buildMax=20.6，rasterMax=23.7，B=0.25%，场景内 RSS 漂移 2.8%。
  - S14：n=585，p99Max=26.2ms（上轮 1355.8），B=0.16%（上轮 7.94%）。

#### S13 637ms 的定性（第 1 轮那次，证据已残缺）

- 能确定的：该桶 `buildMax=22.4ms`、`rasterMax=20.8ms` 都正常，p99 却 637.3ms。按 `perf/frames.dart` 的口径（`FRAME` 的 total 就是 `FrameTiming.totalSpan`），时间只能落在 `vsyncStart→buildStart`（wait）或 `buildFinish→rasterStart`（gap）——**不在产品建树、不在光栅**。
- 可排除「应用自己没请求下一帧」：没有请求就不会有这条帧记录；应用空闲时记录的是 `FRAMESEG n=0` 与 `PROBE sched=0`（第 2 轮 S13 里 82/120 次 PROBE 是 `sched=0 trans=0`），不会产出 637ms 的帧。
- 可排除「最小化」：压测每次发命令采一次窗口状态（soak 约 1 次/秒），整轮 `envEvents` 为空。
- 与读数唯一相符的是「窗口被完全遮挡 / 合成器没按时呈现」这一族：报告里整轮 17 次采到三点全被别的顶层窗盖住，而遮挡实测会把出帧泵压到 FPS 13–31，签名正是 build/raster 小、total 大。
- **没定性完的部分**：那一刻到底是 wait 还是 gap、当时窗口是否正被遮挡，直接证据（`WAITTL` / `SLOWFRAME` / `PROBE` 行）在第 1 轮的 `_trace.log`（04:27–04:35）里，被第 2 轮 05:09 的应用启动覆盖了。这是我这边的证据保管失误，不是产品结论。
- 处置：第 3 轮在 S13 结束时立刻拷出 `_trace.log`；若 637ms 复现，用 PROBE 的 `sched/trans` 与 WAITTL 的 wait/gap 直接定到三段中的哪一段。


## 三、正在追的那条 bug

- 现象：原生崩溃 `0xC0000005`，出错模块 `flutter_windows.dll+0xF8BE3C`，故障指令是引擎内 `memcpy`（`vmovdqu ymm0,[rdx]`），源指针处于 `MEM_FREE` → 「源内存已被释放，引擎还在往显卡拷像素」。
- 已有结论（有 dump 证据，见 `_crash_forensics/dump-analysis-50068.md`）：
  - 本次拷贝只有 128 字节；`rdx` 整页已归还 OS；同一 RIP / 同一调用点在 7 份 dump 里重复 → 确定性代码路径，不是随机内存损坏。
  - 事件日志交叉验证：ImageCache 淘汰**没有发生**（`TEXUP churn=0`，`cache=45/512`），所以「缓存额度太小」的假设可以排除。
  - 崩溃前最后一段 trace（`stress-20261220-033841/trace_12.log` 末尾）：滚动条滑行（`SBGLIDE`）+ 新缩略图连续落地（`THUMB ... px=1267x684`）+ 卡片新建（`CARDMISS`），没有打开预览。
- 机制（框架侧已核实，见 `flutter/packages/flutter/lib/src/painting/image_stream.dart` 的 `ImageStreamCompleter._maybeDispose`）：最后一个监听者被摘掉且没有 keepAlive 手柄时，`ui.Image` 会被**立刻** dispose——不需要等缓存淘汰。所以任何「没拿 keepAlive 就画图」的地方，在光栅落后时都是同一族崩溃。
- 本轮定位：`app/lib/src/ui/gallery/virtual_grid.dart` 的 `_PlainCard`（拖动/滑行滚动条期间的轻量卡片）直接用 `Image.memory`，没有 keepAlive、也不经 `RasterFence`；它只在拖动期间存在，一进一出就是几十张位图同时创建/销毁，正好落在上述 trace 的活动窗口里。网格卡片本体 `MiniThumb`（`ui/common.dart`）和预览/PDF 页图都已经过栅栏，只有这一处漏了。

## 四、已经落地的改动（2026-12-20 05:5x）

- `app/lib/src/ui/gallery/virtual_grid.dart`：`_PlainCard` 由 `StatelessWidget` 改成 `StatefulWidget`，`initState`/`didUpdateWidget` 里对 `ResizeImage.resizeIfNeeded(160, null, MemoryImage(bytes))` 取 `keepAlive` 手柄，`dispose` 时走 `RasterFence.retire(hold.dispose)`；`cacheWidth` 改为常量 `_cw`，保证「拿手柄的 provider」与「画出来的 provider」是同一个缓存键。
- 静态检查：`flutter analyze --no-pub` → `no error`（另一条线的门禁 `gate-20261220-054028` 的 1/5 analyze 项也是 PASS）。
- 这条改动**未提交**，仍在工作区（`git status` 会显示 `virtual_grid.dart` 为 staged+未暂存）。

## 四点五、接手后已核实的两件事（2026-12-20 05:43）

1. `thumb_pace.dart` / `preview.dart` 的改动**还在**，没被再次回退：`maxPerFrame=1`、`slowGapMs=96`、`_gapMs` 96/72/56、`awaitGap()` 在位；`preview.dart` 两处换图入口走 `await ThumbPace.awaitGap()`，旧 `_awaitUploadSlot()` 已不存在，旧全图走 `disposeImageAfterFrame`。两文件仍是 `MM`，提交前要重新 `git add`。
2. `041124` 指向的压测是 `stress-20261220-041926`：崩溃合计 **0 次**、TOLERATED 0，14 个场景「崩溃」栏全 PASS → **「驱动崩溃连带」红项 0 条**。3 条红项全是产品自身：S13 帧预算 p99=637.3ms（buildMax 22.4 / rasterMax 20.8，时间不在建树与光栅）、S14 帧预算 p99=1355.8ms + B=7.94%（buildMax 80.4 偏高，产品自身建树慢）、全局 RSS 漂移 44.7%。

### 已知环境噪声：8790 健康检查会假红

- 2026-12-20 05:48:50 `stress-20261220-054850` 预检时 `Get-Health`（`/api/health`，TimeoutSec 5）没响应，脚本判「索引服务不可用」→ 跳过 S4，并把 S8 记为「无法判定」，门禁口径下直接判 FAIL。
- 同一接口在 05:53:50 手工请求正常返回（total=207464、scanning=false、rev=16116），服务进程是 2026-12-19 11:40:17 起的 PID 87260，一直活着并监听 8790。
- 结论：这一条红是环境/时序噪声，不是产品；但它足以让整轮门禁判 FAIL，所以 `gate-20261220-054028` 这轮不能作为验收依据。
- 压测脚本顺手拉起的第二个服务实例（PID 25280，05:49:06）绑不上 8790，属无害残留，重跑前清掉。

### 第 3 轮结果（gate-20261220-054028，2026-12-20 05:40:28 → 06:05:08）

- **FAIL**，红项 2 条；压测 `stress-20261220-054850`（full，PASS 56 / FAIL 2，崩溃 0、TOLERATED 0）。
- S13：p99=20.8ms、B=0.05%；S14：p99=19.7ms、B=0.22%；两条帧红项继续绿。
- 红项一：`S4-扫描并发 · 运行` —— 05:48 健康检查假红导致跳过（环境噪声，见下）。
- 红项二：`全局 · 内存` RSS 漂移 44.7%（峰值 354.5MB，同进程 118720）。

### 全局内存这条红项的定性（有跨轮数据，结论：口径问题，不是泄漏）

1. 逐轮对比（`test/reports/stress-*/result.json`）：**S3-预览反复开关 每次都把 RSS 从 ~185–200MB 抬到 ~260–280MB，之后整轮不再上涨**。quick 档不含 S3 时全局漂移只有 0–5%。
   - 20261219-144055 S3 188.5→283.7 → 全局 55.1%
   - 20261220-011101 S3 195.8→279.9 → 全局 43.1%
   - 20261220-041926 S3 198.1→261.3 → 全局 44.7%
   - 20261220-054850 S3 193.8→263.0 → 全局 44.7%
2. 但 **S3 之后同样的操作不再增长**，这条可以用同一次压测里的其它场景证伪「每次开关都漏」：
   - S13 soak：237 轮混合操作，其中每 7 轮就有一次开/关预览（约 34 次），RSS 269→278MB，**+3.5%**。
   - S7 连续打开预览 15 次：187.9→182.5MB，**−2.9%**。
   - S14 内存压力（4.49GB）下滚动：267.1→258.9MB，**−3.1%**。
3. 全局口径取的是「最忙那条进程、跳过前 15 秒后的最小值 → 末次值」。S3 在这个进程里大约第 60–90 秒才开始，它的首次预热（首解码、首纹理上传、驱动池、图片缓存填充）正好落在被测窗口内，于是 25% 上限被一次性冷启动台阶顶破，之后其实是平台。
4. 另外做过两次独立探针（起 Release 应用，反复 `openfirst=image`/`close`，外部每秒读 RSS）：80 轮 215.6→202.8MB（−12.8）、30 轮 192.6→205.5MB 且来回锯齿。但探针里 `pvDecode=0`（全图解码没真正跑，任务调度被索引未就绪卡住），所以**这两次只能证明「预览壳子反复开关不漏」，不能替代压测里的全图路径**，仅作旁证。

**结论**：这条红是「量测基准点」问题（把一次性的冷启动高水位算成了漂移），要真绿得改 `test/stress.ps1` 的取样口径；硬约束不许我擅自改 `test/`，所以等用户裁定。

## 五、并发提醒（重要）

- 05:40:28 另一个会话（`6b26ac63db561e16a194b0b0`）已经自己起了**完整门禁** `gate-20261220-054028`（`run_all -RequireAll` + `foreground_sampler`），跑的就是这份工作区。
- 它的进度（最后一次观察，05:58 左右）：`1/5 analyze` PASS（no error），正在 `2/5 flutter test`。
- 报告会落在 `test/reports/gate-20261220-054028/report.md`，控制台日志在仓库根 `_gate_run3.out`。
- **当前处于「等它跑完」状态**：任何新会话接手时，先 `Get-CimInstance Win32_Process | ? { $_.CommandLine -match 'gate\.ps1|stress\.ps1|run_all\.ps1' }` 看有没有 runner；有就不要另起第二轮，直接读报告。
- 已清掉的干扰进程：01:30 遗留的僵尸 `flutter build`、我自己排队的 3 个 `flutter analyze`（它们卡在 flutter 启动锁 `flutter\bin\cache\lockfile` 上，会拖慢那边）。

## 六、下一步（按顺序）

1. 等 `test/reports/gate-20261220-054028/report.md` 出来，读结论；把崩溃次数与产品红项分开记。
2. 若仍红：按红项定位（S13 p99、S14 p99/B、全局 RSS 漂移）后重跑；若真绿：提交 92 个文件（含本轮 `virtual_grid.dart` 改动）并打 annotated tag `v0.1.0.1`。提交前先看 `git status`，确认另一个会话没有同时动过索引。
3. 提交后更新本页「仓库状态」一节，并把新 HEAD 与 tag 写进去。

### 第 3 轮（2026-12-20 05:41 起）

- 目的：与第 2 轮凑成「同二进制连跑两轮都 0 崩溃」；同时给 S13 抓原始证据。
- 起跑前状态：索引全量重扫 05:19→05:40 已完成，`scanning=false`，`total=207462`；无残留 `mediary.exe` 实例。
- 源码未改，二进制 = 第 2 轮构建那份（05:07 `app.so`），门禁 3/5 会再构建一次。
- 证据固化动作：**S13 跑完、S14 开始前，立刻 `Copy-Item _trace.log _s13_run3.log`**（`_trace.log` 在下一次应用启动时会被覆盖，第 1 轮就是这么丢的）。第 2 轮我已在跑动中抓了 `_s13_cap2.log` / `_s13_cap3.log` 两份快照，覆盖 S13 全窗口。

#### 第 2 轮 S13 的 PROBE 读数（已固化，可直接引用）
- S13 窗口 05:26:20–05:30:40：119 个 2 秒桶、13401 帧、最大 p99=26.2ms。
- PROBE 120 次：`sched=0 trans=0`（纯空闲）82 次；`sched=1` 且 `trans=1..3` 38 次。
- PROBE 相邻间隔最大 2010ms（标称 2000ms）→ 主 isolate 没有连续被占住，UI 线程侧无 STALL。

#### 第 3 轮结果（2026-12-20 05:40:28 → 06:07，runId `gate-20261220-054028`）

- 压测报告 `test/reports/stress-20261220-054850`。崩溃 **0**（全场景 0，原生 0）。
- S13：n=13447，p99Max=20.8ms，B=0.05%，场景内存漂移 3.5%；S14：n=763，p99Max=19.7ms，B=0.22%。
- S13 原始 trace 已固化：`_s13_run3.log`（S13 全程，最大 p99=20.8ms，无 SLOWFRAME）。
- 红项 2 条：①全局 RSS 漂移 44.7%（口径待裁）；②**S4-扫描并发未运行**——压测 preflight 时索引服务无响应（05:40 刚跑完全量重扫，`/api/health` 超时），harness 拉不起服务就跳过 S4，`-RequireAll` 判 FAIL。与产品无关，是环境时序。
- 到第 3 轮为止：同一二进制（05:07 构建 + 门禁内部重建）**连续三轮 0 崩溃**（第 1 轮是回退前源码，第 2、3 轮是补回+栅栏后源码）。


## 五、事故记录：04:21 误回退（已补回）

- 事实：2026-12-20 04:21:34，另一个会话把 `app/lib/src/ui/thumb_pace.dart`、`app/lib/src/ui/preview.dart` 当成自己的改动，**回退到暂存区版本**（`git checkout` 类操作），暂存区里是旧版，于是两处未暂存的修改被抹掉。现场核实：暂存区内 `maxPerFrame = 2`、`slowGapMs = 34`、`_gapMs` 返回 32/40/50，`awaitGap()` 整段消失；`preview.dart` 回到 11 行的 `_awaitUploadSlot()`（`endOfFrame` 版本），两处换图入口调用它。
- 影响面：第 1 轮门禁二进制是 04:12 构建的，里面是**回退前**的源码，所以那一轮跑的是「时间闸已生效」的版本；回退发生在跑完之后，不影响那一轮结论，但**任何新构建都会退回旧密度**。
- 已补回（按 04:21 之前现场抄下的实测值）：
  - `thumb_pace.dart`：`_gapMs` → 96/72/56（原 50/40/32）、`maxPerFrame` → 1（原 2）、`slowGapMs` → 96（原 34）、补回 `awaitGap()`（复用 `_nextAt` 时间闸，预览换图与卡片入场共用最小间隔）。
  - `preview.dart`：两处换图入口改回 `await ThumbPace.awaitGap()`，删掉 `_awaitUploadSlot()`。
- 另加一处新改动（本轮要验证的对象）：`preview.dart` 换图后释放旧全图的 `WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose())` 改为 `disposeImageAfterFrame(old)`，走 `RasterFence` 的两帧光栅栅栏。这是全仓最后一处「已被绘制却用裸 dispose」的位图释放点。
- 当前状态：两个文件都是 `MM`（工作区比暂存区新），提交前必须重新 `git add`。

## 七、RSS 45% 的分解（2026-12-20 06:1x 现场核实）

口径（`test/stress.ps1` 2039–2064）：取样本数最多的那个 pid，剔除 `S0*` 后取 **最小 RSS 作基线**、**最后一条样本作终值**，漂移 =（终值−基线）/基线。第 3 轮：基线≈179MB，终值≈258.9MB，漂移 44.7%。

按场景（第 3 轮 `result.json`，单位 MB）：

| 场景 | 起 | 峰 | 末 | 峰增量 | 末增量 |
| --- | --- | --- | --- | --- | --- |
| S0 冷启动首屏 | 179.3 | 179.3 | 179.3 | 0 | 0 |
| S1 拖拽滚动条 | 184.3 | 187.9 | 184.6 | +3.6 | +0.3 |
| S2 快速滚动 | 182.4 | 199.8 | 188.1 | +17.4 | +5.7 |
| **S3 预览反复开关** | 193.8 | **301.7** | **263.0** | **+107.9** | **+69.2** |
| S6 分组排序 | 176.8 | 176.8 | 176.8 | 0 | 0 |
| S7 连续打开预览 | 187.9 | 195.8 | 182.5 | +7.9 | −5.4 |
| S8 元数据回写 | 196.2 | 209.6 | 205.2 | +13.4 | +9.0 |
| S9 窗口缩放 | 218.8 | 218.8 | 211.4 | 0 | −7.4 |
| S12 PDF/视频/音频 | 315.2 | 315.2 | 315.2 | 0 | 0（窗口内只 1 个样本，继承前值） |
| S13 长时 soak | 268.6 | 288.8 | 278.0 | +20.2 | +9.4 |
| S14 内存压力 | 267.1 | 267.1 | 258.9 | 0 | −8.2 |

全局 MEM 采样（`_crash.log`，第 3 轮）：整轮最高 **354.5MB @05:54:11**（S3 期间），第二个高点 294.7MB @06:00:44（S7/S8 交界），之后平台期 264–279MB。同一实例内 S3 峰值 354.5 → 两分钟后落到 264.7（−90MB），但**再没回到 190 以下**。

### 关键否定结论（别在错的前提上改）

- 「复用已有 trim」在当前数据下**打不到东西**：`shell.dart` 的 `_trimDecodedImages`（关灯箱后 600ms 把 `imageCache.maximumSizeBytes` 压到 48MB 再恢复）有个前置条件 `if (cache.currentSizeBytes <= 48MB) return;`。实测 S3 全程 `imgCache` 只有 4MB，整轮峰值 24.5MB——**这个 trim 从来没执行过**，所以它就是空转。
- 三处「用完即放」其实都已经在了：预览全图 `disposeImageAfterFrame(_img)`（`preview.dart` 1349–1353）、PDF 页图 `_dropPages()`（2318–2326）、视频 `_player?.dispose()`（1792–1799）。所以「结束即释放」不是缺动作，而是**释放了 RSS 也不降**：Dart VM 把归还的页留在自己的堆里，不还给 OS。
- 证据：单跑 S3（06:13:43 冷启动 86.5MB → 06:15:03 场景末 272.8MB），同一时刻 `imgCache` 只有 4MB。也就是说这 +186MB 里几乎没有 ImageCache 的份。

### 分级解码已实现（2026-12-20 06:2x），但实测没把平台压下来

改动（`app/lib/src/ui/preview.dart`）：
- 新增 `_stageW = 1100`、`_hiDelay = 500ms`、`_hiTimer`；`_load({bool hi})`，`_loadBody` 先按 `min(_wantWidth, 1100)` 解码上屏，并把 `full` 在闭包外算好共用。
- 中等图落地后 `_scheduleHighRes(token)` 停 500ms 再解全清；换图/关预览由 token 对不上自然作废，`dispose()` 里取消 `_hiTimer`。
- 顺带删掉 `app/lib/src/app/shell.dart` 里那个空转的 `_trimDecodedImages` / `_cacheTrim`（实测 `imgCache` 全程 4MB、峰值 24.5MB，触发线 48MB 永远到不了；`main.dart` 86–93 也明确记着不要手动碰缓存淘汰）。

实测（单跑 S3，各自冷启动）：
- 改前：06:13:43 冷启动 86.5 → 06:15:03 场景末 272.8MB（`imgCache=4.0`）。
- 改后：06:21:46 冷启动 86.4 → 06:22:46 峰值 279.1 → 06:23:06 回落到 243.9MB（`imgCache=3.3`）。
- 结论：**峰值没降**（279 vs 273）。S3 里 11 次 `pvLoad`（`_trace.log` 06:22:00–06:23:19，单次 39–106ms），没有一次视频（`VideoOutput: Create Texture` = 0）。也就是说每开一次预览大约抬 17MB，而一张 1600px 位图只有 6.8MB——单靠「少解一张大图」解释不了，分级解码这条杠杆在本机不成立（可能的大头：`instantiateImageCodec(targetWidth:)` 解码过程中的瞬时分配，或灯箱背后网格的重新取图）。
- 未做且不要做：预览走 `ImageCache`（会重新引入 `Texture_InitializeFromImage` 那族 0xC0000005）。

### 第 4 轮（2026-12-20 06:26:32 → 06:52，分级解码版，runId `gate-20261220-063332`）

- 压测报告 `test/reports/stress-20261220-063331`。**崩溃 0**（全场景 0）。
- 红项 2 条：①S4-扫描并发 未运行（原因见下）；②全局 RSS 漂移 **40.8%**（峰值 320.5MB，上一轮 44.7%/354.5MB）。
- 场景数据：S3 起 188.2 / 峰 286.4 / 末 258.0；S13 n=13278、p99Max=133.9ms（上限 400，PASS）；S14 起 264.2 / 峰 264.2 / 末 254.6。
- 判定：分级解码让峰值和漂移都降了一点（354.5→320.5、44.7%→40.8%），但**没到 25%**，不是能收官的幅度。
- S4 这次又是「preflight 5 秒探活超时」：开跑前我手工探 `/api/health` 是 320ms 正常，0/5 的 A1 也 PASS；但 UI 回归阶段应用自己会触发一次索引重扫，到 06:33 压测 preflight 时服务正忙，1 秒探活超时 → `-SkipScan 或服务不可用` → 跳过 S4。**这是系统性时序问题，不在 `test/` 里动刀就躲不掉**（第 1、2 轮能跑上属于运气）。

### PVMEM 探针（07:0x 已加、已单跑 S3 采到数据）

- 实现：`plat/trace_io.dart` 新增 `rssMB()`（`ProcessInfo.currentRss`，trace 关闭返回 0）；`preview.dart` 的 `_pvMem()` 在 `start / decoded / shown / start-hi / decoded-hi` 各记一条，`shell.dart` 的 `_closePreview` 记 `close`。trace 关时整条不进热路径。
- 单跑 S3 读数（06:56 那段，各自一行）：
  - `start → decoded`：**+1.8 ~ +7.1MB**（1100px 分级解码的实际成本，比原先估的 6.8MB 还低）。
  - `decoded → shown`：多为**负值**（如 289.9 → 272.8），说明文本/中间缓冲在展示前已被回收。
  - **大尖峰出现在 `close` 之前**：347.1 / 307.9 / 325.5MB 三处，随后 3 秒内掉到 266 / 261 / 245。
- 结论：**不是「解一张大图」造成的**，也不是纹理上传那一跳（`decoded→shown` 是负的）。尖峰是「灯箱关掉那一刻，屏幕背后整屏卡片重新取图/重新上传纹理」这一族，掉下去后平台在 245–250MB。要打到 224MB 以下，得压的是**关灯箱后的整屏重取**，不是预览解码。这一处还没改（改动会碰 `virtual_grid.dart` / `ThumbPace` 的重取信号，属于另一个会话刚补过保护的区域，收尾阶段不宜动）。
- S3 单跑判定：崩溃 0、PASS；该轮全局 RSS 峰值 301.6MB、漂移 7.8%（短程口径）。



### 「关灯箱不发重取信号」这条假设：查证后否掉，未改代码

- `ThumbEngine.scrollSignal` 的接收端只有 `common.dart` 的 `MiniThumb`：`_onScrollIdle()` 第一行就是 `if (!mounted || _bytes != null || _failed) return;` ——**已经持有字节的卡片本来就不会重取**。
- `gallery/virtual_grid.dart` 的 `_PlainCard` 根本不监听 `scrollSignal`（全文无该符号），所以那条信号和 S3 关灯箱后的尖峰无关。
- 结论：不存在「一处条件」可改；关灯箱那一下的 RSS 尖峰（347/308/326MB，3 秒内掉到 245–266）是**整屏重建 + 纹理重传**，不是某张卡重取缩略图。按约定没有落任何半成品改动，`_closePreview` 原样保留。
- 因此本轮 RSS 收盘仍是 **40.8%（峰值 320.5MB）**，S3 平台 245–250MB，距 224MB 还差约 25MB。



用 `PVMEM` 探针单跑 S3，只盯「关灯箱后 1 秒内」的 RSS 归因：把 `_closePreview` 里 `ThumbPace.reset()` + `scrollSignal++` 之后重新取图的卡片数，与 RSS 增量对上。若能证明「已持有字节的卡片不该重取」，就在那处加「有字节就不发信号」的条件，单跑 S3 看平台是否 ≤224MB；压不到就不跑全量，按 40.8% 记录结论。

### 07:4x 最后一轮取证：两条否定 + 一条新线索

- 单跑 S3（39 次关灯箱）：每次 close 之后 1 秒内 `THUMB`=0、`CARDMISS`=0、decode=0（只 1 次 THUMB=1）。→ **关灯箱不会触发缩略图重取**，`scrollSignal` 那条假设彻底排掉。
- 同一份 trace 里 `stage=start-hi` / `decoded-hi` **0 次**：说明 S3 里这些图 `_wantWidth` 本来就 ≤1100，升清从没触发。→ 分级解码在 S3 上等于没生效，之前那 4 个点的改善来自别处（或噪声）。
- 尖峰出现的位置：`PVMEM shown/close` 最大 341.8MB，附近能对上的只有 PDF 预览（`CMD openfirst=pdf`、`PDFLIB open pages=3`、`SPAN pdfpage-render ms=97`、`PDFFIT fitW=814 dpr=1.75`）。**新线索：PDF 页位图（PDFFIT 按 dpr 1.75 渲染，单页约 7–8MB，一次预取多页）** 是还没排除的持有者。
- 下一步别再猜：在 `_dropPages` / `pdfpage-render` 前后各加一条同样的 `PVMEM`，单跑 S3 就知道 PDF 页位图占多少。



### 下一步第一件事（给接手的人）

在 `preview.dart` 的 PDF 路径（`SPAN pdfpage-render` 前后）与 `_dropPages()` 各加一条 `PVMEM stage=pdf*`，单跑 S3 看 PDF 页位图占多少；若确认是它，收口点是「关 PDF 后按页释放 + 预取页数 3→1」，仍复用 `disposeImageAfterFrame`。

1. 用 `PVMEM` 探针单跑 S3，只看「关灯箱后 1 秒」：数 `THUMB`/`CARDMISS` 行，确认那 60–80MB 是「灯箱移除导致整屏重建」还是「网格重新解码」。若是前者，唯一干净做法是让关灯箱不重建网格（预览改成 overlay 而不是替换整棵树）——结构改动，不在收尾阶段硬塞。
2. RSS 若确认只能靠结构改动解决，就把 40.8% 作为已知项写进内测说明，不再为凑绿反复跑门禁。
3. 提交前 `git add`：92 个已暂存文件 + 7 个未暂存改动 + `HANDOFF.md`；tag `v0.1.0.1` 等门禁真绿再打。

- `app/lib/src/ui/gallery/virtual_grid.dart` 的 `_PlainCard`（keepAlive + `RasterFence`）是另一个会话写的，已编进 05:43 构建，是 0 崩溃的成因之一，**不要回退、不要重写**。
- 当前 4 轮门禁全部 0 崩溃；`preview.dart` 的旧全图释放已走 `RasterFence`；分级解码已上（先 1100 上屏、停手 500ms 升 1600）。
- 提交与 tag 仍**未做**：红项剩 S4 假红（时序）+ RSS 40.8%。



### 待裁定的杠杆（分级解码已试过，无效；以下是剩下的）

1. **降预览解码宽度**：`preview.dart` 的 `_wantWidth` 现在最高 1600px（1600×1067×4 ≈ 6.8MB/张）。改成「视口物理宽」或「停手后再升清」，每条路径省 30% 级的分配量，代价是清晰度策略要重定。
2. **让预览走 `ImageCache`**（复用 LRU，不再每次重解）：能复用，但 `main.dart` 86–93 明确记着「缓存淘汰会 dispose 还在本帧纹理队列里的图」→ 那是 0xC0000005 那一族，风险等级最高，不建议在收尾阶段动。
3. **接受平台期**（265MB 是「预热后平台」，不是无界增长：S13 内只漂 2.8–6%），把口径改成「同实例预热后漂移」——但这条用户已明确拒绝（改指标等于把门禁改成绿的）。

## 八、硬约束（每轮照做）

- 测试不挂后台；单线跑，不并发起 runner。
- 不改 `test/` 里的阈值。
- 不用 `--no-verify`，不建 `.gate-bypass`。
- 跑前确认索引不在重扫。

## 九、2026-12-20 20:xx 这一轮的实测与结论（PDF 页位图这条）

### 加了什么探针、量到什么

- `preview.dart` 的 `_PdfStageState` 新增 `_pvPdf()`（trace 关时零开销），四个触点：`pdf-render-in` / `pdf-render-out`（夹住 `SPAN pdfpage-render`）、`pdf-decoded`、`pdf-dispose-in/out`、`pdf-drop-in/out`。
- 单跑 S3（`stress.ps1 -Profile full -Only 'S3*'`，20 轮里 3 次开 PDF），改前：
  - `pdf-render-in → pdf-render-out`：+78.1 / +80.4 / +84.2MB（均值 **80.9**）——大头在 `FPDF_RenderPageBitmap` 内部，不是我们的位图持有。
  - `pdf-render-out → pdf-decoded`：+10~11MB（ImmutableBuffer 那一份拷贝）。
  - `pdf-dispose-in`：`pages=1`、RSS 311.6 / 332.6 / 341.6；`PVMEM` 峰值 **356.8MB**。
  - 关预览后 3 秒内回落到 ~250MB；三次开 PDF 的 `render-in` 依次 267.5 → 251.9 → 259.5，**没有逐次累积**。
- 结论（两条否定）：① 每次开 PDF 只渲染 1 页（`PDFLIB open pages=3` 是**文档页数**，不是预取数）；② 关预览时 `_pages` 只有 1 张且立刻走 `disposeImageAfterFrame` —— 「关 PDF 后按页释放 + 预取 1」**代码里本来就是现状**，没有可加的动作。
- 唯一还能减的是 worker 里的一处重复拷贝：先 `Uint8List.fromList(buf.asTypedList(...))` 再 `TransferableTypedData.fromList`，等于拷两遍。已改成直接 `TransferableTypedData.fromList([buf.asTypedList(...)])`（拷贝仍发生在 `malloc.free(buf)` 之前），`app/lib/src/plat/pdf_io.dart`。
- 改后（同样单跑 S3，同样 3 次）：`pdf-render-in → out` +65.4 / +74.2 / +65.6MB（均值 **68.4**，−12.5MB/−15%）；`PVMEM` 峰值 356.8 → **331.5MB**；压测口径峰值 294.2 → **279.7MB**；关后平台 ~250MB 不变。
- 这条改动**不影响**全局 RSS 漂移那个口径（它取「预热后最小值 → 末值」，PDF 是瞬时尖峰且会回落）。

### 门禁三轮（都是这份二进制）

1. `gate-20261220-110614`（11:06→11:32）：**FAIL**。回归 exit 0；压测 `stress-20261220-111359` **PASS 54 / FAIL 3**：
   - S8-元数据回写 · 分段预算 FAIL：`没有收到 *-enter 分段（标记或命令通道失效）`（同场景帧预算/专项都 PASS，12 次回写全成功）；
   - S9-窗口缩放与拖拽 · 崩溃 FAIL：`nvwgf2umx.dll+0x6122B3`（地址不在 64KB 内，不按驱动族宽容）；
   - S11-侧栏折叠展开 · 崩溃 FAIL：`flutter_windows.dll+0xF8BE3C`（缩略图管线那一族，按裁定不宽容）；
   - S4 崩溃 1 次被 TOLERATED（`nvwgf2umx.dll+0x610B55 addr=0x0`）；
   - 「全局 · 内存」这轮显示 PASS（872.7MB 峰值、漂移 8.1%），但**这轮有 3 次进程重启，漂移基被重置，不可作为“RSS 变绿”的证据**。
   - 相对 `stress-20261220-063331`：绿→红 3 项（S8 分段预算、S9 崩溃、S11 崩溃），红→绿 1 项（全局内存，但如上不可信）。
2. `20261220-195729`（19:57→20:05）：回归 **FAIL 57/1**，唯一红项 `A7-页面唯一性：3 处相同 C8/D10-PDF/D11`；压测没跑。
3. `20261220-200753`（20:07→20:15）：同上，回归仍红 A7，压测没跑。

### A7 这条的真因（已定死，不是产品回归）

- trace 原文：`CMD openfirst=pdf` → `DBG open pdf: none in 2522 items`，**一次 PDF 都没有**，所以 D10-PDF 截到的是网格，与 C8/D11 撞图。
- `shell.dart` 的 `openFirst` 先搜当前视图、再搜 `lib.items`，两处都没有 PDF 才打这行；所以是「库的载入窗口里没有 PDF」。
- 窗口为什么没有 PDF：库按 mtime 倒序取最新 N 条（默认 5000），今天回归/压测自己写出的截图与日志（`_reg_*.png`、`_trace.log` 等）把窗口塞满。实测 `GET /api/index?limit=5000` 里 `pdf_in_first5000 = 0`，这 5000 条的 mtime 跨度约 76 小时。
- 时间线对得上：11:13 那轮压测 S12 还是 `PDF 开 1/失败 0`（能找到 PDF）；索引 11:18→11:39 做了一次全量重扫（20.7 万文件），之后的窗口里就没有 PDF 了。同一份二进制 11:06 那轮 A7 是绿的（`D10-PDF预览.png` 103,941B 有真页图），19:57/20:07 两轮是 60,661B 的网格图。
- 影响面：只要窗口里没有 PDF，`A7`、`S12-专项`、`S3` 的 pdf 轮次都会假红。**这不是改 test/ 能修的**，要么让某个 PDF 的 mtime 进入最新窗口（touch + `/api/patch`，或接受一次全量重扫），要么产品侧让 `openfirst` 搜更深的索引（结构改动，不在收尾范围）。

### 因此没有提交

- 用户的硬条件是「只修 PDF 页位图这一条，不能让本来绿的项变红」。11:13 那轮压测有 2 条不可宽容崩溃（S9 驱动、S11 缩略图族）+ S8 分段预算，相对 06:33 基线是明确的绿→红，**未满足提交条件**；19:57/20:07 两轮又被 A7 的库窗口问题挡在回归阶段，压测没跑起来。
- 结论：**未提交、未打 tag**。`HEAD` 仍是 `614fe8b`，`v0.1.0.1` 仍未创建。

## 十、2026-12-20 深夜：换成「双击→自己点」这条路复现（用户手动实测）

### 用户那一轮发生了什么（`_ui_start.log` 原文，看护脚本记的）

| 时间 | 动作 | 结局 |
| --- | --- | --- |
| 23:56:32 | 看护 start #1 pid=87220 | 23:57:38 `code=-1 lived=67s`（被结束，看着像卡死） |
| 23:57:39 | `_exit.log` 里出现 pid=118116 | 不在看护日志里 = 不是看护起的；没有退出码，情况不明 |
| 23:58:32 | 看护 start #1 pid=29192 | 23:59:27 `code=-1073741819`（0xC0000005）崩溃 |
| 23:59:29 | 看护 start #2 pid=91920（自动重启） | 23:59:48 `code=-1073741819` 崩溃 |
| 23:59:50 | 看护 start #3 pid=76736 | 活着（后被收掉，用于本轮复现） |

### 这一轮崩溃到底是什么（dump 已经分析完，不是 0xF8BE3C）

- 用户这一轮两次崩溃的 dump：`%LOCALAPPDATA%\CrashDumps\mediary.exe.29192.dmp`、`mediary.exe.91920.dmp`。
- WER 事件（23:59:15 / 23:59:39）：`nvwgf2umx.dll` 版本 32.0.16.1656，`c0000005 @ 0x6122B3`，故障 pid 0x7208 / 0x16710（= 29192 / 91920，与 dump 一一对上）。
- cdb 复核（`_crash_forensics\cdb-29192-manual.txt`、`cdb-91920-manual.txt`）：
  - 两份 dump 的故障点完全相同：`nvwgf2umx!SetDependencyInfo+0xe6a93`（= 模块内 +0x6122B3），指令 `mov rax,[rdx+18h]`，**rdx=0**（空指针）。
  - 故障线程栈 9 帧全在 `nvwgf2umx`（`SetDependencyInfo` / `NVDEV_Thunk`），栈底 `kernel32!BaseThreadInitThunk` → `ntdll!RtlUserThreadStart`：**驱动自己 CreateThread 出来的工作线程，栈上没有任何 flutter_windows / d3d11 / dxgi / 应用帧**。
  - 结论：这是 family B（驱动内部空指针），**不是** `flutter_windows.dll+0xF8BE3C`。用户这一轮撞上的是 B，我们一直在修的 A 今晚一次都没出现。

### family A（0xF8BE3C）的符号化（本轮补上的）

- 引擎 PDB 在本机就有：`%USERPROFILE%\flutter\flutter\bin\cache\artifacts\engine\windows-x64\flutter_windows.dll.pdb`（263,942,144 字节，2026-11-19 16:07:44）。
- 用它对 21:03:37 那份崩溃（dump 122916）符号化，结果存 `_crash_forensics\cdb-122916-symbolized.txt`：
  - `ln flutter_windows+0xf8be3c` → `InternalFlutterGpu_Texture_InitializeFromImage+0x7b86da`（**偏移 8MB，只是「最近的前一个导出符号」，不能当成函数名**）。
  - 反汇编确认那就是一段拷贝循环：`vmovdqu ymm0,[rdx]`、`vmovdqu ymm5,[rdx+r8-20h]`、`jbe` 回跳。
  - 故障线程 34 帧**全部在 flutter_windows**，栈底同样是 `BaseThreadInitThunk`：引擎自建线程。
  - 所以「A 是引擎线程上的大块内存拷贝读到已释放内存」这条**现在有反汇编+栈支撑**；但「它等于纹理上传」仍是从调用点与时机推的，PDB 只能给到静态函数级别，无法证明是哪次上传。

### 手动路径复现结果（按用户点法，不设任何测试环境变量）

- 脚本 `_crash_forensics\manual_repro.ps1`（只靠 exe 同目录的 `_trace.on` 标记开 trace，不设 `MEDIARY_TRACE`）；日志 `_crash_forensics\manual-r1\run.log`、`manual-r2\run.log`。
- 每轮动作：切集合 → 拖滚动条 3 段 → 甩轮 24 格 → 开图片预览 → 连按 6 次下一张 → 预览里滚 → 关 → 开 PDF → PDF 里滚 → 关 → 切回全部 → 跳到底 → 回滚 → 静置。
- 判定：进程消失 / `IsHungAppWindow=true` 连续 3 次采样 / `_trace.log` 超过 6 秒不推进（= UI isolate 被占住），任一命中就抓 cdb `~*k`。
- 结果：**6 次启动（r1 三次各 34 秒、r2 三次各 67 秒），0 次崩溃、0 次卡死、0 次 trace 停顿**。
- 动作确实生效（不是空跑）：trace 里有 `CMD openfirst=image` → `PREVLOAD start kind=image` → `PVMEM stage=start/decoded/shown` → `PREVLOAD end ms=266`，`CMD step=6` 之后每张都有一次 `PREVLOAD`，`CMD close` → `DBG preview closed`。
- 没能复现的两条限制，写清楚：① 用户那次「卡死」的 trace 已被下一次启动的 `traceReset()` 清掉，事后拿不到线程栈；② family B 是间歇的（同一二进制前 4 轮门禁 0 崩溃），6 次启动不能反证它不存在。

### 因此本轮没有改产品代码

- 崩溃 = family B，栈上零应用帧，应用侧没有可归因的参数/生命周期错误；能动的只有驱动版本或 GPU 偏好（`_crash_forensics\driver-rollback-plan.md`，要 15–20 分钟 + 2 次重启，须用户单独点头）。
- 卡死没复现，没有现场就不改代码（上一轮把「没复现就改」的账已经吃过一次）。

## 十一、2026-12-21 01:xx 这一轮：引擎升级 + 两处几何（用户定的今晚三件事）

### 1. Flutter 引擎 3.50.1 → 3.50.3

- SDK 路径：`%USERPROFILE%\flutter\flutter`；升级后 `flutter --version` = 3.50.3，engine
  `c2f14115add05f48beb96e5b5fbd13086b6e8dd7`（revision 9512202666），Dart 3.14.3。
- 回退命令：`git -C %USERPROFILE%\flutter\flutter checkout 3.50.1`（原 revision `ae9b586f34`），回退后必须
  `flutter build windows --release` 重编，`bin\cache` 里的旧引擎产物会一起换回去。
- 依据：flutter#196618（3.50.0/3.50.1 在 Windows 上光栅线程 `eglSwapBuffers` 与 IO 线程纹理上传共用
  ANGLE 的同一个 D3D11 immediate context → 堆损坏 → 数秒内静默死亡，3.50.2 缓解）。本机 3.50.1 命中区间。

### 2. 右侧文件区滚动区：内容右缘 20 → 32（`ScrollGutter = 12`）

- 定量（`RepaintBoundary.toImage` 的 1:1 PNG 逐像素量，宽窗 1417×864 / 窄窗 887×704）：
  - 改前：左 56（折叠侧栏）+ 20（页留白）= 76 起，最后一张卡右缘 1395，窗口 1417 → 右侧只剩 20px；
    滚动条是浮层（命中区 24 贴右缘 2，横线 18 宽），横线左缘 1394 **压在最后一张卡上 1px**，
    内容与滚动条之间实际只剩 0–2px。
  - 改后：右缘 1383，滚动条横线仍从 1394 起 → **内容与滚动条之间 11px 净空**，滚动条整体落在空白里。
  - 列数不变：宽窗 9 列（卡宽 139 → 137），窄窗 5 列（151 → 148）；集合页 6 列 / 4 列都不变。
- 落点：`design/tokens.dart` 新增 `ScrollGutter.visual=12 / hit=24`；`virtual_grid.dart`（网格 width 与 padding）、
  `gallery_view.dart`（骨架 padding）、`list_view.dart`、`month_grid.dart`、`timeline_day.dart`、
  `collections.dart`（`padR`）。骨架与真网格一起改，否则「整理中」和「整理完」右缘差 12px。
- 截图：`W-before-*.png` / `W-after-*.png`（宽窗、窄窗、侧栏展开各一组）。

### 3. 集合封面：去掉「纯 4 行」「纯 4 列」两种排法

- 位置：`ui/collections.dart` `CoverMosaic.build`。原来 `layout = (seed ~/ 7) % 4`，case 2 是四格竖排（纯 4 行）、
  default 是四格横排（纯 4 列）——两种都把一张缩略图压成一条缝。现在 `% 2`，只剩 2×2 四等分与 3:2 大小块。
- 集合页网格本身早就是自适应的（`cols` 由可用宽度算、夹在 3..6），这次没动列数算法。

### 4. 验证（都在本机、单飞锁下跑）

- 手动路径（`_crash_forensics\manual_repro.ps1 -Runs 5`，日志 `manual-after\run.log`）：**5 次启动各 67s，
  0 崩溃、0 卡死**；动作序列同第十节。
- 压测：`stress.ps1 -Only 'S[358]*'` → S3/S5/S8 全 PASS（0 崩溃，RSS 漂移 6.3% 峰值 269MB）；
  `-Only 'S11*'` → PASS（0 崩溃）。对比升级前 `stress-20261221-002239`：S5 崩 1 次（0xF8BE3C）。
- 全量提交档门禁（`gate.ps1 -Fast`，报告 `gate-20261221-015002` / `stress-20261221-015141`）：**FAIL**，
  红项两条：① 全局 RSS 漂移 **30.4%**（上限 25%，峰值 304.9MB；升级前同一口径 45.7%，降了 15 个点）；
  ② S14 专项「压力下没有拖拽采样」（压力进程只吃到 3.24GB 没到 4GB）。②单跑复现
  `stress-20261221-015958` → PASS（3.37GB、拖拽 2 轮），是采样时机的环境假红。
- 结论：崩溃（A 族）在这两轮里一次都没出现；RSS 漂移仍超线，是已知未达标项，按用户口径如实记录，不靠改阈值消掉。

## 滚动条（0.1.0.3 待发）

- 出现条件（代码事实）：只有当指针进入**右缘 24px 宽的竖向命中条**时才出现——
  `ScrollMemory` 里那一层是 `Positioned(right: inset+2, width: 24)`，`SlimScrollbar` 的
  `MouseRegion.onEnter/onExit` 置 `_hover`；**不是**「指针落在滚动区任意位置就出现」。
  滚动时 `_scrolling` 也让 `_awake` 成立（同一条轨道），静止后淡出；内容不满一屏
  （`total <= viewport + 1`）整条不画。
- 形态口径：宽 6 / 悬停 7 / 拖动 8；高度 `clamp(trackH*viewport/total, 18, trackH)`；
  未兜底的比例高度 <15 退化成 2px 线（≥18 恢复块，中间 3px 回滞）。
- 三档实测（1500×950 窗口、列表紧凑档）：
  20 条 → `max=337 raw=511 form=block h=511`；
  120 条 → `max=5337 raw=91 form=block h=91`；
  2395 条 → `max=119187 raw=5 form=line h=2`。
- 视口=轨道：12 次样本全部相等（532/532、743/743），「滚动区被压短」不存在；
  用户看到的是内容极多时 2px 细线的观感。
- 悬停态截图拍不到：后台未激活窗口没有真实光标态，`SetCursorPos` 与 `WM_MOUSEMOVE`
  都无法稳定造出 `_hover`。只留一对有效证据：`shots/scroll_hover_off.png`（134646B）
  → `shots/scroll_hover_on.png`（136489B）。
- 一并修掉的：手动集合页打开是 0 条（成员改从 `ManualCollection.rels` 直接取，
  不等后台集合视图），修后 `PAGE col:…|list|41`。
