---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第十一块（api_server 上半）：MIME 表与磁盘权限审计（_probePath / permsPayload）搬入 service/lib/api_server.dart
  自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变；跨文件改公开名 _mimeByExt -> mimeByExt，bin 内一处调用同步改。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。_Gate / ApiServer 本体下一块再搬，main 留 bin。
