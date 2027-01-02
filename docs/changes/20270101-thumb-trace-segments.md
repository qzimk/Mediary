---
date: 2027-01-01
kind: perf
status: draft
---

# 缩略图分段计时修正：读盘段恒为 0、队列等待无账

UI/UX 爬坡定位缩略图出图速度时发现：`_imageThumb` 的分段秒表在整文件读盘之后才启动，THUMB 行 `read=` 恒约 0、读盘耗时被记进解码段；调度档队列等待此前完全无打点。秒表改到读盘前启动，`_buildScheduled` 补队列等待打点（≥16ms 才打一行），均只在 MEDIARY_TRACE 开启时工作，正式版行为不变。
