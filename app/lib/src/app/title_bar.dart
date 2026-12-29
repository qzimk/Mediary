import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../imps/local_service.dart';
import '../plat/tray.dart';
import '../theme.dart';
import '../ui/common.dart';

/// 自制标题栏（实验，2026-12-29 业主想法，分支 muse/titlebar-experiment）。
///
/// 三点（旧 iPad / macOS 交通灯的视觉）是一个操作按钮：点开出窗口操作
/// 菜单——最小化、最大化/还原、关闭窗口（收进托盘）、退出应用（顺手关
/// 索引服务与托盘）。拖标题栏拖整个窗口，双击切换最大化。
///
/// 操作按钮始终留在屏幕内：窗口探出屏幕外多少，按钮就在标题栏横向里
/// 往回挪多少（[titleBarButtonX]），保证无论窗口被拖到哪都能点到。
/// 只在 Windows 启用；macOS/Linux 保持系统标题栏（实验范围）。
class TitleBar extends StatefulWidget {
  const TitleBar({super.key});

  static bool get supported => !kIsWeb && Platform.isWindows;

  static const double height = 36;
  static const double buttonWidth = 64;

  @override
  State<TitleBar> createState() => _TitleBarState();
}

/// 按钮左缘在标题栏内的横坐标。
///
/// [windowLeft]/[windowWidth] 是窗口在屏幕坐标系的位置与宽，
/// [visibleLeft]/[visibleRight] 是窗口所在显示器工作区的左右界。
/// 窗口左部探出屏幕时按钮右移贴回工作区左界内 12px；窗口右部探出
/// 时按钮左移贴回工作区右界内。窗口比工作区还宽时以左界为准。
double titleBarButtonX({
  required double windowLeft,
  required double windowWidth,
  required double visibleLeft,
  required double visibleRight,
  double buttonWidth = TitleBar.buttonWidth,
}) {
  const margin = 12.0;
  var x = margin;
  // 左探出：按钮的屏幕横坐标至少是 visibleLeft + margin。
  final minX = visibleLeft - windowLeft + margin;
  if (x < minX) x = minX;
  // 右探出：按钮右缘的屏幕横坐标至多是 visibleRight - margin。
  final maxX = visibleRight - windowLeft - margin - buttonWidth;
  if (x > maxX && maxX >= minX) x = maxX;
  // 按钮不能挪出标题栏本身。
  final cap = windowWidth - margin - buttonWidth;
  if (cap >= margin && x > cap) x = cap;
  return x < margin ? margin : x;
}

class _TitleBarState extends State<TitleBar> with WindowListener {
  double _buttonX = 12;
  bool _maximized = false;
  bool _refreshing = false;
  bool _refreshQueued = false;
  List<Display> _displays = const [];

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _init();
  }

  Future<void> _init() async {
    try {
      await windowManager.ensureInitialized();
      await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
    } catch (_) {
      // 旧 runner / 无窗口环境：标题栏照画，拖动与菜单动作安静失败。
    }
    await _loadDisplays();
    await _refresh();
  }

  Future<void> _loadDisplays() async {
    try {
      _displays = await screenRetriever.getAllDisplays();
    } catch (_) {
      _displays = const [];
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMove() => _refresh();

  @override
  void onWindowResize() => _refresh();

  @override
  void onWindowMaximize() => _refresh();

  @override
  void onWindowUnmaximize() => _refresh();

  @override
  void onWindowRestore() => _refresh();

  Future<void> _refresh() async {
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    _refreshing = true;
    try {
      final pos = await windowManager.getPosition();
      final size = await windowManager.getSize();
      final maximized = await windowManager.isMaximized();
      // 选与窗口重叠面积最大的显示器；全探出（无重叠）退回第一块。
      Display? best;
      var bestArea = -1.0;
      for (final d in _displays) {
        final vp = d.visiblePosition ?? Offset.zero;
        final vs = d.visibleSize ?? d.size;
        final overlapW = (pos.dx + size.width < vp.dx + vs.width
                ? pos.dx + size.width
                : vp.dx + vs.width) -
            (pos.dx > vp.dx ? pos.dx : vp.dx);
        final overlapH = (pos.dy + size.height < vp.dy + vs.height
                ? pos.dy + size.height
                : vp.dy + vs.height) -
            (pos.dy > vp.dy ? pos.dy : vp.dy);
        final area =
            (overlapW > 0 ? overlapW : 0) * (overlapH > 0 ? overlapH : 0);
        if (area > bestArea) {
          bestArea = area.toDouble();
          best = d;
        }
      }
      var x = 12.0;
      if (best != null && !maximized) {
        final vp = best.visiblePosition ?? Offset.zero;
        final vs = best.visibleSize ?? best.size;
        x = titleBarButtonX(
          windowLeft: pos.dx,
          windowWidth: size.width,
          visibleLeft: vp.dx,
          visibleRight: vp.dx + vs.width,
        );
      }
      if (mounted && (x != _buttonX || maximized != _maximized)) {
        setState(() {
          _buttonX = x;
          _maximized = maximized;
        });
      }
    } catch (_) {
      // 取不到几何就保持默认位置，不让标题栏成为故障源。
    } finally {
      _refreshing = false;
      if (_refreshQueued) {
        _refreshQueued = false;
        _refresh();
      }
    }
  }

  Future<void> _quitApp() async {
    // 退出应用顺手关服务与托盘：先让索引服务自己收尾退出，
    // 再走托盘的 quit（销毁托盘图标、解除关窗拦截、销毁窗口）。
    await LocalService.shutdown();
    await TrayBridge.quit();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => windowManager.startDragging(),
      onDoubleTap: () async {
        if (await windowManager.isMaximized()) {
          await windowManager.unmaximize();
        } else {
          await windowManager.maximize();
        }
      },
      child: Container(
        height: TitleBar.height,
        decoration: BoxDecoration(
          color: Pal.bg1,
          border: Border(bottom: BorderSide(color: Pal.line)),
        ),
        child: Stack(
          children: [
            Center(
              child: Text(
                'Mediary',
                style: TextStyle(
                  color: Pal.text3,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Positioned(
              left: _buttonX,
              top: 0,
              bottom: 0,
              child: Center(child: _dotsButton()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dotsButton() {
    return MenuAnchor(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Pal.bg3),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      menuChildren: [
        MenuItemButton(
          style: menuItemStyle(),
          onPressed: () => windowManager.minimize(),
          child: const Text('最小化'),
        ),
        MenuItemButton(
          style: menuItemStyle(),
          onPressed: () async {
            if (await windowManager.isMaximized()) {
              await windowManager.unmaximize();
            } else {
              await windowManager.maximize();
            }
          },
          child: Text(_maximized ? '还原' : '最大化'),
        ),
        MenuItemButton(
          style: menuItemStyle(),
          onPressed: () => TrayBridge.hide(),
          child: const Text('关闭窗口'),
        ),
        const Divider(height: 1),
        MenuItemButton(
          style: menuItemStyle(),
          onPressed: _quitApp,
          child: const Text('退出应用'),
        ),
      ],
      builder: (context, controller, child) {
        return InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: SizedBox(
            width: TitleBar.buttonWidth,
            height: 28,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _dot(const Color(0xFFFF5F57)),
                const SizedBox(width: 8),
                _dot(const Color(0xFFFEBC2E)),
                const SizedBox(width: 8),
                _dot(const Color(0xFF28C840)),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _dot(Color color) {
    return Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}
