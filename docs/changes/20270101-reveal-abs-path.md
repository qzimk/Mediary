---
date: 2027-01-01
kind: fix
status: draft
---

# 信息栏「打开位置」不定位：displayPath 不是磁盘路径

业主实机报：信息栏打开文件所在位置，资源管理器没定位到所在文件夹。

根因：`file_panel._reveal` 传的是 `item.displayPath`（展示用 `dir/name` 拼法、去前导斜杠），不是磁盘绝对路径；`explorer /select,<相对路径>` 只开默认位置、不选中。同一错误还出现在 `_openWith`（打开方式）与 preview 一处外部打开，其余调用点本就用 `absPath`。

处置：三处统一改 `item.absPath`，注释记明 displayPath 只许展示、不许当磁盘路径。`_path` 展示回退与 Text 展示保留不变。
