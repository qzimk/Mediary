---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务拆分第一块：配置模块独立成文件
  `ServiceConfig` 自 `service/bin/mediary_service.dart` 机械搬移至 `service/lib/config.dart`，注释原样跟随、行为不变；唯一改名 `_safeIsDir` → `safeIsDir`（跨文件可见性，语义未动）。VM 侧 `dart analyze bin lib test` 零问题、`dart test` 70/70 与拆分基线一致；业主 Windows 实机门禁未跑，冷启动首次索引未实测。
