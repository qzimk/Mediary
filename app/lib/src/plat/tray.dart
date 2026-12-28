import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// 托盘常驻的桥。
///
/// 关窗 ≠ 退出：Windows runner 把 `WM_CLOSE` 拦下来改成隐藏窗口，真正退出
/// 只有托盘的「退出」。这个通道就是两侧唯一的约定：
///
/// - Dart → 原生：`setPaused`（让托盘菜单里的文案跟着变）、`hide`、`quit`、
///   `takePendingPath`；
/// - 原生 → Dart：`pauseIndex` / `resumeIndex`（用户点了托盘菜单）、`show`、
///   `openPath`（第二次「打开方式」：已有实例还活着，路径由原生转交）。
///
/// 通道不存在时（web、跑测试、旧 runner）所有调用都安静地失败——托盘是
/// 常驻的一层，不能因为它让主流程抛异常。
class TrayBridge {
  TrayBridge._();

  static const MethodChannel _channel = MethodChannel('mediary/tray');

  /// 用户从托盘菜单点了「暂停索引 / 恢复索引」。
  static Future<void> Function(bool paused)? onPauseChanged;

  /// 系统又要求打开一个文件（第二实例被原生拦下后转交过来）。
  static Future<void> Function(String path)? onOpenPath;

  static bool _attached = false;
  static bool _paused = false;
  static final _listener = _TrayListener();

  static Future<void> _menu() async {
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'show', label: '显示 Mediary'),
      MenuItem(
          key: 'pause', label: _paused ? '恢复索引' : '暂停索引'),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: '退出'),
    ]));
  }

  static Future<void> _initNative() async {
    if (kIsWeb || !(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      return;
    }
    try {
      await windowManager.ensureInitialized();
      await windowManager.setPreventClose(true);
      windowManager.addListener(_listener);
      trayManager.addListener(_listener);
      await trayManager.setIcon(
          Platform.isWindows ? 'assets/tray_icon.png' : 'assets/tray_icon.png');
      await trayManager.setToolTip('Mediary');
      await _menu();
    } catch (_) {
      // 无托盘环境（无 DBus/状态栏）：安静降级，主流程不受影响。
    }
  }

  static void attach() {
    if (_attached) return;
    _attached = true;
    _initNative();
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'pauseIndex':
          await onPauseChanged?.call(true);
          return true;
        case 'resumeIndex':
          await onPauseChanged?.call(false);
          return true;
        case 'openPath':
          final path = call.arguments;
          if (path is String) await onOpenPath?.call(path);
          return true;
        case 'show':
          return true;
      }
      return null;
    });
  }

  /// 取「Dart 还没挂上处理器时就被原生收下的那个路径」。
  ///
  /// 第二实例可能在启动的同一拍到达：原生只好先存着，等这里来取。取完即清。
  static Future<String?> takePendingPath() async {
    try {
      return await _channel.invokeMethod<String>('takePendingPath');
    } catch (_) {
      return null;
    }
  }

  /// 把「索引是不是暂停着」同步给托盘菜单，菜单里的那一项据此改文案。
  static Future<void> setPaused(bool paused) async {
    _paused = paused;
    try {
      await _menu();
    } catch (_) {}
    try {
      await _channel.invokeMethod<void>('setPaused', paused);
    } catch (_) {
      // 没有原生实现（web / 旧 runner）：托盘那一层不存在，不影响主流程。
    }
  }

  /// 主动收进托盘（等价于用户点了关闭）。
  static Future<void> hide() async {
    try {
      await windowManager.hide();
      return;
    } catch (_) {}
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (_) {}
  }

  static Future<void> quit() async {
    try {
      await trayManager.destroy();
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
      return;
    } catch (_) {}
    try {
      await _channel.invokeMethod<void>('quit');
    } catch (_) {}
    exit(0);
  }

  /// 是否由原生 runner 提供托盘（跑在 Windows 桌面壳里）。
  static bool get supported => !kIsWeb;
}

class _TrayListener with TrayListener, WindowListener {
  @override
  void onWindowClose() => TrayBridge.hide();

  @override
  void onTrayIconMouseDown() async {
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {}
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    switch (menuItem.key) {
      case 'show':
        onTrayIconMouseDown();
      case 'pause':
        await TrayBridge.onPauseChanged?.call(!TrayBridge._paused);
        await TrayBridge.setPaused(!TrayBridge._paused);
      case 'quit':
        await TrayBridge.quit();
    }
  }
}
