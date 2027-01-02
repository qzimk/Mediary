---
kind: chore
status: draft
date: 2027-01-02
---

# 脚本路径动态化与本地配置文件

业主 2027-01-02 指令：写死的路径全部改成动态路径，用配置文件配路径。

- 四个脚本去掉含用户名/桌面/E 盘的绝对路径默认值：debug-launcher.ps1、service/run_service.ps1、test/run_all.ps1、packaging/windows/build_installer.ps1。项目根一律由 $PSScriptRoot 相对推导，推导不出直接报错，不再猜机器路径。
- flutter/dart 解析顺序统一：显式参数（-FlutterExe/-DartExe）> 环境变量 MEDIARY_FLUTTER/MEDIARY_DART > 仓库根 mediary.local.json > PATH > 报错并给出可操作提示。
- 新增 mediary.local.example.json 模板（入库）；mediary.local.json 为本机值，.gitignore 忽略。
- run_all 的 SDK 版本筛选保留：version=0.0.0-unknown 的克隆目录仍不当 FLUTTER_ROOT。
- build_installer 的 dart 顺序：参数 > 环境变量 > 配置文件 > 同 SDK 内置 dart > PATH。
- 应用运行时 ffmpeg/ffprobe/LibreOffice 候选表是 PATH 优先的回退候选，性质不同，本次未动。
- 注释只加不减；两处搬迁时写入且已乱码、含绝对路径的注释行随写死路径一并移除，口径由新注释说明。
