---
date: 2027-01-02
kind: perf
status: draft
---

# 缩略图请求总账打点：冷热来源与总耗时一行可算中位/p95

UI/UX 爬坡定位缩略图出图速度时发现：THUMB/THUMBQUEUE 只量冷解码内部与队列等待，内存/磁盘命中静默无账，切页到上屏算不出中位/p95、冷热缓存分不开。`ThumbEngine.request` 入口补 trace-only 的 THUMBREQ 一行账（src 分 mem/disk/cold/pending/deferred-*/failed-*，ms 为请求到终态总耗时），只在 MEDIARY_TRACE 开启时工作，正式版行为不变。
