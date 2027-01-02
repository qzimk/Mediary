---
date: 2027-01-02
kind: infra
status: draft
---

- 新增 macOS 构建验证 CI（`.github/workflows/macos-build.yml`，分支 `ci/macos-build`，基线 `origin/main` `29eef5a`）：此前无 Mac 机器、macOS 从未真编过，现用 GitHub 标准 macos runner 验证 app `flutter build macos --release`（未签名）与 service 编译、测试及 `Contents/Helpers` 入包路径。
  analyze 口径同本地门禁只判 error；app 的 `flutter test` 因 golden/字体基线为 Windows 渲染暂不纳入，签名、公证、实机手感与 iOS 均不在本批。
