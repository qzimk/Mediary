---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第四块：索引状态与条目存储搬入 service/lib/index_store.dart
  ScanState / IndexStore / driveKeyOf 自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变、无改名；kTag / kIndexVersion 为索引格式常量，随 IndexStore 序列化一并搬移，bin 侧经 import 继续用原名。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
