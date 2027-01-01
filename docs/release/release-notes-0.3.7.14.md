---
doc: release
status: draft
drafted: 2027-01-01
reviewed: 2027-01-01
review_scope: 0.3.7 整批冻结提交 484fdd3
verified_commit: 600abe6
supersedes: []
superseded_by: null
---

# Mediary 0.3.7.14

## 本批内容
- 格式对标：音视频/位图矢量格式矩阵补齐，PDF 类退役并入文档（竖版比例改由扩展名判定）。
- 界面线：信息栏、文本卡、占位骨架、表格逻辑等一批修正。
- 文档：STATUS 刷新、格式调研、Rust 模块布局辩论（草案，未生效）。
- 0.4 骨架预览：云端五态/四形态、WebDAV provider、结构化错误迁移到服务 API。未接真实服务器实测，不作为正式功能承诺。
- mediary_lint 入库，仓库新鲜克隆可构建。

## 测试证据
- service dart test 70/70 通过；app flutter analyze 0 error。
- app 单测 440 过 / 5 跳 / 37 失败（Linux 环境）：约 34 个为 golden 字体差异，1 个真失败已修复重跑通过，1 个并行时序抖动单独重跑通过。
- Windows 真机行为场景与安装包构建未在本批验证，待补。
