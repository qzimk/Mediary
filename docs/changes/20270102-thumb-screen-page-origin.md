---
date: 2027-01-02
kind: perf
status: draft
---

# 缩略图一屏批次起点改为切页动作：首张/停稳从动作起算

THUMBSCREEN 此前只能拿批首请求当起点，量不到切页动作到首张上屏的真实等待。`Library.setPage` 真换页与 `goBack` 落页把动作递给批次账，日志新增 `origin/pageKind/actionLagMs`（路径页只记种类、动作过期回落批首口径明说），仅 MEDIARY_TRACE 开启时工作，正式版行为不变。
