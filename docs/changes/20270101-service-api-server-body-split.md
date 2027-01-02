---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第十二块（api_server 下半，拆分收官）：kSingleton / kDefaultPort / kPortSpan / _Gate / ApiServer 本体搬入 service/lib/api_server.dart
  自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变、无改名（_Gate 只在块内自用保持私有，单例与端口常量随块走、main 经 import 用原名）；bin 内随之无用的 12 个 import 移除，bin 只剩 main 与 _setBackgroundPriority 入口组装（4176 -> 225 行累计）。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
