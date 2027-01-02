---
date: 2027-01-02
kind: perf
status: draft
---

# 缩略图一屏批次里程碑打点：首张上屏与停稳补齐一行账

THUMBREQ 只有单请求账，回答不了切页后首张上屏与整屏补齐要多久。网格面请求突发成批记 THUMBSCREEN（firstMs 首张真图终态、settleMs 最后一张终态、n/done 与 mem/disk/cold/pending/deferred/failed 计数、settled 标记），仅 MEDIARY_TRACE 开启时工作，正式版行为不变；切页动作起点与视口分母信号尚未递到缩略图层，批首请求为起点、口径在代码注释里明说，不冒充视口全部上屏。
