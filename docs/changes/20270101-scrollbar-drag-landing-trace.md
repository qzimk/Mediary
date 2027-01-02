---
date: 2027-01-01
kind: perf
status: draft
---

# 滚动条拖动落点误差打点：先实测再改

业主定「精准定位用户拉滚动条」为 UI/UX 爬坡关键问题。`SlimScrollbar` 此前只有 moves/jumps 计数，没有落点误差账。本次只加 trace-only 打点、不改落地行为：拖动中采样目标像素与实际偏移差的最大值（`_scrubMaxErr`），松手落一行 `SBDRAG`（终点误差、最大误差、冻结/实时 maxScrollExtent 对照、冻结换算比例），用来判误差来自冻结比例、实时夹停还是估算抖动。实机读数待 MEDIARY_TRACE 采集后再定改法。
