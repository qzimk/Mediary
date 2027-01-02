---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第六块（scanner 前置块）：盘在线判定与卷信息搬入 service/lib/drives.dart
  driveOnline / volumeTypeOf / volumeLabelOf / kStaleDrives 自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变、无改名；_kernel32 / _msvcrt 私有句柄随块走，driveOnline 依赖 config.dart 的 ServiceConfig.safeIsDir。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
