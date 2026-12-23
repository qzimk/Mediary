---
doc: changelog
status: active
drafted: 2026-12-22
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# 变更碎片（changes）

这里放「每次改动的一小段」，不是提交日志，也不是完整设计文档。

## 什么时候写

- 用户可见的变化（功能、修复、性能、UI 文案/形态）各写一条；
- 纯内部重构/测试基础设施，如果会影响发版说明，也写一条；
- 一次改动一个文件，文件名 `YYYYMMDD-短横线短语.md`，例如 `20261222-scrollbar-track.md`。

## 格式

复制 `0000-template.md`，保留 front matter：

```markdown
---
date: 2026-12-22
kind: ui        # feature / fix / perf / ui / test / docs / infra
status: draft   # draft=未消费；consumed=已写进 release notes
---

- 一句话标题
  两句说明：为什么改、用户看到什么。
```

- 标题一行，说明最多两句；不要贴代码、不要贴长读数。
- `kind` 只用于汇总分组，建议就用上面 7 个值。
- `status: draft` 表示还没进 release notes；发版把它抄进去后改成 `consumed`（或移到 `archive/`）。

## 汇总

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File test\changes.ps1
```

只打印未消费（`status: draft`）的碎片，按 `kind` 分组，输出 Markdown 到屏幕；**不改任何文件**。发版时复制到 release notes，再把对应文件改成 `consumed`。

## 与 ADR 的分工

- 碎片：一句话能说清的用户变化，发版要汇总。
- ADR：有取舍、有备选方案、以后可能被推翻的决定；长期保留，不随发版消费。
