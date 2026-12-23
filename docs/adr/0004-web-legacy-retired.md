---
doc: adr
status: active
drafted: 2026-12-07
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# ADR-0004：Web 版边缘化（保留代码，不再维护）

- 状态：已接受（2026-12-07 定，2026-12-23 归档为 ADR）
- 相关：`app/web`、`serve.ps1`、项目根 `index.html`、`debug-launcher.ps1 -Web`、[`docs/项目概览.md`](../项目概览.md)
- 来历：原文件是项目根的 `WEB-LEGACY.md`，因为内容是「决定 + 理由 + 后果」，按 ADR 收编；正文一字未改。

> 状态：**边缘化**，即「代码留着、不再投入、不进测试、不做出入口」。
> 没有删除任何文件——这是产品决定，不是清理决定。

## 为什么

Mediary 的产品形态是 **Flutter Windows 原生桌面应用 + 跨平台 Dart 本机索引服务（端口 8790）**。Web 版是早期为了「在浏览器里看界面」而留的旁路，它天生缺三件事，而这三件事又正好是用户最在意的：

| 能力 | 原生桌面 | Web 版 |
| --- | --- | --- |
| 整机文件索引与盘符浏览 | 有（服务直接读盘） | 无（浏览器沙箱拿不到盘符） |
| 视频内嵌播放 | media_kit / libmpv | 无（只能交回浏览器原生 `<video>`） |
| 音频播放倍速 | 恒 `1.0`（`setRate(1.0)`） | 继承浏览器设置，会出现 `>1×` |

2026-12-06 的三条「缺陷」报告（视频看不了 / 整机文件拿不到 / 音频倍速异常）全部源于桌面快捷方式指向了 Web 调试会话，而不是原生 exe。把入口改到原生后三条同时消失——这也说明继续维护 Web 版只会继续制造「同一个 bug 两套行为」的错觉。

## 涉及哪些文件（都不动、不删）

- `app/web/`：Flutter Web 宿主页（`index.html`、manifest、icons）
- `serve.ps1`：本地静态服务 + Edge `--app` 应用窗（旧入口）
- `index.html`（项目根）：旧 Web 壳页面
- `debug-launcher.ps1 -Web`：保留开关，启动时打印「已边缘化」提示
- 项目根若干 `_preview-html*.png` / `_serve.log` / `_webbuild.log`：历史取证，未入库

## 现在什么行为

1. **桌面快捷方式只指原生**：`Mediary.lnk` → `启动 Mediary 桌面版.bat`；`Mediary 调试.lnk` → `启动 Mediary 调试.bat`（默认 `flutter run -d windows --no-pub`）。
2. **测试体系不覆盖 Web**：`test/` 全部断言只对 Release 原生 exe 生效，Web 不在口径内。
3. **不再修 Web 的缺陷**：报「视频/文件/倍速」问题一律先确认是不是在跑原生。
4. **Flutter Web 编译目标保留**：`app` 仍可 `flutter build web`，只是不作为产品形态验收。

## 如果哪天要恢复

按顺序做三件事，缺一件就还是半成品：① 在本机索引服务侧开放 HTTP 代理，让浏览器能读到盘符列表与文件字节；② 视频/音频改用服务端转码或直链流，不用浏览器原生播放器；③ 把 `test/` 的场景表接一套 Web 版 runner（现有 runner 依赖 `_cmd.req` 文件通道与截图落盘，Web 下需要换通道）。
