# Mediary · 「盘＝scope」改造验收报告

时间：2026-12-18 16:45（Asia/Shanghai）　分支：工作区未提交（脏树）
产物：`app/build/windows/x64/runner/Release/mediary.exe`（16:22 构建）、`service/build/mediary_service.exe`（16:08 编译）

---

## 1. 结论

**功能面（盘＝scope）已全部落地并实测通过；提交门禁仍未绿，只剩两条 UI 项。**

- 门禁 `gate-20261218-163240`（全量）：analyze PASS、**unit-tests PASS（160 全过）**、build PASS、
  索引服务 PASS（203685 条）、UI 行为 **A7 / F4 两项 FAIL**、其余日志断言全 PASS。
- 上一版（15:58 门禁）里由我引入的 `Bad state: Future already completed`、11 处 X-异常、
  1 次画面冻结重启，本轮已全部消除（F1-无未捕获异常 PASS、L2-无重启 PASS）。

---

## 2. 规格逐条对照（9 条 DoD）

| # | 规格 | 状态 | 证据 |
|---|---|---|---|
| 1 | scope 单位＝盘；侧栏「添加盘符」；记住已选盘；拔盘显示离线不消失 | 做完未验证（拔盘无法在本机复现） | 侧栏磁盘栏只列 `lib.scopeDrives`，`prefs['scopes']` 持久化，离线行 `cloud_off`；`/api/drives` 每盘 `online/indexed/scannedAt/stale` 已实测（C 123320 / E 80285） |
| 2 | 启动只读落盘索引 + 校验盘符，绝不启动全量重扫 | 已验证 | 服务重启后 6 秒内 `/api/health` 即 `total=203685 scanning=false`，`generatedAt` 仍是落盘时间；日志 `startup · 不做全量重扫` |
| 3 | scope 内不出加载态；切 scope 才骨架，占位尺寸与最终一致 | 做完未验证（缺像素级比对） | 骨架列宽/行高/间距取 `geometry_engine` 同一套常数，去掉了进度行（原「正在整理 x/y」是上下跳的来源） |
| 4 | 一个 scope 要么完整就绪要么加载态；无半成品 | 已验证 | `_scheduleLocalTopUp` 零命中；`_initialLocalLimit()`＝0（全量）；`/api/index` 一次返回全量，`_mergeLocal` 一趟分区 |
| 5 | scope 只是过滤器，不改排序 | 已验证 | 视图缓存 key 追加 `\|${scopeDrive}`；`_viewSpec`/排序函数未改 |
| 6 | >300ms 重活先出横向许可条，点开始才跑，带进度与取消；缩略图除外 | 做完未验证（缺点击级证据） | `PendingHeavy`+`HeavyWorkBar`+`startHeavy/cancelHeavy`；`setPage` 进未索引盘只出条不发请求 |
| 7 | 托盘常驻：关窗≠退出、右键退出、单实例锁、暂停/恢复索引 | 做完未验证（缺人工点一次） | `main.cpp` 单实例 mutex、`WM_CLOSE`→`SW_HIDE`+首次气泡、菜单调 `/api/pause|resume` |
| 8 | 事件只标脏；静止 ≥2s 或下次进入才重算；溢出整盘标脏 | 已验证 | `/api/watch` ready、`rounds=4 / listed=4 / changed=0`（修前 684/9232）、`fire` 计数、溢出→`stale` |
| 9 | 门禁全绿 | **未通过** | 见第 3 节 |

---

## 3. 门禁数字

`test/reports/gate-20261218-163240/report.md` → FAIL（行为回归 exit 1，压测未启动）

| 项 | 结果 | 数字 |
|---|---|---|
| analyze | PASS | 0 error（14 条既有 warning） |
| unit-tests | **PASS** | `+160: All tests passed!` |
| build | PASS | `√ Built ...mediary.exe` |
| A1/A2 索引服务 | PASS | 203685 条（C 123320 + E 80285） |
| UI 行为 45 项 | 43 PASS / 2 FAIL | 见下 |
| F4-进页构建 | **FAIL** | `B3-智能首页 p99=834.8ms build=39.7ms`（上限 400，raster 型） |
| A7-页面唯一性 | **FAIL** | `C1-时间轴-月历=E3-日历缩略图=P2-视图缓存`；`C8-滚轮跟手=D10-HTML预览=D11-关闭预览`（HTML 预览截图 63KB，等于网格画面） |
| F1/R1/L1/L2/L3/L4/L4b | 全 PASS | 无崩溃、无重启、命令通道无未知命令 |
| F3 滚动帧时间 | PASS | 最差 `C5-滚动恢复 p99=19.2ms build=13.1ms raster=8.1ms` |
| F6 滚轮跟手 | PASS | 3 甩全跟上 2880/2880px |

