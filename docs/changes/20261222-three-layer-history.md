---
date: 2026-12-22
kind: infra
status: draft
---

- 三层历史记录：提交规范、门禁附注、ADR 与变更碎片
  提交前只做轻量检查，push 前跑全量门禁并把 PASS/FAIL 写进 `git notes`；新增 `docs/COMMITS.md`、`docs/adr/`、`docs/changes/` 三层记录，发版时用 `test/changes.ps1` 汇总未消费碎片。
