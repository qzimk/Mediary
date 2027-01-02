---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第九块（scanner 本体）：Scanner 类与 kMaxEntries 搬入 service/lib/scanner.dart
  自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变；唯一改名 _saveCache 改 saveCache（bin 的 shutdown 路径一处块外调用），bin 内四个随之无用的 import 一并移除。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
