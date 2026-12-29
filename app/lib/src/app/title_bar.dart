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
/// 操作按钮绑定在窗口标题文字上（2026-12-29 业主改：取消三点、无下拉
/// 箭头）：标题文字本身可点、有悬浮反应，点开窗口操作菜单——最大化/
/// 还原、最小化、关闭窗口（收进托盘）、退出应用（顺手关索引服务与
/// 托盘），每项配图标。整个标题栏右键也呼出同一菜单。拖标题栏拖整个
/// 窗口，双击切换最大化。
///
/// 标题文字始终留在屏幕内：默认居中，窗口探出屏幕导致标题要出屏时，
/// 标题文字在标题栏横向里往回挪（[titleBarTitleX]），保证无论窗口被
/// 拖到哪都能点到。多显示器不同缩放（DPI）时统一换算到物理像素再算
/// 探出量（[titleBarTitleXForScale]），跨屏拖动比例变化动态适应。
/// 只在 Windows 启用；macOS/Linux 保持系统标题栏（实验范围）。
class TitleBar extends StatefulWidget {
  const TitleBar({super.key});

  static bool get supported => !kIsWeb && Platform.isWindows;

  static const double height = 36;

  /// 标题文字按钮的占宽（文字 + 内边距，无箭头），挪位计算按此。
  static const double titleWidth = 80;

  @override
  State<TitleBar> createState() => _TitleBarState();
}

