# 参与 Mediary / Contributing

> English speakers: this project's docs are in Chinese. Issues in English are welcome; replies may be slower.

这个仓库有几条自己定的规矩，先读三份文件比直接改代码省事：

- [`docs/README.md`](../docs/README.md) —— 文档总规：哪类问题去哪份文件
- [`docs/STATUS.md`](../docs/STATUS.md) —— 现在到哪了（滚动两周）
- [`docs/COMMITS.md`](../docs/COMMITS.md) —— 提交信息格式（钩子会检查）

---

## 欢迎提什么

- **Bug**：请用 issue 表单，附版本号、Windows 版本、复现步骤、是 Release 包还是本地 `flutter run`。
- **格式支持建议**：说明文件类型、典型体量、你现在用什么工具看它、希望 Mediary 做到哪一步（能出封面？能内嵌播放？）。
- **文档纠错**：过期结论、错字、断链。欢迎开 issue 指出，作者会自己改（现阶段不收 PR，原因见下文「贡献许可」）。

## 请先开 issue、不要直接发 PR 的

- 根目录结构变动（文档总规 §1 第三条：根只留 `README.md`）
- UI 数值与形态（以 [`docs/UI-全量规则与违规清单.md`](../docs/UI-全量规则与违规清单.md) 为准）
- 版本号规则（[`docs/VERSIONING.md`](../docs/VERSIONING.md) 与 ADR-0002）
- 大批量重排、重命名、格式化（本仓常有多条会话并行改同一工作区，大范围改动会互相踩）

## 提交前请跑

```powershell
cd app
flutter analyze
flutter test
```

克隆后先执行一次 `git config core.hooksPath .githooks`，`pre-commit` 钩子会跑提交门禁快速档（analyze + 单测 + 启动场景）。完整回归见 [`test/README.md`](../test/README.md)。

## 贡献许可（重要）

本项目以 **PolyForm Noncommercial License 1.0.0** 发布（见 [`LICENSE`](../LICENSE)，非商业使用；这不是 OSI 开源许可），但**现阶段不接受外部代码贡献，包括文档类 PR**。

原因不是不欢迎，而是要保住一件事：**版权 100% 在作者手上，将来才能自由更换许可或另发商业授权。** 一旦合入一份外部代码或一段外部文档，那份内容的版权就成了共有，以后想改协议要逐个征得同意——这是不可逆的。

因此：

- **报问题、提需求、指出文档错误**：非常欢迎，用 issue 说明即可，作者会自己动手改。
- **想提 PR**：请先开 issue 说清要改什么、为什么，由作者判断是否适合自己的实现方式。
- 将来若开放贡献，会先落地贡献者协议（CLA 或 DCO），本节同步更新。

## 行为准则

见 [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md)。

## 安全问题

不要开公开 issue，走 [`SECURITY.md`](SECURITY.md) 的私密入口。
