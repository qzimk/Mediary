---
doc: adr
status: active
drafted: 2026-12-22
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# ADR-0003：3D 预览 MVP 范围

- 状态：已接受（0.2.0 范围；未实现）
- 日期：2026-12-22
- 相关：`docs/roadmap.md` 0.2.0、`docs/spec/改进目标书-媒体文件主线-20261204-1416.md`、`app/lib/src/imps/mesh.dart`、`app/lib/src/ui/preview.dart`

## 背景

- 现状：3D 只有网格缩略图，`preview.dart` 对 `MediaKind.model` 走 `_MessageStage`，原文是「MVP 不做网格预览，避免用一个空转的查看器假装支持」。
- `mesh.dart` 只解析 `stl/obj/glb` 的 POSITION+indices，上限 24000 三角形，忽略材质/纹理/动画，相机写死为四分之三视角；`kinds.dart` 登记了 38 个模型扩展名，绝大多数只入库不出图。
- 用户要的是「3D 预览」，同类产品里只有少数同类产品有；Windows 3D 查看器已从系统移除。
- 路线图已写首选：复用软件光栅化，拖动约 320px/简化面，松手高质量帧，不引入原生 GL 子窗口；Flutter Windows 无官方 platform view，原生窗口嵌入会与合成器争 Z 序/DPI/输入。兜底：若 20 万面拖动低于 30fps，才评估原生 GL。

## 备选方案

1. 复用 `mesh.dart` 的软件光栅化，参数化相机 + LOD：无新依赖、进程内、确定性；但 Dart 逐三角形光栅在 10 万面以上可能达不到 30fps。
2. 原生 GL 子窗口 / 外部纹理：性能上限高；但要写 Windows 原生插件，处理 Z 序、DPI、输入转发，且现有驱动崩溃风险会放大。
3. WebView + `model_viewer`：实现快；但重、离线/本地文件路径麻烦、和「进程内渲染」原则冲突，还多一个 WebView2 运行时依赖。
4. 暂不做：保持缩略图 + 占位卡；用户明确在 0.2.0 要 3D 预览，不满足需求。

## 决定

采用方案 1 作为 MVP，方案 2 只作为性能不达标时的兜底：

- 格式：`stl / obj / glb` 静态网格；`.gltf` 文本 + 外部 `.bin` 作为第二阶段；FBX/3mf/ply/dae/skp 等继续占位。
- 交互：拖动旋转 + 滚轮缩放 + 平移 + 复位；不做动画、材质/纹理编辑、场景树、测量、剖切。
- 画质：平面 Lambert 着色，无贴图/无 PBR；拖动 320px/降面，松手 800–1024px 一帧。
- 上限：文件 ≤64MB（沿用缩略图阈值）、三角形 ≤20 万（超出按步长抽稀）、高分辨率帧 ≤1024px、拖动目标 30fps。
- 先做 1–2 天性能验证（320/640px × 5k/24k/10 万/20 万面的单帧耗时、RSS），用实测决定是否继续方案 1；不达标再评估方案 2。

## 后果

- 正面：复用现有解析/光栅，MVP 估算 11–19 人日；无新依赖；软件光栅确定性好，适合截图/帧时间门禁；失败可回退到占位卡，不假装支持。
- 负面/风险：
  - 软件光栅在 10 万面以上可能到不了 30fps；每帧 `px+depth` 分配和 `decodeImageFromPixels` 纹理上传会带来 GC 与驱动压力，现有 `nvwgf2umx` 崩溃就是纹理上传过密。
  - RSS 门禁当前已是红的（最近一轮漂移 42.9%），3D 的 mesh 数组 + RGBA/depth + `ui.Image` 会让归因更难；门禁没有 GPU 显存指标。
  - glTF 是场景格式，node transform、多 primitive、外部 `.bin`、Draco/meshopt 都要补；只做简单 GLB 会与用户预期不符。
  - 门禁要新增 S3/S12 的 model 场景和小/中/大 fixture；原生路线会让截图对比不确定。
- 后续：先跑性能验证；通过再做解析对齐 → 相机/LOD → 预览 UI → 门禁；`docs/changes` 里每次实现写一条碎片，发版汇总。
