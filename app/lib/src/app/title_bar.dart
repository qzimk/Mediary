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
/// 操作按钮绑定在窗口标题文字上（2026-12-29 业主改：取消三点）：
/// 标题文字本身可点、有悬浮反应，点开窗口操作菜单——最大化/还原、
/// 最小化、关闭窗口（收进托盘）、退出应用（顺手关索引服务与托盘），
/// 每项配图标。拖标题栏拖整个窗口，双击切换最大化。
///
/// 标题文字始终留在屏幕内：默认居中，窗口探出屏幕导致标题要出屏时，
/// 标题文字在标题栏横向里往回挪（[titleBarTitleX]），保证无论窗口被
/// 拖到哪都能点到。只在 Windows 启用；macOS/Linux 保持系统标题栏
/// （实验范围）。
class TitleBar extends StatefulWidget {
  const TitleBar({super.key});

  static bool get supported => !kIsWeb && Platform.isWindows;

  static const double height = 36;

  /// 标题文字按钮的占宽（文字 + 下拉箭头 + 内边距），挪位计算按此。
  static const double titleWidth = 96;

  @override
  State<TitleBar> createState() => _TitleBarState();
}

/// 标题文字按钮左缘在标题栏内的横坐标。
///
/// 默认居中；[windowLeft]/[windowWidth] 是窗口在屏幕坐标系的位置与宽，
/// [visibleLeft]/[visibleRight] 是窗口所在显示器工作区的左右界。
/// 居中位置会探出工作区左界时右移贴回左界内 12px，会探出右界时左移
/// 贴回右界内。窗口比工作区还宽、两界装不下时以左界为准。
double titleBarTitleX({
  required double windowLeft,
  required double windowWidth,
  required double visibleLeft,
  required double visibleRight,
  double titleWidth = TitleBar.titleWidth,
}) {
  const margin = 12.0;
  var x = (windowWidth - titleWidth) / 2;
  // 左探出：标题的屏幕横坐标至少是 visibleLeft + margin。
  final minX = visibleLeft - windowLeft + margin;
  if (x < minX) x = minX;
  // 右探出：标题右缘的屏幕横坐标至多是 visibleRight - margin。
  final maxX = visibleRight - windowLeft - margin - titleWidth;
  if (x > maxX && maxX >= minX) x = maxX;
  // 标题不能挪出标题栏本身。
  final cap = windowWidth - margin - titleWidth;
  if (cap >= margin && x > cap) x = cap;
  return x < margin ? margin : x;
}

class _TitleBarState extends State<TitleBar> with WindowListener {
  /// null = 还没算过几何 / 最大化，标题按居中画。
  double? _titleX;
  bool _maximized = false;
  bool _hover = false;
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
      double? x;
      if (best != null && !maximized) {
        final vp = best.visiblePosition ?? Offset.zero;
        final vs = best.visibleSize ?? best.size;
        x = titleBarTitleX(
          windowLeft: pos.dx,
          windowWidth: size.width,
          visibleLeft: vp.dx,
          visibleRight: vp.dx + vs.width,
        );
      }
      if (mounted && (x != _titleX || maximized != _maximized)) {
        setState(() {
          _titleX = x;
          _maximized = maximized;
        });
      }
    } catch (_) {
      // 取不到几何就保持居中，不让标题栏成为故障源。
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

  Future<void> _toggleMaximize() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => windowManager.startDragging(),
      onDoubleTap: _toggleMaximize,
      child: Container(
        height: TitleBar.height,
        decoration: BoxDecoration(
          color: Pal.bg1,
          border: Border(bottom: BorderSide(color: Pal.line)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final centered =
                (constraints.maxWidth - TitleBar.titleWidth) / 2;
            return Stack(
              children: [
                Positioned(
                  left: _titleX ?? centered,
                  top: 0,
                  bottom: 0,
                  child: Center(child: _titleButton()),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 标题文字本身就是操作按钮：悬浮时底色浮起、文字变亮、箭头显形，
  /// 点击打开窗口操作菜单。
  Widget _titleButton() {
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
          leadingIcon: Icon(
            _maximized ? Icons.filter_none : Icons.crop_square,
            size: 16,
            color: Pal.text2,
          ),
          onPressed: _toggleMaximize,
          child: Text(_maximized ? '还原' : '最大化'),
        ),
        MenuItemButton(
          style: menuItemStyle(),
          leadingIcon: Icon(
            Icons.horizontal_rule,
            size: 16,
            color: Pal.text2,
          ),
          onPressed: () => windowManager.minimize(),
          child: const Text('最小化'),
        ),
        MenuItemButton(
          style: menuItemStyle(),
          leadingIcon: Icon(Icons.close, size: 16, color: Pal.text2),
          onPressed: () => TrayBridge.hide(),
          child: const Text('关闭窗口'),
        ),
        const Divider(height: 1),
        MenuItemButton(
          style: menuItemStyle(),
          leadingIcon: Icon(
            Icons.power_settings_new,
            size: 16,
            color: Pal.text2,
          ),
          onPressed: _quitApp,
          child: const Text('退出应用'),
        ),
      ],
      builder: (context, controller, child) {
        final active = _hover || controller.isOpen;
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: InkWell(
            borderRadius: BorderRadius.circular(7),
            hoverColor: Colors.transparent,
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: TitleBar.titleWidth,
              height: 28,
              decoration: BoxDecoration(
                color: active ? Pal.veilHover : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'Mediary',
                    style: TextStyle(
                      color: active ? Pal.text : Pal.text3,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down,
                    size: 14,
                    color: active ? Pal.text2 : Pal.text3,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
