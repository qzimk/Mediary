---
doc: adr
status: active
drafted: 2027-01-02
reviewed: 2027-01-02
review_scope: 全文（业主 2027-01-01/02 决定落档）
verified_commit: e8b76c0
supersedes: []
superseded_by: null
---

# ADR-0005：爬坡移出 main、三坡隔离与 golden 基准口径

- 状态：已接受
- 日期：2027-01-02
- 相关：`docs/STATUS.md`、`docs/README.md`、`docs/工作区与分支.md`、`test/README.md`

## 背景

2027-01-01 三条爬坡线（索引服务、UI/UX、功能）在 main 工作区并行推进，成果未提交混在一起；业主指出 main 是手测位置、所有最终决策来源与发版依据，混杂状态下回退会回到不认识的版本。同期本地与远程为无共同祖先的平行历史，迁移处置见 `docs/STATUS.md` §3。另外 43 条 golden 测试引用的基准图在所有历史中均不存在，门禁长期因缺图红，与代码好坏无关，口径待定。

## 决定

1. **main 纯净**：爬坡移出 main，每条坡一个 agent、一个 worktree、一条独立分支（`climb/index-service`、`climb/uiux`、`climb/feature`），互不干扰，不往 main 工作区同步。
2. **合入单位是批次**：main 只收节点攒批——分支全量门禁绿（报告头行 commit 与被测代码一致）加业主手测终审，合后在 main 重跑门禁；不按文件挑拣。
3. **候选批次口径**：业主自己的改动与独立小批严格分笔，纯过全测才推 main，不打版本号、不构建发版；过不了整批留归档分支。
4. **golden 专业口径**：基准图由代码渲染生成、人工评审确认长相对才入库；更新须 deliberate 并在提交说明写明，评审看图 diff；Figma 是设计源对照与 token 来源，不作像素比对基准（字体与渲染差异决定逐像素不可比）。
5. **项目层信息同步**：爬坡状态、分支坐标、待拍清单落 `docs/STATUS.md` 与 `docs/changes/` 碎片（规范级），不依赖任何 agent 的记忆或聊天记录；换人/换 agent 先读 `docs/README.md` 权威表与 STATUS 接手。
6. **汇报节奏**：三坡各 30 分钟错开 10 分钟；大结果（提交、出 bug、功能完成且测试通过）即时汇报。

## 备选与取舍

- 继续在 main 爬：方便，但 main 失去手测与决策基准作用，业主否决。
- 只开分支不开 worktree：分支不隔离脏工作区，改动仍混，否决。
- golden 不入库、门禁跳过缺图：视觉回归继续空缺，否决；拿 Figma 图作基准：逐像素必红，否决。

## 后果

- 分支与 worktree 数量增加，状态必须靠 STATUS §2 坐标表与远程保全分支同步，过期即误导——分支 head 变化时同步更新。
- golden 图进公开仓库，只许合成夹具渲染，生成后逐张抽查无私人内容；`shots/` 等取证截图仍永不入库，两者不混。
- `--no-verify` 仍禁用；2027-01-02 归档保全提交的一次性例外记录在 STATUS §3，不构成通用许可。
