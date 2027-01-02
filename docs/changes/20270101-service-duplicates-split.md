---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第五块：重复 / 相似图片分组搬入 service/lib/duplicates.dart
  duplicatePayloadAsync / dupPathSet（原 _dupPathSet，一处块外调用随搬移改名）自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变；scanner 块依赖四个块外符号，待前置块抽出后再拆。VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
