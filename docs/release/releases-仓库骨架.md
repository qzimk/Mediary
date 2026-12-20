# `Mediary-releases` 仓库骨架（设计稿，未创建）

> 方案 B：源码仓 `qzimk/Mediary` 保持 private，另建 public 仓库 `qzimk/Mediary-releases` 专门放下载页、release notes、校验和与二进制。
> 本文只描述结构与流程，**没有创建仓库、没有 push**。等用户回 A/B/C 的字母。

## 1. 为什么单独开一个 public 仓库

| 需求 | 只在主仓做 | 单开 releases 仓 |
| --- | --- | --- |
| Pages 免费可用 | private 仓需要 GitHub Pro | public 仓 Free 即可 |
| 匿名用户能下载二进制 | 私有仓 Release 资产必须登录且有读权限 | 公开仓直接下 |
| 源码与历史不外泄 | 转 public 会暴露全部历史提交 | 源码仓维持 private |
| 发版记录可追溯 | 与源码提交混在一起 | 一个仓就是一份发布台账 |

代价：多一个仓要同步版本；用下面的"单一对齐点 + 步骤清单"把这个代价压到最小。

## 2. 目录结构

```
Mediary-releases/
├── README.md                  # 最新版本、平台表、下载入口、许可声明
├── LICENSE                    # 与本项目最终许可一致（没有它 = 默认保留所有权利）
├── docs/                      # GitHub Pages 发布目录
│   ├── index.html             # 下载页（由主仓 docs/site/index.html 同步）
│   └── .nojekyll              # 让 Pages 原样发布，不走 Jekyll
├── release-notes/
│   └── 0.1.0-alpha.1.md       # 每次发版一个，文件名 = 语义版本
├── checksums/
│   └── 0.1.0-alpha.1.sha256   # 与 Release 资产里的 SHA256SUMS.txt 同一份内容
└── assets/                    # 可选：截图/图标，供 README 与下载页引用
```

二进制**不入库**（不进 git），只作为 GitHub Release 的资产上传——仓库存代码与文案，Release 存产物。

## 3. Pages 配置

| 项 | 取值 |
| --- | --- |
| Source | Deploy from a branch |
| Branch | `main` |
| Folder | **`/docs`** |
| 站点地址 | `https://qzimk.github.io/Mediary-releases/` |
| 自定义域名 | 暂不需要；以后加 CNAME 时把 `docs/CNAME` 一起提交 |

为什么用 `docs/` 而不是 `site/`：GitHub Pages 的发布目录只允许 **`/`（根）** 或 **`/docs`** 两种。目录叫 `site/` 时只能把源设成根，页面 URL 会变成 `/site/`，且仓库根的其他文件也会被当静态资源发布。叫 `docs/` 可以拿到根路径，URL 干净、范围可控。

主仓的页面在 `docs/site/index.html`，同步到发版仓时落成 `docs/index.html`（内容不变，`RELEASE` 常量仍是唯一数据源）。

## 4. 每次发版往这里传什么

| 位置 | 内容 | 是否入库 |
| --- | --- | --- |
| Release 资产 | `Mediary-<ver>-win-x64.zip`、`Mediary-<ver>-linux-x64.tar.gz`、`Mediary-<ver>-macos-arm64.zip`、`SHA256SUMS.txt` | 否（Release 资产） |
| `release-notes/<ver>.md` | 该版本发布说明（从主仓 `docs/release/` 同步） | 是 |
| `checksums/<ver>.sha256` | 三行 `hash  filename`，与 `SHA256SUMS.txt` 完全一致 | 是 |
| `docs/index.html` | `RELEASE` 常量更新：version / build / tag / date / channel / 各平台文件与 sha256 | 是 |
| `README.md` | 顶部"最新版本"表与下载链接更新 | 是 |
| git tag | `v<ver>`（与 Release 绑定） | 是 |

## 5. 版本号在哪一处对齐

三段链条，只有两个"真源"：

```
主仓 app/pubspec.yaml 的 version:      ← 构建真源（exe/CFBundle 的版本都从这来）
        ↓ 必须逐字相同
发版仓 docs/index.html 的 RELEASE      ← 页面唯一真源（版本/产物名/校验和都在这个常量里）
        ↓ 必须逐字相同
git tag v<语义版本> + Release 标题     ← 台账真源（release-notes 文件名也用它）
```

校验只需一条命令（发版前跑）：

```powershell
$pub = (Select-String -Path app\pubspec.yaml -Pattern '^version:\s*(.+)$').Matches.Groups[1].Value.Trim()
$page = (Select-String -Path docs\index.html -Pattern 'version:\s*"([^"]+)"').Matches.Groups[1].Value
if ($pub.Split('+')[0] -ne $page) { Write-Error "版本不一致：pubspec=$pub page=$page" } else { "OK $pub" }
```

## 6. 发版时执行哪几步（编号清单）

1. **门禁绿**：主仓门禁线跑完，记下提交短号（后面 Release 正文要引用）。
2. **改版本三处**：`app/pubspec.yaml`、`app/lib/src/version.dart`、主仓 `docs/site/index.html` 的 `RELEASE`（按《版本补丁清单》逐条替换）。
3. **出产物**：本机 `flutter build windows --release` + `dart compile exe`（Linux/macOS 走 CI 的 `build-release` workflow，手动触发）。
4. **算校验和**：对三个产物算 SHA-256，写成 `SHA256SUMS.txt`（`hash  filename`，两空格）。
5. **同步发版仓**：把 `release-notes/<ver>.md`、`checksums/<ver>.sha256`、`docs/index.html`（整份替换）、`README.md` 最新版本表提交到 `Mediary-releases`（分支 `main`）。
6. **打 tag**：在发版仓 `git tag v<ver>` 并 push（tag 指向第 5 步的提交）。
7. **建 Release**：`gh release create v<ver> --repo qzimk/Mediary-releases --title "<ver> 内测" --notes-file release-notes/<ver>.md <三个产物> SHA256SUMS.txt`。
8. **验站**：等 Pages 构建完（Actions 里 `pages build and deployment`），打开 `https://qzimk.github.io/Mediary-releases/` 核对版本号、三张卡片、校验和；点一次 Windows 下载确认 200。
9. **留痕**：主仓也打同名 tag `v<ver>`（可选，仅用于把源码与产物对上），并在主仓 `docs/release/` 保留同一份 notes。

## 7. 兜底：如果最后选 C（主仓保持 private、站点用 Trae 部署）

- **二进制放哪**：私有仓的 Release 资产匿名用户下不了（GitHub 官方：只有具备读权限的人才能查看/下载），所以不能当公开下载源。改用对象存储/网盘的直链（阿里云 OSS、Cloudflare R2、OneDrive 分享链接均可），把直链填进页面卡片的 `url` 字段。
- **Pages 怎么办**：不用 Pages，直接用 Trae 部署这份静态页；数据仍集中在 `RELEASE` 常量，改版本只改一处。
- **代价**：产物没有 GitHub 的版本台账与下载计数，靠 `checksums/<ver>.sha256` 和网盘目录自己维护；换网盘时链接会变，需要回页面改 `url`。

C 方案下 `Mediary-releases` 仓库与 Pages 都不需要，本文 §2–§6 只保留"校验和 + release notes 目录"两条即可。

## 8. 当前状态

- [x] 骨架设计（本文）
- [ ] 用户确认 A/B/C
- [ ] 创建 `qzimk/Mediary-releases`（public）+ 首次提交骨架
- [ ] 开启 Pages（`main` + `/docs`）
- [ ] 首次发版按 §6 执行
