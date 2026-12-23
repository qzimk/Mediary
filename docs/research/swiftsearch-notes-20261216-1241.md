---
doc: research
status: historical
drafted: 2026-12-16
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# SwiftSearch 调研笔记：NTFS `$MFT` 快搜能否用于 Mediary 索引

> **📌 仅历史记录** — 内容反映 2026-12-16 的状态，不再维护，不得作为事实依据。

> 调研日期：2026-12-16。只读调研：没有安装、卸载或改动被测软件，没有改 `app/lib`、`test`、`.githooks`。
>
> 结论标记：**A** = 官方文档 / 二进制 / 文件元数据直接核实；**B** = 依 NTFS 规范与可读的派生源码推断；**C** = 未验证。

---

## 0. 一句话结论

本机的 SwiftSearch 是 **SourceForge 上 wfunction（Mehrdad N.）的 7.5.1 便携版**，不是 GitHub 上的同名项目。它的做法是 **管理员权限 + 直接读 NTFS `$MFT` + 纯内存索引 + 每次启动/F5 全量重建**，**没有 USN Journal 增量、没有落盘索引、没有倒排/分词**。

对 Mediary 来说，值得借鉴的是「一次顺序读 MFT 取代二十万次目录枚举 + stat」和「USN 增量」这两条；**不建议直接照搬**，因为 Mediary 的服务是普通用户权限、跨三平台、要长期常驻，而 MFT/USN 需要管理员、只支持 NTFS，且拿不到 EXIF/像素/音频标签。合理落地形态是：**保持现有扫描器兜底，另加一个可选的提权助手做 NTFS 快照，再用 USN 做增量**。

---

## 1. 先确认：是哪个 SwiftSearch

GitHub 上搜 "SwiftSearch" 会撞到一堆无关项目，先排除：

| 项目 | 是什么 | 与本工具关系 |
| --- | --- | --- |
| `finos/SwiftSearch` | SymphonyElectron 的插件，TypeScript，已归档 | 无关 |
| `atoms-studio/nuxt-swiftsearch` | Algolia InstantSearch 的 Nuxt 封装 | 无关 |
| WordPress `SwiftSearch for Typesense` | WordPress 搜索插件 | 无关 |
| App Store / captaintech 的 "Swift Search" | iOS PDF 搜索 App | 无关 |

真正的工具：

- 项目页：<https://sourceforge.net/projects/swiftsearch/>，作者 **wfunction（Mehrdad N.）**。
- 最新版本 **7.5.1（2019-07-06）**，目前是最后一个版本（A，SourceForge Files 列表）。
- 分发形态：`SwiftSearch.exe`（1.4 MB，二合一）、`SwiftSearch64.exe`（791.6 kB）、`SwiftSearch32.exe`（624.1 kB）；官方 Help 提到运行时会把对应位数的版本释放到 Temp 再启动。
- 许可：**CC BY-NC 2.0**（A，项目 Discussion 中作者确认；第三方改编仓库的 `LICENSE` 也写明同一许可）。
- 官方定位（A，项目 Summary / Help）：
  - 不做索引，因此没有「空闲时偷偷扫盘」的成本；
  - 需要管理员权限，**绕过文件系统直接读文件表**；
  - **只支持 NTFS**；
  - 结果不实时刷新，要手动选盘按 **F5** 重新读表。

**可读的实现来源**：官方没有在 GitHub 开源，但有一份注明出处的 C++ 改编版：

- <https://github.com/githubrobbi/Ultra-Fast-File-Search-legacy-cpp>
- 其 `LICENSE` 原文写明：`Original Work: SwiftSearch / Author: wfunction / License: CC BY-NC 2.0 / Adaptations: Robert Nio 2023-03-24`。

这份代码可以用来**核实机制**（下面多处引用它的结构说明），但**不能把代码搬进 Mediary**：许可是非商业，且要求署名/同许可。

---

## 2. 本机安装形态（只读核查）

