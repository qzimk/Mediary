---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第十块（watcher）：DirWatcher 与监听 isolate 入口搬入 service/lib/watcher.dart
  自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变、无改名。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
