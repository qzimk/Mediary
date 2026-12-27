---
doc: research
status: historical
drafted: 2026-12-13
reviewed: 2026-12-23
review_scope: 路径与引用；正文未复核
verified_commit: a2c4687
supersedes: []
superseded_by: null
---

# Mediary GPU 偏好回退记录

> **📌 仅历史记录** — 内容反映 2026-12-13 的状态，不再维护，不得作为事实依据。

生成时间：2026-12-09 01:20（本地，UTC+8）
对象可执行文件：`%USERPROFILE%\Desktop\Mediary\app\build\windows\x64\runner\Release\mediary.exe`

## 注册表位置（本次唯一写入的注册表位置）

- 根键：`HKEY_CURRENT_USER`（HKCU，用户级，不影响其他用户，无需管理员）
- 完整路径：`HKCU\Software\Microsoft\DirectX\UserGpuPreferences`
- 值名称（REG_SZ）：`%USERPROFILE%\Desktop\Mediary\app\build\windows\x64\runner\Release\mediary.exe`
- 取值格式：`GpuPreference=<n>;`（1 = 省电/核显，2 = 高性能/独显，0 或未设置 = 系统自动）

## 原值与现值

| 项 | 值 |
|---|---|
| 任务前原值（盘点时读取） | `GpuPreference=2;`（高性能 / NVIDIA 独显） |
| A 轮临时值 | `GpuPreference=1;`（省电 / AMD 核显） |
| B 轮临时值 | `GpuPreference=2;`（高性能 / NVIDIA 独显） |
| 当前生效值（A/B 裁决后保留） | `GpuPreference=2;` |

## 可直接执行的恢复命令

恢复到任务前原值（独显偏好 `GpuPreference=2;`），PowerShell 7 运行：

```powershell
Set-ItemProperty -Path 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' -Name '%USERPROFILE%\Desktop\Mediary\app\build\windows\x64\runner\Release\mediary.exe' -Value 'GpuPreference=2;'
```

若要彻底移除该 exe 的显式偏好、交回 Windows 自动选择（等价于“未设置”）：

```powershell
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' -Name '%USERPROFILE%\Desktop\Mediary\app\build\windows\x64\runner\Release\mediary.exe'
```

查看当前值：

```powershell
(Get-ItemProperty -Path 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences').'%USERPROFILE%\Desktop\Mediary\app\build\windows\x64\runner\Release\mediary.exe'
```

## 备注

- 偏好只在进程**启动时**被 Windows 读取；改完注册表需重启 Mediary 窗口才生效。
- 本次未禁用/卸载/更新任何设备或驱动，未改动项目代码，未重建 Release。
- A/B 实测留档目录：`%USERPROFILE%\Desktop\Mediary\_gpu_ab\`