/// 标题文字按钮左缘在标题栏内的横坐标（同一坐标系内计算）。
///
/// 默认居中；[windowLeft]/[windowWidth] 是窗口在屏幕坐标系的位置与宽，
/// [visibleLeft]/[visibleRight] 是窗口所在显示器工作区的左右界。
/// 居中位置会探出工作区左界时右移贴回左界内 [margin]，会探出右界时
/// 左移贴回右界内。窗口比工作区还宽、两界装不下时以左界为准。
double titleBarTitleX({
  required double windowLeft,
  required double windowWidth,
  required double visibleLeft,
  required double visibleRight,
  double titleWidth = TitleBar.titleWidth,
  double margin = 12,
}) {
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

/// 多显示器不同缩放下的标题挪位：入参全是**物理像素**，返回标题栏内
/// 的逻辑像素横坐标。
///
/// 为什么必须换算：window_manager 给的窗口位置/尺寸是物理值除以窗口
/// 当前所在屏的缩放，screen_retriever 给的每块屏工作区是物理值除以
/// 那块屏自己的缩放——两块屏缩放不同时，两套数不在同一坐标系，直接
/// 相减算探出量就是错的。统一乘回物理像素算，再除以窗口当前缩放
/// 回到布局用的逻辑像素；跨屏拖动缩放变了，[windowScale] 跟着变，
/// 结果动态适应。
double titleBarTitleXForScale({
  required double windowLeftPhysical,
  required double windowWidthPhysical,
  required double visibleLeftPhysical,
  required double visibleRightPhysical,
  required double windowScale,
  double titleWidth = TitleBar.titleWidth,
}) {
  final scale = windowScale > 0 ? windowScale : 1.0;
  final xPhysical = titleBarTitleX(
    windowLeft: windowLeftPhysical,
    windowWidth: windowWidthPhysical,
    visibleLeft: visibleLeftPhysical,
    visibleRight: visibleRightPhysical,
    titleWidth: titleWidth * scale,
    margin: 12 * scale,
  );
  return xPhysical / scale;
}

class _TitleBarState extends State<TitleBar>
    with WindowListener, WidgetsBindingObserver {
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
    WidgetsBinding.instance.addObserver(this);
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
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 跨显示器拖动时缩放比例变化走这里：重读显示器清单（缩放/工作区
  /// 可能已变）再重算标题位置，比例动态适应。
  @override
  void didChangeMetrics() {
    _loadDisplays().then((_) => _refresh());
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
      if (!mounted) return;
      // 窗口当前缩放：window_manager 的位置/尺寸是物理值除以它，
      // 乘回去得到物理像素，与各显示器工作区（乘回各自缩放）同系。
      final dpr = View.of(context).devicePixelRatio;
      final winLeftP = pos.dx * dpr;
      final winTopP = pos.dy * dpr;
      final winWidthP = size.width * dpr;
      final winHeightP = size.height * dpr;
      // 选与窗口重叠面积最大的显示器（物理像素）；全探出退回第一块。
      Display? best;
      var bestArea = -1.0;
      double bestLeftP = 0, bestRightP = 0;
      for (final d in _displays) {
        final sf = (d.scaleFactor ?? 1).toDouble();
        final vp = d.visiblePosition ?? Offset.zero;
        final vs = d.visibleSize ?? d.size;
        final leftP = vp.dx * sf;
        final topP = vp.dy * sf;
        final rightP = leftP + vs.width * sf;
        final bottomP = topP + vs.height * sf;
        final overlapW = (winLeftP + winWidthP < rightP
                ? winLeftP + winWidthP
                : rightP) -
            (winLeftP > leftP ? winLeftP : leftP);
        final overlapH = (winTopP + winHeightP < bottomP
                ? winTopP + winHeightP
                : bottomP) -
            (winTopP > topP ? winTopP : topP);
        final area =
            (overlapW > 0 ? overlapW : 0) * (overlapH > 0 ? overlapH : 0);
        if (area > bestArea) {
          bestArea = area.toDouble();
          best = d;
          bestLeftP = leftP;
          bestRightP = rightP;
        }
      }
      double? x;
      if (best != null && !maximized) {
        x = titleBarTitleXForScale(
          windowLeftPhysical: winLeftP,
          windowWidthPhysical: winWidthP,
          visibleLeftPhysical: bestLeftP,
          visibleRightPhysical: bestRightP,
          windowScale: dpr,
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
    return MenuAnchor(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Pal.bg3),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Pal.line),
          ),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(vertical: 6, horizontal: 6),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(216, 0)),
      ),
      menuChildren: _menuChildren(),
      builder: (context, controller, child) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => windowManager.startDragging(),
          onDoubleTap: _toggleMaximize,
          // 整个标题栏右键呼出同一菜单，菜单落在右键处。
          onSecondaryTapDown: (details) =>
              controller.open(position: details.localPosition),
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
                final titleX = _titleX ?? centered;
                return Stack(
                  children: [
                    Positioned(
                      left: titleX,
                      top: 0,
                      bottom: 0,
                      child: Center(
                        child: _titleButton(controller, titleX),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// 菜单排布：图标放小圆角底块里对齐成列，文字后跟一句小字说明
  /// 这项的去向；窗口动作一组，关闭/退出一组，中间细线分隔，
  /// 退出用危险色点出它是真退出。
  List<Widget> _menuChildren() {
    Widget item({
      required IconData icon,
      required String label,
      String? hint,
      bool danger = false,
      required VoidCallback onPressed,
    }) {
      final fg = danger ? Pal.danger : Pal.text;
      return MenuItemButton(
        style: menuItemStyle().copyWith(
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          ),
          minimumSize: const WidgetStatePropertyAll(Size(204, 38)),
          textStyle: WidgetStatePropertyAll(
            TextStyle(fontSize: 13, color: fg),
          ),
        ),
        leadingIcon: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: danger ? Pal.dangerSurface : Pal.bg2,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(icon, size: 15, color: danger ? Pal.danger : Pal.text2),
        ),
        trailingIcon: hint == null
            ? null
            : Text(hint, style: TextStyle(fontSize: 11, color: Pal.text4)),
        onPressed: onPressed,
        child: Text(label),
      );
    }

    return [
      item(
        icon: _maximized ? Icons.filter_none : Icons.crop_square,
        label: _maximized ? '还原' : '最大化',
        onPressed: _toggleMaximize,
      ),
      item(
        icon: Icons.horizontal_rule,
        label: '最小化',
        onPressed: () => windowManager.minimize(),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Divider(height: 1, color: Pal.line),
      ),
      item(
        icon: Icons.close,
        label: '关闭窗口',
        hint: '收进托盘',
        onPressed: () => TrayBridge.hide(),
      ),
      item(
        icon: Icons.power_settings_new,
        label: '退出应用',
        hint: '关服务与托盘',
        danger: true,
        onPressed: _quitApp,
      ),
    ];
  }

  /// 标题文字本身就是操作按钮（无箭头）：悬浮时底色浮起、文字变亮，
  /// 点击在标题下方打开窗口操作菜单。
  Widget _titleButton(MenuController controller, double titleX) {
    final active = _hover || controller.isOpen;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        hoverColor: Colors.transparent,
        onTap: () => controller.isOpen
            ? controller.close()
            : controller.open(
                position: Offset(
                  titleX + TitleBar.titleWidth / 2 - 108,
                  TitleBar.height,
                ),
              ),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: TitleBar.titleWidth,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? Pal.veilHover : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            'Mediary',
            style: TextStyle(
              color: active ? Pal.text : Pal.text3,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
            ),
          ),
        ),
      ),
    );
  }
}
