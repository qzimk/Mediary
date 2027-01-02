---
doc: changes
kind: test
status: draft
drafted: 2027-01-02
---

# Golden 基准图生成入库

43 条 golden 测试引用的基准图此前在远程、归档与本地历史中均不存在，unit-tests 必红。业主 2027-01-02 定按专业做法：基准图由代码渲染生成、人工评审确认长相、入库随评审看 diff；Figma 是设计源供人对照与设计 token，不是像素比对基准。

本次在候选分支以 `flutter test --update-goldens` 生成 `app/test/goldens/` 32 张（约 592KB），contact sheet 逐张抽查：合成夹具渲染，无私人内容，无溢出条纹与黑块；部分文字呈测试字体方框，为既有夹具口径。

更新纪律：此后更新 golden 必须 deliberate——先确认长相变化是预期，再 `--update-goldens`，提交说明写明哪几张为何变，评审看图 diff；不得为让测试变绿盲目更新。