| 项 | 值 |
| --- | --- |
| 可执行文件 | `%USERPROFILE%\Desktop\shortcuts exes\SwiftSearch64.exe` |
| 大小 | 791,552 字节（791.6 kB） |
| SHA-256 | `7240D73E6272EC63A155F1D024EF5B9801A6342E7DA8B7E80E076FFEA9FF63E8` |
| PE 架构 / 子系统 | x64（Machine `0x8664`）/ GUI（Subsystem 2） |
| PE 链接时间戳 | 2019-07-06 09:48:43 UTC |
| 版本资源 `FileVersion` | **空**（二进制里没有 `RT_VERSION`，无法从文件读版本号） |
| 数字签名 | **未签名**（`NotSigned`） |
| 清单 | `requestedExecutionLevel level='requireAdministrator'` |
| 快捷方式 | `%APPDATA%\Microsoft\Windows\Start Menu\Programs\SwiftSearch64.lnk` → 同一 exe，无参数 |
| 安装目录 / 卸载项 | **没有**。注册表 Uninstall 三处均无 SwiftSearch，`Program Files` 下也没有：这是便携版，放在「快捷方式 exe」收藏目录里 |
| 附带文档 / 源码 | **没有**。目录里只有这一个 exe；版本目录里的 `README.txt` 只有 78 字节的修复说明 |
| 文件时间 2025-10-14 | 很可能是下载/拷贝时间，不是构建时间，别拿来判版本 |

**版本判定（A/B，组合证据）**：官方 7.5.1 目录里的 `SwiftSearch64.exe` 也是 **791.6 kB、2019-07-06**；本机 PE 链接时间戳同日，且 7.5.1 目前是最后一个版本 → 本机就是 **7.5.1**。

**只有官方文档在线上**：Help / Known issues / 版本表都在 SourceForge 上：
- Help：<https://sourceforge.net/p/swiftsearch/wiki/Help/>
- 版本表（含 MD5）：<https://sourceforge.net/projects/swiftsearch/files/>

二进制里能直接读到的实现线索（A，`strings` 提取）：

