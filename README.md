---
doc: guide
status: active
drafted: 2026-12-06
reviewed: 2026-12-23
review_scope: 全文重写（入口页）
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# Mediary

> One Library. Every Format.
> 把整台电脑上的图片、视频、音频、PDF、文档、网页、三维模型收进一个入口，像相册一样浏览，而不是像文件管理器那样逐个点。

**形态**：Windows 原生 Flutter 桌面应用 + 本机 Dart 索引服务（只监听 `127.0.0.1:8790–8799`）。本地优先、无账号、无云；索引只读源文件，唯一会写源文件的是元数据编辑（写入前有快照，可撤销）。

## 怎么跑

| 场景 | 做什么 |
| --- | --- |
| 日常使用 | 双击 `启动 Mediary.bat`（默认入口，转发到桌面版启动器：构建检查 + 拉起索引服务 + 开原生窗口） |
| 只想起界面 | 双击 `启动 Mediary 桌面版.bat` |
| 改代码调试 | 双击 `启动 Mediary 调试.bat` → `debug-launcher.ps1`（默认 `flutter run -d windows`） |
| 跑门禁/压测 | 见 [`test/README.md`](test/README.md)（四条命令 + 报告位置 + 钩子职责） |

## 文档去哪

**先读 [docs/README.md](docs/README.md)** —— 它是文档总规，一张表说清"哪类问题去哪份文件"，表之外的文件不作为事实依据。

最常查的三个：

- 现在到哪了、下一步 → [docs/STATUS.md](docs/STATUS.md)
- 技术栈与模块职责 → [docs/项目概览.md](docs/项目概览.md)
- 某个决定为什么这么定 → [docs/adr/](docs/adr/)

## 仓库怎么排

| 目录 | 放什么 |
| --- | --- |
| `app/` | Flutter 桌面端（`lib/` 源码、`windows/` 原生壳与随包依赖） |
| `service/` | 本机索引服务（纯 `dart:io`，可编译成独立 exe） |
| `test/` | 门禁、压测、回归脚本与报告（报告不入库，落在 `test/reports/`） |
| `docs/` | 全部文档；根目录只留本文件 |
| `screenshots/` `test-assets/` | 界面截图与测试素材 |

Web 版代码保留但不维护（原因与边界见 [ADR-0004](docs/adr/0004-web-legacy-retired.md)）。

## 协议

Mediary 采用 [PolyForm Noncommercial License 1.0.0](LICENSE)（非商业协议）。

- 非商业使用、学习、研究、修改与再分发可以，但必须保留版权声明（`Required Notice: Copyright (c) 2026 qzimk (Mediary)`）与协议全文。
- **严禁商用盈利**：不得将本软件或其衍生作品用于任何商业目的。
- **严禁抄袭冒充**：不得冒充原作者、不得将本软件改名换皮后声称为自己的作品。
- **严禁抹除署名**：不得删除或篡改版权声明与协议文本。

协议全文见 [LICENSE](LICENSE)，官方文本见 https://polyformproject.org/licenses/noncommercial/1.0.0 。
