---
date: 2027-01-01
kind: infra
status: draft
---

# 索引服务拆分模块补文件契约头

拆分同步到业主电脑后实机 `dart test` 暴露：新拆出的 10 个模块与 bin 入口缺 `// MED-IARY CONTRACT` 文件头，`file_contract_test` 逐文件契约守卫报 14 处（含既有 dir_enum / singleton / thumb_gen 三处存量缺失）。VM 副本没有该测试文件，所以 VM 70/70 未暴露。

处置：14 个文件统一补契约头（职责/边界/红线/回归），只加注释不改代码；存量三处一并补齐，守卫恢复全绿口径。