| 字符串 | 说明 |
| --- | --- |
| `$MFT::$DATA`、`$MFT::$BITMAP` | 读 `$MFT` 的数据流（runlist）与分配位图 |
| `$STANDARD_INFORMATION`、`$FILE_NAME`、`$DATA`、`$ATTRIBUTE_LIST`、`$BITMAP`、`$REPARSE_POINT`、`$OBJECT_ID`、`$SECURITY_DESCRIPTOR` | NTFS 属性类型，出现在 "NTFS Metadata" 视图 |
| `OverlappedNtfsMftReadPayload`、`ReadOperation` | 重叠 I/O 读 MFT 的类名 |
| `CreateIoCompletionPort`、`GetQueuedCompletionStatus` | IOCP 异步读取 |
| `OMP_NUM_THREADS` | OpenMP 多线程解析 |
| `NtQueryVolumeInformationFile`、`DeviceIoControl` | 取卷/文件系统信息 |
| `\\.\` | 卷设备句柄前缀 |
| `boost::xpressive` | 正则引擎 |
| `This does not appear to be a valid NTFS volume.`、`Reading file tables...` | 非 NTFS 拒绝、读表进度 |
| `Cluster size is smaller than MFT record size; split MFT records ... not supported.` | 承认「记录跨簇」不支持 |
| `records_data`、`records_lookup` | 内存索引的两个数组名 |
| `Searching by depth`、`Sorting by depth`、`Size on Disk` | 层级/深度与「占用空间」来自 MFT 元数据 |

---

## 3. 关键机制

### 3.1 是否直接解析 `$MFT`：是（A）

读取链路（A 字符串 + B 派生源码结构）：

1. 以管理员打开卷设备：`CreateFileW(L"\\\\.\\C:", ...)`。
2. 取卷参数：`DeviceIoControl(FSCTL_GET_NTFS_VOLUME_DATA)`（派生源码 `mft_reader_init.hpp` 里就是这个 IOCTL）或 `NtQueryVolumeInformationFile`，得到 MFT 起始 LCN、簇大小、文件记录大小（通常 1024 字节）。
3. 先读 **`$MFT::$BITMAP`**：位图告诉哪些记录号已分配，避免把整块未使用空间当记录解析。
4. 读 **`$MFT::$DATA` 的 runlist**：MFT 自身是碎片化的，必须按数据运行表把 VCN 映射到 LCN，不能假设连续。
5. 用 **OVERLAPPED + IOCP** 分块并发读，OpenMP 并行做 fixup 与属性解析。
6. 每条记录做 **多扇区修正（update sequence array / fixup）**：NTFS 把每个 512 字节扇区末尾两字节换成序列号，解析前要还原并校验，否则拿到的名字/大小是坏的。
7. 解析属性，写入内存数组（见 3.6）。

已知边界（A，官方 Help）：簇小于记录大小（512B 簇）且 MFT 碎片化导致记录跨簇时**会崩**，作者建议整理 MFT；这是「按记录边界假设读取」的直接证据。

### 3.2 管理员权限怎么拿（A）

- 只靠 **manifest**：`<requestedExecutionLevel level='requireAdministrator'>`，双击即 UAC，用户同意后进程就是高完整性级别。
- 不是服务、不是驱动、没有常驻提权；每次启动都要过一次 UAC。
- 未签名（A）→ SmartScreen「未知发布者」；官方 Help 也承认杀软会误报，甚至建议直接排除整个程序目录。
- 打开卷设备读裸数据本身就要求管理员；普通权限下 `CreateFile` 会失败，程序会报「不是有效的 NTFS 卷 / 无法读取」。

### 3.3 记录结构与读取的字段（B：NTFS 规范 + 派生源码；A：属性名出现在二进制）

一条 FILE 记录（通常 1024B）：

```
偏移 0x00  "FILE" 魔数
0x04        USA（update sequence array）偏移
0x06        USA 计数（fixup）
0x10        序列号（sequence，2B）——判断记录是否被复用
0x12        硬链接数（2B）
0x14        第一个属性偏移（2B）
0x16        标志（2B）：0x01 使用中，0x02 是目录
0x20        基础记录引用（属性被拆到扩展记录时指向主记录）
0x2C        记录号（4B，XP 及以后）
...         属性链：type(4) + length(4) + resident/non-resident + 值
0xFFFFFFFF  结束标记
```

关键属性：

| 类型 | 名称 | 能拿到什么 |
| --- | --- | --- |
| `0x10` | `$STANDARD_INFORMATION` | 创建 / 修改 / MFT 变更 / 访问四个时间（FILETIME，UTC）、文件属性位 |
| `0x30` | `$FILE_NAME` | **父目录文件引用号**、文件名、命名空间（Win32 / DOS / POSIX）、分配大小与真实大小、另一组时间戳；一个文件可有**多条**（硬链接） |
| `0x80` | `$DATA` | 未命名流的大小（real / allocated）、是否常驻、runlist；命名流即 ADS |
| `0x20` | `$ATTRIBUTE_LIST` | 属性被拆到扩展记录时，按它去别的记录号继续找 |
| `0xB0` | `$BITMAP` | 目录/`$MFT` 的分配位图 |
| `0xC0` | `$REPARSE_POINT` | 符号链接、junction、OneDrive 占位等 |
| `0x40` / `0x50` | `$OBJECT_ID` / `$SECURITY_DESCRIPTOR` | 对象 ID、安全描述符（工具只展示，不参与搜索） |

SwiftSearch 的搜索/展示用到的就是 **名字 + 父引用 + 大小 + 时间 + 属性位**；`$EA`、`::$REPARSE_POINT` 这类是 Ctrl+Enter 的「NTFS Metadata」附加视图，不影响主结果。

### 3.4 如何从 MFT 记录还原完整路径（B）

1. 扫描时建立 `recordNumber → 记录` 的查找表（二进制里的 `records_lookup`），同时把每个 `$FILE_NAME` 的 **父引用号（parent FRN）** 和名字存下来。
2. 从根目录记录 **5** 开始向下拼；对任意记录，`path = path(parent) + "\" + name`。
3. 父引用是 **48 位记录号 + 16 位序列号**：序列号要用来判断「这个父记录是不是已经被复用了」，不匹配就说明路径失效。
4. 一个文件有多条 `$FILE_NAME`（硬链接 / 8.3 短名）→ **一个文件对多条路径**，要挑 Win32 命名空间的名字，否则会混进 `PROGRA~1` 这种短名。
5. 目录深度用于「按层级搜索/排序」（`Searching by depth`、`Sorting by depth`）。
6. 父记录已释放、序号不匹配、或不在位图里的记录 → 路径拼不出来，跳过（这也是它不做实时刷新的原因之一：缓存里的父子关系会过期）。

MFT 里没有盘符概念，只有卷内路径；盘符是外层按卷句柄补上的，最终显示为 `C:\...`。

