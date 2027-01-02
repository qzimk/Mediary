---
date: 2027-01-01
kind: perf
status: draft
---

# 镜子编码分段打点：先分清 976ms 墙钟花在哪

实机 trace `MIRROR rows=402590 wall=976ms` 只有总墙钟，分不清增量失效整表重拼、构造期整表拷贝与收尾整块拷贝各占多少。本次只加 trace-only 分段账（begin/carried/rewritten/finish/poolKB）、不改编码与增量口径，下一小步对着最大那段改。