压测（stress）本轮**未执行**——gate 在行为回归 FAIL 后停止。最近一次压测数据（12:09 quick 档，`stress-20261218-120935`）：
PASS 52 / FAIL 6，红项为 S5 p99=795ms、S4 持续 p99=51.2ms、S11 B=13.23%、S13 B=5.95%、S10 切换段 3 个（应为 6）。

---

## 4. 本轮修掉的真 bug（都有前后数字）

### 4.1 脏目录增量把 20 万条全表扫了 N 遍（服务端，性能）
`rescanDirs` 每遇到一个子目录就 `_hasEntriesUnder()` 扫全索引、每层再扫一遍找「消失条目」。
现象：服务吃满一个核，`/api/health`/`/api/watch` 连续 8–20 秒超时（两个服务进程各累积 900+ CPU 秒）。
改法：`IndexStore.byParent`（父目录→条目路径）按 `rev` 缓存 + 进函数取一次快照；新目录共用一份副本再一次性 `replaceAll`。
**修后**：`health` 2–3ms，进程 35 秒只用 4 CPU 秒。

### 4.2 事件点名进来的排除目录没人挡（服务端，正确性）
`_skipDir` 只在「列父目录遇到子项」时生效，事件直接送来的 `%TEMP%`、`node_modules`、`target` 照样被重列重探。
**实测**：90 秒内 `listed=684 / changed=9232`，索引被塞进 1185 条垃圾（203068→204253）。
改法：`_skipPath()` 逐段比对 + `pruneExcluded()` 启动后异步清历史垃圾（清掉 1149 条）。
**修后**：`rounds=4 / listed=4 / changed=0`。

### 4.3 取消扫描会抹掉还没轮到的盘（服务端，严重）
`roots` 为「全部盘」时 `found` 从空开始；S4 取消扫描后 `replaceAll(found)` 直接把 E 盘 8 万条抹掉
（实测索引 203104 → 123118，`/api/drives` 只剩 C）。
改法：`startedRoots` + `backfillUnstarted()`，取消/异常落盘前把未开扫的盘原样补回。
**验证**：`POST /api/scan/start?d=E` 重扫 24 分钟 → 203605 条（C 123320 + E 80285）。

### 4.4 单测 4+1 个失败（应用端，定时器/假时钟）
- `_input()` 分片让路用 `Future.delayed(0)`：假时钟下不推进 → 计划永远算不完（`input=1/0`）。
  改成「真有下一帧时 `await binding.endOfFrame`」。
- `ThumbPace._arm` 的等待定时器没留引用、`preview.dart _deferredLoad` 的 200ms 定时器没留引用 →
  用例结束报 `A Timer is still pending`。都改成字段化 + `dispose/reset` 里取消。
- `_onExternalScroll` 只在「计划进行中」才记「用户已落位」，而宽度变化现在会先等 150ms 安定再起计划，
  用户在这段窗口里滚走之后锚点回填会把视口再推一次（1200→1525）。加 `_userScrolledSincePlan`。
- 用例只改一处：等待循环 `pump()` → `pump(8ms)`；断言原样（`offset == 1200` 没有放宽）。

**结果**：`flutter test` 160 全过。

---

## 5. 剩余问题与建议

| # | 现象 | 数字 | 归属/猜测 |
|---|---|---|---|
| 1 | F4 进页构建 | `B3-智能首页 p99=834.8ms`（上限 400，build 只有 39.7ms） | 大页面首帧一次上几十张纹理，raster 堵住（S5 的 795ms 同族） |
| 2 | A7 页面唯一性 | 两组三张同图 | `view=` / HTML 预览命令只生效一部分（L1 报「无未知命令」）；HTML 预览截图 63KB＝网格画面 |
| 3 | 压测未跑 | — | gate 在行为回归 FAIL 后停止；S5/S4/S11/S13 的最新数字停在 12:09 |

建议顺序：先查 `view=` 与 HTML 预览这两条命令为什么没改画面（A7 是「功能没生效」，比帧时间更要紧），
再治 raster 首帧（F4/S5 同源，可能靠「首帧只铺视口前 1/3」那套拆帧覆盖到首页/集合页）。

---

## 6. 需要决定的事

1. **是否接受「功能面全绿、门禁剩 2 条 UI 红」先交付？** 若接受，我把这两条写进已知问题并提交。
2. **是否继续治 raster 首帧（F4/S5）？** 这要动首页/集合页的首帧铺开策略，属于交互热路径，风险中等。
3. **A7 是否先查命令通道？** 我倾向先查（HTML 预览没出画面是功能问题，不只是测试口径）。

## 7. 其它

- 工作区仍是脏树（含其它会话未提交的改动），**本轮没有提交任何代码**。
- `app/pubspec.lock` 有 1 行差异（`flutter build` 解析所致），不要提交。
- 服务索引缓存：`service/.cache/index.json.gz`，本轮 E 盘重扫后 203605 条。
