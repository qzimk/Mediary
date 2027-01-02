---
date: 2027-01-01
kind: infra
status: draft
---

- 索引服务分段打点补齐（索引坡）：scan done 日志带 enum/book 两段耗时拆分，
  cache saved / cache loaded 日志带落盘与冷启动读缓存耗时；纯日志新增、
  注释只增不减，扫描与落盘行为不变。目的是定位首次索引等待等在哪一段：
  枚举、落账解码、finalizing 落盘、冷启动读缓存四段都有读数后，
  冷路径合成树验证再对照。VM analyze 与 service 单测结果见当轮爬坡汇报，
  业主实机读数待下次扫描/重启服务时采集，未验证前不下优化结论。
