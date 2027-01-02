---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第八块（scanner 上半）：扩展名表、跳过名单、解码池与回填任务搬入 service/lib/scanner.dart
  自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变；Scanner 本体约 1000 行待下一小步并入，跨文件符号改公开名（mediaExts / ProbePool / BackfillJob 等），bin 内调用点同步改名。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
