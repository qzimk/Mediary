// MED-IARY CONTRACT
// 职责：维护 a11y_guard.dart 已声明的公开接口及其现有单一职责。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Windows AXTree 孤儿更新的 Dart 侧关源（2026-12-29，Flutter
/// #182444 / #190357）。
///
/// 现象：`Failed to update ui::AXTree, error: N will not be in the
/// tree and is not the new root`，之后语义树整棵冻结到进程结束。
/// runner 子类化 FLUTTERVIEW 只拦 `OBJID_CLIENT`/`UiaRootObjectId`
/// 两个对象号后，重启仍报新编号——说明语义启用还有别的入口
/// （顶层窗口的 `WM_GETOBJECT`、其它对象号、或子类化装上之前
/// 已被无障碍客户端问过），单拦子窗口两个对象号关不干净。
///
/// 这里在 Windows 上整树排除语义：桥只收到稳定的根节点，没有
/// 子节点更新可孤儿，与触发入口无关。代价与 runner 关源相同：
/// Windows 读屏暂时拿不到界面树；macOS/Linux 不受影响。上游
/// 修好后删掉这个包裹和 runner 子类化即可恢复。
Widget a11yGuardedRoot(Widget child) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    return ExcludeSemantics(child: child);
  }
  return child;
}