### 3.5 增量更新是否用 USN Journal：**没有**（A）

三条独立证据：

1. 官方 Help 明确写：**结果不实时刷新**，要手动选盘按 **F5** 刷新缓存（「This can impact search performance, so it is not done automatically」）。
2. 二进制里 **没有任何 `Usn` / `UsnJrnl` 字符串**，也没有 `FSCTL_READ_USN_JOURNAL` 的迹象；只有读 `$MFT` 的痕迹。
3. SwiftSearch 派生源码里搜 `USN`：**0 处引用**。

所以它的「增量」其实是：**启动读一遍、F5 再读一遍，全量重建内存缓存，不落盘**。代价是每次刷新要顺序读完整卷 MFT（官方称通常 ~10 秒内出结果；2013 年 gHacks 实测搜索阶段 128GB SSD 近乎即时、2TB 机械盘 1–2 秒）；收益是不用维护任何索引文件、不怕索引损坏。

### 3.6 内存里怎么组织索引（A 字符串 + B 派生源码）

- `records_data`：按记录号平铺的记录数组（预分配，避免解析时反复扩容）。
- `records_lookup`：记录号 → 记录/偏移的查找表，供父引用还原路径。
- Link 信息：每条 `$FILE_NAME` 的名字、父引用、命名空间（支持硬链接多路径）。
- Stream 信息：`$DATA` 流（含 ADS），用于「占用空间 / Size on Disk」。
- 目录层级与深度：用于按深度搜索/排序、汇总目录大小。
- 解析分两阶段：**preload**（并发 fixup + 预分配）→ **load**（顺序解析属性、建父子关系、后处理目录大小）。
- 只存元数据，不存文件内容；全卷一两百万条记录大致是几百 MB 量级（C，取决于卷）。

### 3.7 搜索时怎么匹配（A）

- 输入的是对 **文件名或完整路径** 的模式，不是分词检索。
- 默认 **glob**：`*`、`?` 不跨反斜杠，`**` 可跨目录；正则要加前缀 `>`（`boost::xpressive`）。
- 编译一次模式，随后**全量扫描内存里的记录**做匹配（多线程），没有倒排索引、没有 n-gram、没有分词。
- 多词 AND/OR 靠正则前瞻实现（官方 Help 给了示例）。
- 支持按深度逐层搜索（Shift+Enter）；大小写行为没有逐项验证（C）。
- 还留了一个 `Fast Path Search (EXPERIMENTAL! might produce WRONG results!)` 的快速路径开关（A 字符串），推测是跳过部分路径还原换速度（C）。

---

## 4. Mediary 现在的索引是什么样的（对照基线）

来自 `service/bin/mediary_service.dart` 与本机运行数据：

