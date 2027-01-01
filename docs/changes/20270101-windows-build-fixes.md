---
date: 2027-01-01
kind: fix
status: draft
---

# Windows 新克隆构建两处修复

- app/windows/CMakeLists.txt 加 add_compile_options(/utf-8)：源码 UTF-8 无 BOM 含中文注释，MSVC 按代码页 936 读取崩语法，业主 worktree 实机复现。
- build_installer.ps1 dart 兜底路径少一层 bin，修正为 flutter\bin\cache。
