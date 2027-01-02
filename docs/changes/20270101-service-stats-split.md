---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第七块（scanner 前置块）：服务日志与链路记账搬入 service/lib/stats.dart
  WatchStats / kWatchStats / kDirtyStats / _log 自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变；_log 改公开名 log，bin 内 28 处调用同步改名。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
