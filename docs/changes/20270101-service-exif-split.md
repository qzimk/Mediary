---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第三块：EXIF 读取搬入 service/lib/exif.dart
  自 bin/mediary_service.dart 机械搬移，注释原样跟随、行为不变、无改名；VM 上 analyze 零问题、service 单测 70/70 与拆分基线一致，业主实机门禁待攒批验证。
