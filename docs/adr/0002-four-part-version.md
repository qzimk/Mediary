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

# ADR-0002：四段版本号规则

- 状态：已接受
- 日期：2026-12-22
- 相关：`docs/VERSIONING.md`、`app/pubspec.yaml`、`app/windows/runner/Runner.rc`、`.github/workflows/release.yml`

## 背景

测试报告、发布产物和代码快照必须能互相对上。三段版本（`0.1.0`）只能表达对外批次，无法区分「同一对外版本的第几次冻结」；用日期或 commit 数又会让对外版本不纯净。项目需要一套人能读、产物能带、报告能引用的编号。

## 备选方案

1. 只用三段 SemVer：简单，但同一版本多次冻结时，报告与产物无法一一对应。
2. 日期版本（`2026.12.22`）：时间清楚，但无法表达功能批次/修复批次，排序也不直观。
3. commit 数作为构建号：自动，但 rebase/分支会让号跳变，且和「一个快照一个号」不一致。
4. 四段 `主.次.修.构建`：前三段对外，第四段内部快照号；pubspec 用 `+build` 映射。

## 决定

采用方案 4，规则以 `docs/VERSIONING.md` 为准：

- 四段：`主.次.修.构建`，例 `0.1.0.1`；按位比较，不把第四段当小数。
- 第四段只增不减；一个快照一个号，与一次冻结提交一一对应，并打同号 annotated tag（`v0.1.0.1`）。
- `pubspec.yaml` 写 `0.1.0+1`，与四段 `0.1.0.1` 是同一个号；构建号进 exe 文件版本属性。
- 每份 gate / stress / run_all 报告头部必须有 `- 本轮 版本=x.y.z.N commit=短哈希`，由 `runlock.ps1` 的 `Get-RunVersionLine()` 生成；缺这一行视为规则未执行。
- 快照期间不改代码；要改就开下一个快照。

## 后果

- 正面：报告、产物、tag、pubspec 四者同源；对外版本不被压测/文档提交污染；构建号可追溯。
- 负面/风险：人类容易把 `0.1.0.10` 当成 1.0；第四段会一直增长；快照期间改代码会造成「报告和产物不是同一份」；tag/报告不一致时不能引用读数。
- 后续：发版脚本继续只读 `app/pubspec.yaml` 作为唯一真源；`gate_note.ps1 -Range <tag>..HEAD` 在打 tag 前核对范围内提交都有 PASS 附注。
