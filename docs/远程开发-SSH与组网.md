---
doc: guide
status: active
drafted: 2027-01-02
reviewed: 2027-01-02
review_scope: 全文（2027-01-01 实机打通经验的通用化整理，不含任何本机地址与账号）
verified_commit: 29eef5a
supersedes: []
superseded_by: null
---

# 远程开发：SSH 与组网（通用流程与坑）

> 本文只写通用流程与踩过的坑，不写任何具体机器的地址、用户名与本机路径；
> 那些只放本机配置，永不入库。背景：开发机是剥离版 Windows（无 Hyper-V、
> 无可选功能源），远程 agent 需要经组网 SSH 在开发机上跑构建与门禁。

## 1. 剥离版 Windows 装 OpenSSH 服务端

- `Add-WindowsCapability` 装 OpenSSH 在剥离版镜像上会报找不到源文件，
  不是命令写错，是镜像里没有可选功能源，别在这一条路上耗。
- 可行路线：手动下载 Win32-OpenSSH 发布包解压，跑包内 `install-sshd.ps1`，
  手工建防火墙 TCP 22 入站规则，`sshd` 服务设为自动启动。
- 管理员账户的公钥不读用户目录下的 `.ssh/authorized_keys`，
  而是读 `C:\ProgramData\ssh\administrators_authorized_keys`；
  该文件 ACL 只给 SYSTEM 与 Administrators，否则 sshd 静默拒绝公钥。
  「密码能登、公钥不行」先查这一条。

## 2. 组网与代理转发

- 开发机与远程端不在同一局域网时，用 Tailscale 一类组网把两端放进同一
  tailnet；普通网络路由不到 tailnet 地址，ping/ICMP 不通不说明 SSH 不通，
  别拿 ping 当判据。
- 远程端运行环境若只能经 HTTP 代理出网，SSH 要走代理的 CONNECT 转发
  （`ProxyCommand` 指向一个做 CONNECT 隧道的本地脚本），直连会超时。
- 判活只认 SSH 本身：能跑一条无害命令并拿到退出码，才算通。

## 3. 客户端两个显式参数

- 执行环境的 `HOME` 可能不是密钥所在目录，ssh 会静默不带身份被拒；
  显式 `-i <私钥路径>` 指定身份，不依赖默认搜索路径。
- `known_hosts` 同理：显式 `UserKnownHostsFile=<路径>` 指向受控文件，
  否则报 Host key verification failed，且容易误判成服务端问题。
- 批量/无人值守调用加 `BatchMode=yes` 与连接超时，失败要快、要明确，
  不要挂在交互提示上。

## 4. 文件同步

- 同步文件一律用 scp（或等价的二进制安全通道）。
- 禁用 Windows `more` 重定向、以及把文本经控制台重定向写文件：
  编码会被转坏（UTF-8 中文实测损坏过），且表面看不出。
  写完用哈希校验对一遍，哈希对上才算同步完成。

## 5. 远程操作规矩（信任不是免检）

- 远程 agent 只做项目相关与业主明确交办的事；改文件先说清改什么，
  改完汇报证据（日志、读数、哈希）。
- 删除、覆盖、改系统设置、装软件、动项目外文件，先问业主。
- 不碰凭据、浏览器数据、聊天记录等私人内容。
- 长命令跑前报备、跑完报结果；业主随时喊停立刻停。
