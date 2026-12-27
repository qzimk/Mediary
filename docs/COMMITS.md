---
doc: spec
status: active
drafted: 2026-12-23
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# 提交规范

本文件是 Mediary 的提交信息约定。钩子 `.githooks/commit-msg` 会校验第一行前缀；不合规直接拒绝提交。

## 前缀表

| 前缀 | 用途 | 例子 |
|---|---|---|
| `feat(scope):` | 新增用户可见功能 | `feat(pdf): pdfium FFI 平台层 + image/ffi 依赖 + 打包配置` |
| `fix(scope):` | 修缺陷 | `fix(sidebar): 磁盘按真实 OS 盘枚举 + 顶层目录` |
| `perf(scope):` | 只改性能（行为不变） | `perf(preview): 拖动期间降到 320px 渲染` |
| `test(scope):` | 测试、门禁、压测脚本 | `test(gate): F4 口径只按 build 判码` |
| `docs(scope):` | 文档、ADR、changes | `docs(adr): 记录滚动条形态决定` |
| `release(版本):` | 发版快照提交 | `release(0.1.1.1): 滚动条形态与淡轨道、UI 文案清洗` |
| `chore(scope):` | 工具链、依赖、仓库杂务 | `chore(gitignore): 忽略根目录取证截图/日志` |
| `refactor(scope):` | 重构，不改行为 | `refactor(preview): 抽出门禁附注读写` |
| `style(scope):` | 只改格式/空行/命名排版 | `style(ui): dart format` |
| `build(scope):` | 构建配置、打包 | `build(windows): 补 Runner.rc 版本字段` |
| `ci(scope):` | CI/工作流 | `ci(release): 固定 Flutter 3.50.1` |
| `revert:` | 回滚某次提交 | `revert: feat(pdf): pdfium FFI 平台层` |

- `scope` 可省略，如 `test: 新增 6 组单测`；有明确模块时建议写，方便检索。
- 前缀小写，冒号后必须有一个空格和内容。`Merge ...`、`Revert ...`、`fixup!`、`squash!` 由 git 生成，钩子放行。
- 历史里有未带前缀的旧提交（例如早期的「滚动重构第二笔…」），不追溯改写；从本规范启用起，新提交必须合规。

## 一次提交一件事

- 一个提交只解决一个可复述的问题。提交信息第一行是「做了什么」，正文写「为什么、证据在哪」。
- 不要把「功能 + 顺手重构 + 格式全量」塞进同一笔；拆成 `feat` + `refactor` + `style`。
- 不要把 `app/lib/**` 的行为改动和 `test/**` 的门禁口径改动混在一笔：出问题时分不清是产品回归还是门禁口径变了。
- 正文建议包含：
  - 根因/动机（一两句）；
  - 关键读数或报告路径（如 `gate-20261222-030417`、`p99=28.6ms`）；
  - 如果改了阈值/口径，必须写明「改了什么、为什么」，并单独提交。

## 什么情况允许攒批

- **发版快照**：`release(x.y.z.b)` 可以把本批的多个功能/修复放在一笔，但正文必须按条目列出，并附门禁报告号。
- **机械性全仓改动**：重命名、格式化、批量替换，允许一笔覆盖多文件；正文写清「纯机械、无行为变化」。
- **同一根因的连锁修复**：例如一个 API 改名导致 5 个调用点，允许一笔；但不要顺手改无关文件。
- 除此之外，攒批会让 `git notes` 的门禁附注只能落到整笔上，回滚/二分都变粗。

## 与门禁的关系

- `pre-commit` 跑「代码根本对不对」的**提交档**（约 1–2 分钟）：暂存清单、冲突标记、`.ps1` 语法、`.dart` 格式，
  加 `dart analyze`（0 error）与全部单测（`flutter test`，164 个）；暂存里没有 `.dart` 时后两项跳过。
  **不跑** UI 行为回归、压测、截图比对——那些在推送侧。
- 重量门禁在 `pre-push`：`test\gate.ps1 -Push`（重建 + 全部回归 + 压测 full）。通过后由 `pre-push` 给本次 push 范围写 `git notes`。
- 不要用 `git commit --no-verify` 跳过轻量检查；真跳过了，`post-commit` 仍会记 `PENDING`，push 前仍要过全量门禁。
- 不要用 `git push --no-verify`：git 没有 post-push 钩子，客户端留不下痕；只能在发版清单/CI 侧复核。

## 例子

```
feat(preview): 3D 静态网格预览（glb/obj/stl）

- 复用 imps/mesh.dart 的软件光栅化，拖动 320px 降采样，松手 1024px。
- 只做旋转/缩放/平移，不解析材质/动画。
- 门禁：S3/S12 新增 model 场景，读数见 gate-YYYYMMDD-HHmmss。
```
