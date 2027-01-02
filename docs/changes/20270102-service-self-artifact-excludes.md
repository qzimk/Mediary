---
date: 2027-01-02
kind: fix
status: draft
---

- 索引服务自家产物排除改位置无关判定（索引坡长跑观察）：旧
  %USERPROFILE% 字面量前缀从未命中真实事件路径，项目搬家后
  worktree 的 test/reports 与 service/.waves/.websnaps 被当用户
  文件收纳，写报告就触发脏目录重算并反复重写索引缓存；改按产物
  段名、mediary 祖先产物子树与展开后的 USERPROFILE 前缀判定，
  全量扫描、脏目录与启动清理同一口径。修复后实机长跑复测待服务
  重启后观察，不冒充已验证。