| 维度 | 现状 |
| --- | --- |
| 扫描 | 从每个根目录做迭代 DFS，`Directory.list` 异步列目录，逐文件 `stat`（[mediary_service.dart:1012](file:///%USERPROFILE%/Desktop/Mediary/service/bin/mediary_service.dart#L1012)） |
| 过滤 | 扩展名白名单 `_mediaExts`（图片/视频/音频/文档/网页/设计稿/3D），跳过系统与缓存目录（同上 :738、:797） |
| 增量 | 路径 + size + mtime 都没变就沿用缓存条目，不重读（:1072） |
| 上限 | 约 20 万条（`kMaxEntries`，:37） |
| 探针 | EXIF（前 96KB）、像素尺寸/dHash/平均色/明度、音频标签与响度 |
| 内存 | `Map<String, Entry>` 按规范化路径索引；`sortedByModified` 有排序缓存（:659） |
| 落盘 | `service/.cache/index.json.gz`，tag + `kIndexVersion`（当前 8），原子 rename（:1145–1192） |
| 启动 | 缓存 24 小时内直接跳过扫描，`POST /api/rescan` 强制重扫（:1797） |
| 接口 | `127.0.0.1:8790–8799`：`/api/health`、`/api/index`、`/api/scan`、`/api/rescan`、`/api/dups`、`/api/perms`、`/api/file`、`/api/patch`、`/api/cover`（:1386） |
| 权限 | 由 `run_service.ps1` 用普通用户 `Start-Process` 拉起，**非提权** |
| 搜索 | `IndexQuery`：自由词 `contains(name/path/title/artist/album)` + 像素/EXIF/音频谓词（[query.dart](file:///%USERPROFILE%/Desktop/Mediary/service/lib/query.dart)） |

本机实测（A，`service/.cache/service.log` 与缓存头）：

- 根目录 `C:/`、`E:/`；索引 **202,706 条**（已顶到 20 万上限）；`index.json.gz` **6.1 MB**；服务工作集约 **265 MB**。
- 暖增量（命中缓存、几乎不重探）：**76–214 秒**；有一次异常 2976 秒（大量条目需要重探）。
- 启动时缓存 24h 内直接跳过扫描。

也就是说：**现在的主要成本就是「走目录 + 逐文件 stat」**，不是探针本身（多数轮次 reused ≈ 99%）。这正是 MFT 能省掉的部分。

---

## 5. 可迁移性判断

### 5.1 值得借鉴的收益

1. **一次顺序读 MFT，替代二十万次目录枚举 + stat**：暖增量从分钟级压到秒级（量级判断，需本机实测）。
2. **元数据更全**：文件引用号（FRN）、父 FRN、创建时间、属性位、ADS、硬链接数、reparse 标记；可给条目加**稳定 ID**（卷序列号 + FRN），比路径更适合做收藏/去重/变更跟踪。
3. **绕开目录权限**：管理员读裸卷，不受普通目录 ACL 限制（但这既是大收益也是大风险）。
4. **USN 增量**：首次快照后只处理变更记录，避免每次全盘走目录；配合「缓存 24h 跳过」可以改成「每次都便宜地校准」。
5. **识别云占位文件**：`FILE_ATTRIBUTE_OFFLINE` / `RECALL_ON_DATA_ACCESS` 能在**不触发下载**的前提下判断 OneDrive 占位，现有探针会直接打开图片（有触发水合的风险）。

### 5.2 代价与硬约束

| 约束 | 影响 |
| --- | --- |
| **必须管理员** | 服务现在由启动器以普通用户拉起；不能为了索引每次弹 UAC。要么单独提权助手 + 安装时注册计划任务，要么放弃 |
| **仅 NTFS** | exFAT/FAT32/ReFS/网络盘/未挂载/BitLocker 锁定都要降级回枚举 |
| **拿不到内容元数据** | MFT 没有 EXIF、拍摄时间、相机、像素尺寸、dHash、平均色、音频标签 → 探针仍要读文件；MFT 只省「walk + stat」 |
| **一致性** | 热读 MFT 无卷快照：记录可能在读的过程中被复用，父引用可能失效，路径可能拼错。必须容忍孤儿并做校验 |
| **实现风险** | fixup、属性链、`$ATTRIBUTE_LIST` 扩展记录、runlist、稀疏/压缩、记录跨簇、512B 簇 bug，全都要自己处理；写错不是慢，是**索引错** |
| **许可** | SwiftSearch 及派生代码是 CC BY-NC 2.0，不能复制进 Mediary；只能按公开 NTFS 结构 clean-room 实现 |
| **分发成本** | 未签名 exe → SmartScreen；杀软对「读裸卷」的程序高度敏感（SwiftSearch 官方文档自己都在讲误报） |
| **跨平台断裂** | macOS/Linux 没有 NTFS `$MFT`（默认），这套只能做 Windows 分支，三平台代码开始分叉 |

### 5.3 推荐落地路径（分阶段，每一步都能回退）

#### Phase 0：不动 MFT，先把「增量」做便宜（低风险，建议先做）

- Windows 上增加 `ReadDirectoryChangesW` 目录监视（普通权限即可），把「新增/改名/删除」事件接到现有 `reprobe` / `remove`；仍保留 24h 与手动全量兜底，缓冲区溢出/事件丢失时也回退全量。
- 缓存条目增加 `vol`（卷序列号）与 `rel`（卷内相对路径）——现在没有稳定键，换盘符/挂载点就全变；这一步不需要 MFT。
- 注意：只改 `service/`，不动 `app/lib`、`test`、`.githooks`；`kIndexVersion` 递增。

#### Phase 1：可选「NTFS 快速索引」，独立提权助手（收益最大的一步）

- 新增一个**最小权限面**的助手进程（`requireAdministrator` manifest）：
  - 入参：卷符（如 `C:`）；
  - 出参：stdout/命名管道上的 **NDJSON**，一行一条记录，最后一行汇总；
  - 不做网络、不开端口、不写文件，只读卷 + 输出。
- 实现形态二选一：C++/Rust 小助手；或用 `mt.exe` 给一个 Dart AOT 编译的 exe 嵌入 manifest（Dart 本身不生成 manifest）。助手生命周期越短越好，跑完即退。
- 助手可由「安装时创建的计划任务（最高权限、按需启动）」拉起，避免每次弹 UAC；失败/用户拒绝 → 主服务自动回退现有扫描，不阻塞启动。
- 主服务保持非提权、保持 `127.0.0.1` 边界；收到记录后：
  1. 只保留白名单扩展名 + 不在 `_skipDirNames` 的路径；
  2. 目录记录单独留一份轻量映射（拼路径要用父链，但不必为每个目录建 `Entry`）；
  3. 文件记录映射成现有 `Entry`，`shotMs/camera/width/height/dhash/rgb/luma/audio` 仍走现有探针；
  4. 缓存格式升级（`kIndexVersion` +1），并标注每条来源：`enum` / `mft` / `usn`，便于回退与排查。

NDJSON 草案：

```json
{"type":"meta","v":1,"root":"C:/","volume":"C:","serial":"0x1A2B3C4D","fs":"NTFS","recordSize":1024,"clusterSize":4096}
{"type":"dir","frs":42,"seq":3,"parent":5,"name":"Users","mtime":1793010160574}
{"type":"file","frs":12345,"seq":3,"parent":42,"name":"IMG_0001.JPG","size":3456789,"alloc":3465216,"mtime":1793010160574,"ctime":1793000000000,"flags":32,"ads":0,"links":1}
{"type":"end","count":1234567,"bitmapSkipped":98765}
```

（`mtime` 统一成「Unix 毫秒」，助手内部把 FILETIME 的 100ns UTC 转好，主服务不再处理时区。）

#### Phase 2：USN Journal 增量

- 全量快照前先 `FSCTL_QUERY_USN_JOURNAL` 取 `UsnJournalID` + `NextUsn`，**先记 USN 再读 MFT**；读完后再从那个 USN 回放，避免快照期间的变更漏掉（变更回放是幂等的）。
- 启动/定时用 `FSCTL_READ_USN_JOURNAL` 拉增量，按 reason 分支：

| Reason | 处理 |
| --- | --- |
| `FILE_CREATE` | 新增；命中白名单才 stat + 探针 |
| `FILE_DELETE` | 删除；路径可能已拼不出，按 FRN 留「墓碑」再清理 |
| `RENAME_OLD_NAME` / `RENAME_NEW_NAME` | 改名；同时更新父 FRN 与路径缓存 |
| `DATA_OVERWRITE` / `DATA_EXTEND` / `DATA_TRUNCATION` | 内容变了；重探 |
| `BASIC_INFO_CHANGE` | 时间/属性变了；更新元数据 |
| `HARD_LINK_CHANGE` | 链接数变了；增删对应路径 |
| `CLOSE` | 可作为「这一批结束」的合并点，避免同一文件处理多次 |

- 下列情况必须**全量重扫**：`UsnJournalID` 变了、`LowestValidUsn` 超过我们的起点（日志被截断/回绕）、日志被删除/禁用、卷被格式化。
- USN 记录**只有 FRN / 父 FRN / 名字 / 属性位 / reason / 时间**，没有大小与 mtime → 对变更项仍要 `stat`，必要时重跑探针。
- 助手同样需要管理员；U 盘/移动盘插入时卷序列号会变，要按「新卷」做全量。

#### Phase 3（不建议）：完全替换扫描器 / 自建二进制索引

只有当 Phase 1+2 在本机实测仍不达标时才考虑；届时更要权衡维护成本（NTFS 解析器 + 二进制索引格式 + 迁移逻辑）。

### 5.4 异常盘 / 非 NTFS 降级矩阵

| 卷类型 | 能否读 `$MFT` | 策略 |
| --- | --- | --- |
| 本地固定 NTFS | 可以（需管理员） | MFT 快照 + USN 增量 |
| NTFS 移动硬盘 / U 盘 | 可以，但卷会热插拔 | 插入时按卷序列号全量；USN ID 失效就重来 |
| exFAT / FAT32 | **不能**（无 `$MFT`） | 现有枚举 |
| ReFS | **不能**（元数据模型不同） | 现有枚举 |
| 网络盘 / UNC / 映射盘 | **不能**（无本地卷句柄） | 现有枚举；必要时限时、限目录，避免卡死 |
| 未挂载 / 离线 / 无介质 | 无卷 | 跳过（沿用 `_safeIsDir` 的容错） |
| BitLocker 已锁定 | 卷不可读 | 判为 `locked`，不启动 MFT；枚举也会失败 |
| 存储空间 / 动态磁盘 / 已挂载 VHDX | 底层仍是 NTFS | 可用 |
| 只读卷 | 可读 MFT | 可用；USN 可能被禁用 → 只做全量 |
| 压缩 / EFS 加密文件 | 元数据可读 | 元数据用 MFT，内容读取失败沿用现有异常处理 |
| OneDrive 等占位文件 | 元数据可读 | 用 `OFFLINE` / `RECALL_ON_DATA_ACCESS` 标记，跳过会触发下载的探针 |

### 5.5 与现有索引服务共存

- **职责不变**：MFT 只替换「发现文件 + 拿基础元数据」，`Entry` 的像素/EXIF/音频字段仍由现有探针填。
- **主服务不提权**：提权只发生在短命助手进程里；常驻 HTTP 服务维持普通用户 + `127.0.0.1` 边界，避免把「只服务索引内路径」的安全模型换成高完整性进程。
- **缓存仍以 path 为键**：拼不出路径的记录直接丢弃；改名/删除要显式清理旧键，否则会出现「索引里有、磁盘上没有」。
- **上限策略**：MFT 全卷可能上百万条，必须**先按扩展名 + 跳过目录过滤**再入索引，否则 20 万条上限会被系统文件占满；目录映射只保留路径拼装所需的父链，不为目录建完整 `Entry`。
- **状态机复用**：`ScanState`（`scanning/files/dirs/skippedDirs/current`）继续用，MFT 阶段也能报进度；接口契约 `/api/health`、`/api/index` 不变。
- **失败必须整体回退**：助手超时/被拒/解析异常 → 本轮直接走现有枚举，绝不能出现「索引少一半」。
- **版本迁移**：`kIndexVersion` 提升，旧缓存自动作废（现有机制已支持）；来源字段（`enum/mft/usn`）只用于诊断，不参与查询。

### 5.6 字段对照：MFT 能补什么、补不了什么

| Mediary 字段（`Entry`） | 现来源 | MFT 能否提供 | 备注 |
| --- | --- | --- | --- |
| `path` / `name` / `dir` | 目录遍历 | **能**（父链 + `$FILE_NAME`） | 硬链接会有多路径；要挑 Win32 命名空间 |
| `size` | `stat` | **能**（`$DATA` real size） | 目录为 0；「占用空间」用 allocated |
| `modifiedMs` | `stat` | **能**（`$STANDARD_INFORMATION` LastWriteTime） | FILETIME 是 UTC 100ns，要转本地毫秒 |
| `shotMs` / `camera` | 读 EXIF | **不能** | 仍需打开文件头 |
| `width` / `height` | 解码 | **不能** | 仍需解码 |
| `dhash` / `dhash2` | 解码 | **不能** | 影响 `dup` 查询 |
| `rgb` / `luma` | 解码 | **不能** | 影响 `暖/冷/亮/暗` 查询 |
| `durationMs` / 标签 | 音频探针 | **不能** | 仍需探针 |
| ——（新增） | —— | **能**：FRN、父 FRN、创建时间、属性位、ADS、硬链接数、reparse 标记、卷序列号 | 建议加进缓存，作为稳定 ID 与云占位判断 |

时间注意：现有代码里 `modifiedMs` 是本地毫秒；MFT 里四个时间都是 UTC FILETIME，换算点要统一在助手里做，避免主服务出现两套时间语义。

---

## 6. 风险与前置条件清单

**权限与分发**
- [ ] 是否需要每次 UAC？能否用「安装时创建的计划任务（最高权限）」规避？
- [ ] 助手是否需要代码签名（SmartScreen / 企业环境）？
- [ ] 杀软对「读裸卷」的误报怎么处理（白名单？只读、不开网络、可审计）？

**正确性**
- [ ] fixup 校验、`$ATTRIBUTE_LIST` 扩展记录、稀疏/压缩、记录跨簇、512B 簇（SwiftSearch 已知会崩）
- [ ] 硬链接（多 `$FILE_NAME`）、ADS、长路径（>260）、Unicode/emoji、8.3 短名
- [ ] 记录复用与孤儿（父 FRN 序号不匹配）、快照期间目录被改
- [ ] 盘符/挂载点变化、卷序列号复用

**性能与容量**
- [ ] 全卷 MFT 读取时间与内存峰值（大卷可能几百 MB）
- [ ] 与图片/音频探针并发时的 CPU/IO 争抢（现有已是 6 workers）
- [ ] 20 万条上限下的过滤顺序（先扩展名/目录过滤，再拼路径）
- [ ] 首屏不等扫描：继续先读缓存，MFT/USN 在后台校准

**数据与回退**
- [ ] 缓存版本升级与旧缓存作废
- [ ] 每条记录标注来源（enum/mft/usn），便于定位「少了一半」
- [ ] 助手失败/超时/被拒 → 自动整轮回退
- [ ] 删除/改名必须显式清理旧键

**测试矩阵**
- [ ] 管理员 / 非管理员；NTFS / exFAT U 盘 / 网络盘 / 只读卷 / BitLocker
- [ ] 扫描中拔盘、盘符重排、OneDrive 占位、超大目录、零字节文件
- [ ] 与现有 `test/` 压力脚本兼容（不改测试，只保证接口行为不变）

**许可**
- [ ] 不复制 SwiftSearch / 派生仓库代码；只按 Microsoft NTFS 文档与公开结构 clean-room 实现

---

## 7. 建议先做的最小验证（不做产品化）

1. 用本机 SwiftSearch 对 `C:` 搜 `*.jpg`：记录「Reading file tables...」到出结果的耗时、任务管理器里的内存峰值——作为 MFT 方案的**上限参考**。
2. 写一次性 Dart FFI 脚本（放临时目录，不进 `service/`）：
   - 非提权、以读方式打开 `\\.\C:` → 预期 `ERROR_ACCESS_DENIED`；
   - 提权后 `FSCTL_GET_NTFS_VOLUME_DATA` → 拿到 MFT 起始 LCN / 记录大小 / 簇大小。
3. 抽样 20 个 MFT 路径与 `Directory.list` 对照：硬链接、ADS、长路径、OneDrive 占位各挑一个。
4. `fsutil usn queryjournal C:` 看日志是否存在、大小、`Journal ID`、`Next USN`；再 `fsutil usn readjournal C:` 看变更记录长什么样。

这四步做完，再决定是否进入 Phase 1；任何一步不符合预期（例如拒绝 UAC、USN 被禁用、卷太大），Phase 0 的方案已经能独立成立。

---

## 8. 参考

- SwiftSearch 项目页：<https://sourceforge.net/projects/swiftsearch/>
- SwiftSearch Help（F5 刷新、跨簇 bug、正则/glob）：<https://sourceforge.net/p/swiftsearch/wiki/Help/>
- SwiftSearch 版本与文件列表（7.5.1 文件大小/日期）：<https://sourceforge.net/projects/swiftsearch/files/>
- 派生源码（LICENSE 注明 SwiftSearch / CC BY-NC 2.0）：<https://github.com/githubrobbi/Ultra-Fast-File-Search-legacy-cpp>
- 派生源码 MFT 读取与索引结构说明：`src/io/mft_reader.hpp`、`src/io/mft_reader_init.hpp`、`src/index/ntfs_index.hpp`、`src/index/ntfs_index_load.hpp`
- Microsoft：NTFS 与 `$MFT` / 文件记录 / `$FILE_NAME` 父引用：<https://learn.microsoft.com/en-us/windows/win32/fileio/master-file-table>
- Microsoft：USN Journal 与 `FSCTL_READ_USN_JOURNAL`：<https://learn.microsoft.com/en-us/windows/win32/fileio/change-journal-records>
- Microsoft：`FILE_ATTRIBUTE_OFFLINE` / 云文件占位属性：<https://learn.microsoft.com/en-us/windows/win32/fileio/file-attribute-constants>
- gHacks 2013 实测（SSD 即时 / 2TB 机械 1–2 秒）：<https://www.ghacks.net/2013/09/05/swiftsearch-one-fastest-non-indexing-search-programs-windows/>
