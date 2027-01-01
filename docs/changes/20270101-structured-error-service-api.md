---
date: 2027-01-01
kind: feat
status: draft
---

- 结构化错误迁移到服务 API（0.4）
  服务侧 29 处错误响应统一为 `{error, code, message, retryable, details?}`，旧 `error` 字符串保留兼容；码表追加 `bad_request`、`method_not_allowed`（只增不改名）。客户端新增 `MediaryError.fromServiceResponse` 与 `LocalService.lastError`，旧路径返回值不变。服务侧与客户端各补单测；本机门禁待跑，实机未验证。
