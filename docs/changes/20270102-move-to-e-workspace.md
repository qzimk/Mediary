---
date: 2027-01-02
kind: infra
status: draft
---

# 项目从桌面搬到 E:\Workspace

业主决定（2027-01-02）：主工作区、Mediary-worktrees 与 Mediary 快捷方式从桌面搬到 `E:\Workspace\`，赶在三条爬坡建 worktree 之前，避免搬两次。

处置：复制校验后删除桌面原件；`debug-launcher.ps1` 与 `service/run_service.ps1` 默认路径改新位置（注释只加）；`docs/工作区与分支.md` 追加搬迁登记，§1 快照表不改；归档文档历史路径不动。旧 worktree 的 gitdir 指针用 `git worktree repair` 指向新位置。
