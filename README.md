---
doc: guide
status: active
drafted: 2026-12-06
reviewed: 2026-12-31
review_scope: 全文重写（第二门面：带图精美 README）
verified_commit: 04d1ac6
supersedes: []
superseded_by: null
---

<div align="center">

<img src="docs/assets/readme/logo.png" width="96" alt="Mediary 图标" />

# Mediary

**One Library. Every Format.**

把整台电脑上的图片、视频、音频、PDF、文档、网页、三维模型收进一个入口，
像相册一样浏览，而不是像文件管理器那样逐个点。

[![版本](https://img.shields.io/badge/version-0.3.4%2B11-d4a373?style=flat-square)](https://github.com/qzimk/Mediary/releases)
[![平台](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-3a3a3a?style=flat-square)](#平台支持)
[![协议](https://img.shields.io/badge/license-PolyForm%20Noncommercial%201.0.0-3a3a3a?style=flat-square)](LICENSE)
[![本地优先](https://img.shields.io/badge/%E6%9C%AC%E5%9C%B0%E4%BC%98%E5%85%88-%E6%97%A0%E8%B4%A6%E5%8F%B7%20%C2%B7%20%E6%97%A0%E4%BA%91-d4a373?style=flat-square)](#为什么是-mediary)

[下载](#下载) · [核心特性](#核心特性) · [界面一览](#界面一览) · [快速开始](#快速开始) · [文档](#文档) · [协议](#协议)

<img src="docs/assets/readme/overview.webp" alt="Mediary 概览：一个入口收纳全部媒体" width="100%" />

</div>

Mediary 是一个**本地优先的智能媒体库**：原生桌面应用 + 本机索引服务（只监听
`127.0.0.1:8790–8799`）。无账号、无云、不上传你的文件；索引只读源文件，
唯一会写源文件的是元数据编辑（写入前有快照，可撤销）。一个大索引吸纳所有
存储源，不分库——隔离靠分类与智能集合。

> [!NOTE]
> Mediary 仍在快速迭代，尚未到 1.0。当前版本 **0.3.4+11**。
> 云存储接入排在 **0.4**（应用内已有前瞻入口）；影幕「关联」联动 AI、
> 新增「推荐」Tab 与 AI 搜索界面是 0.4→0.5 的前瞻，尚未实现，本文不冒充已有。

## 为什么是 Mediary

文件管理器按文件夹组织文件，媒体散落在整台电脑里，找一张图要翻半天。
Mediary 把顺序倒过来：**先把全部内容索引成一个库，再按内容本身浏览**——
时间轴、分类、智能集合、相似文件、全文与元数据搜索，打开任何格式都在
同一个影幕里完成，不用在十几个软件之间跳。

## 核心特性

**一个大索引，吸纳所有存储源**

- 整盘级本地索引：文件名层先行、内容元数据后台补全，扫描中就能用；
  实时监听文件变化，索引自动跟上。
- 不分库：本地磁盘、移动硬盘、（0.4 起）云存储都是同一个库的存储源，
  用分类与智能集合做隔离。
- 自动排除系统与缓存大文件夹，资源占用紧张时给出警告，不硬扛。

**内容型缩略图，不是文件图标**

- 图片、视频帧、音频波形、PDF、Office、演示文稿、设计稿、工程文件、
  三维模型、字体、文本透视——能生成缩略图就生成，生成不了回退到能打开
  它的软件的真实图标，每种格式至少有回退，骨架图只是过渡态。
- 可见区优先、系统缓存复用、冷解码后台限流：滚动不卡，缩略图不丢。

**影幕：所有格式在同一个窗口里打开**

- 图片查看、视频/音频播放、PDF/文本阅读、演示文稿放映、表格与文档
  呈现，都在影幕内完成；翻页、缩放、页码走统一控件。
- **播放队列**常驻后台（像音乐软件）：音频关影幕继续播，视频关影幕停播
  留进度；卡内小播放只试听/试放，不入队，打开才入队。
- 信息栏给出同目录文件与相似文件两个出口，跳转可逐级返回出发点。

**智能集合与自动化**

- 最近 7 天、超过 100 MB、4K 级图像、动图与短片、重复文件……规则自动
  收录，也可自建分类与集合。
- 首页模块与自动生成规则并排配置：左边定规则，右边看它生成了什么。

**克制而完整的桌面体验**

- 自制标题栏与全量设计 token：弹窗、菜单、窗外浮层同一套视觉语言；
  界面比例小 100% / 中 140% / 大 175%，放大自动重排不溢出。
- 更新只检测提示，**点击确认才下载**；下载后关闭→静默安装→重启，
  无杂项突击。
- 重任务（索引、缩略图、重复扫描）全部后台运行，不占操作主线程。

## 界面一览

| ![相册流](docs/assets/readme/gallery.webp) | ![选中与信息面板](docs/assets/readme/info-panel.webp) |
| --- | --- |
| 相册流 · 时间轴浏览 | 选中与信息面板 · 元数据与相似文件 |

| ![视频影幕](docs/assets/readme/video-stage.webp) | ![音频影幕](docs/assets/readme/audio-stage.webp) |
| --- | --- |
| 视频影幕 · 播放队列同步 | 音频影幕 · 波形与封面 |

| ![列表视图](docs/assets/readme/list-view.webp) | ![智能集合](docs/assets/readme/smart-collections.webp) |
| --- | --- |
| 列表视图 · 表格与元数据编辑 | 智能集合 · 规则自动收录 |

截图为真实界面（示例库数据）。

## 平台支持

| 平台 | 状态 | 安装包 |
| --- | --- | --- |
| Windows x64 | ✅ 主力平台，实机验证 | 安装包（setup）+ 便携包 |
| Linux x64 | ✅ 已发布 | portable tar.gz + `.deb` |
| macOS | 🚧 代码已适配，无实机验证 | 暂无（需 Mac 构建机） |
| Linux arm64 | 🚧 暂无构建机 | 暂无 |

## 下载

到 [Releases](https://github.com/qzimk/Mediary/releases) 下载对应平台的包。
当前最新 **v0.3.4（构建 11）**：Linux x64 portable 与 `.deb` 已随 Release
发布；Windows 安装包与便携包以 Release 页实际资产为准，缺的平台就是还没
编出来，不拿别平台的包顶替。

## 快速开始

**日常使用**：下载安装包安装，或解压便携包后启动 Mediary。索引服务随应用
自动拉起，不需要手动开后端；首次启动添加文件夹或整盘，索引在后台跑，
扫到的内容立刻可浏览。

**从源码跑**（Flutter 桌面版）：

```bash
git clone https://github.com/qzimk/Mediary.git
cd Mediary/app
flutter pub get
flutter run -d windows   # 或 -d linux / -d macos
```

仓库内还有一键脚本：`启动 Mediary.bat`（日常入口）、
`启动 Mediary 桌面版.bat`（只起界面）、`启动 Mediary 调试.bat`（热重载调试）。
门禁与压测见 [`test/README.md`](test/README.md)。

## 仓库怎么排

| 目录 | 放什么 |
| --- | --- |
| `app/` | Flutter 桌面端（`lib/` 源码、三平台原生壳与随包依赖） |
| `service/` | 本机索引服务（纯 `dart:io`，可编译成独立可执行文件） |
| `docs/` | 全部文档；根目录只留本文件 |
| `screenshots/` | 界面截图原图（README 用图在 `docs/assets/readme/`） |
| `test/` | 门禁、压测、回归脚本（报告不入库） |

Web 版代码保留但不维护（原因与边界见
[ADR-0004](docs/adr/0004-web-legacy-retired.md)）。

## 文档

**先读 [docs/README.md](docs/README.md)** —— 文档总规，一张表说清
「哪类问题去哪份文件」，表之外的文件不作为事实依据。最常查的三个：

- 现在到哪了、下一步 → [docs/STATUS.md](docs/STATUS.md)
- 技术栈与模块职责 → [docs/项目概览.md](docs/项目概览.md)
- 某个决定为什么这么定 → [docs/adr/](docs/adr/)

## 贡献

欢迎报 bug 与提想法（Issues）。提 PR 前请先开 Issue 说明思路，避免白做；
改动请过仓库门禁（全量测试），UI 改动遵循
[docs/设计系统.md](docs/设计系统.md) 的 token 与口径。贡献的代码按本仓库
协议（PolyForm Noncommercial 1.0.0）授权，署名保留在提交记录中。

## 协议

Mediary 采用 [PolyForm Noncommercial License 1.0.0](LICENSE)（非商业协议）。

- 非商业使用、学习、研究、修改与再分发可以，但必须保留版权声明
  （`Required Notice: Copyright (c) 2026 qzimk (Mediary)`）与协议全文。
- **严禁商用盈利**：不得将本软件或其衍生作品用于任何商业目的。
- **严禁抄袭冒充**：不得冒充原作者、不得将本软件改名换皮后声称为自己的作品。
- **严禁抹除署名**：不得删除或篡改版权声明与协议文本。

协议全文见 [LICENSE](LICENSE)，官方文本见
https://polyformproject.org/licenses/noncommercial/1.0.0 。

随包第三方库（播放引擎 libmpv/FFmpeg 为 LGPL 构建、ExifTool、PDFium、
ANGLE、字体与 Dart/Flutter 依赖）各自按其协议授权，不受上述非商业
限制覆盖；声明、协议文本与对应源码获取方式见
[licenses/THIRD_PARTY_NOTICES.md](licenses/THIRD_PARTY_NOTICES.md)，
安装包内亦随附 `licenses/` 目录。`libmpv-2.dll` 为独立动态库，
可自行替换为 ABI 兼容的自编版本。

---

<div align="center">

**Mediary** · One Library. Every Format. · 本地优先，无账号，无云

</div>
