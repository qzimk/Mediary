import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../imps/local_service.dart';
import '../plat/dom.dart';
import '../plat/trace.dart';
import '../plat/tray.dart';
import '../theme.dart';
import '../ui/common.dart';

/// 自制标题栏（2026-12-29 业主想法，实验分支同日并入主线）。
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
/// 三平台都启用（2026-12-30 业主定补 macOS/Linux）：Windows/Linux
/// 去系统栏，macOS 只藏标题文字、标题栏透明、内容全尺寸，红绿灯
/// 交通灯保留（window_manager hidden 样式不藏按钮，顽固的是它，
/// 顺着它留）。原生跨窗菜单只 Windows 有，macOS/Linux 走窗口内菜单。
/// （2026-12-29 业主定：要能跨出整个窗口不被遮挡）——Flutter 浮层只能
/// 画在窗口表面内，钳制落点只是把裁剪换成错位；原生菜单跨出窗口、
/// 由系统钳进显示器工作区。旧 runner 没有原生通道时回退 MenuAnchor
/// 并钳制落点。
class TitleBar extends StatefulWidget {
  const TitleBar({
    super.key,
    this.onMinimize,
    this.onToggleMaximize,
    this.onClose,
    this.onQuit,
    this.onTitleDragStart,
  });

  /// 窗口动作注入点（测试用；为空走 window_manager / 托盘真动作）。
  final VoidCallback? onMinimize;
  final VoidCallback? onToggleMaximize;
  final VoidCallback? onClose;
  final VoidCallback? onQuit;

  /// 标题拖动起拖注入点（测试用；为空走 window_manager 真拖窗）。
  final VoidCallback? onTitleDragStart;

  // 2027-01-01 业主定中改：macOS 取消整个自制标题栏，用系统自己的
  // （红绿灯+标题由系统画）；自制栏只留 Windows/Linux。不再调
  // setTitleBarStyle(hidden) 后 macOS 启动即系统栏原样。
  static bool get supported =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux);

  /// macOS 交通灯占左上角约 70px，标题挪位左界须让开它。
  // （2027-01-01 起 macOS 无自制栏，此值只剩 Windows/Linux 的 12。）
  static double get titleLeftMargin => 12;

  /// 标题两侧圆形窗口按钮（2027-01-01 业主定中改）：最小化+最大化
  /// 摆标题左边、关闭摆右边，圆形、主题暗灰底、形似红绿灯；
  /// 摆出来不等于从菜单撤下，菜单四项原样保留。
  static const double buttonSize = 24;
  static const double buttonGap = 8;
  static const double groupGap = 12;

  /// 一侧 [count] 颗圆形按钮占宽（0 颗为 0）。
  static double sideWidth(int count) =>
      count <= 0 ? 0 : count * buttonSize + (count - 1) * buttonGap;

  /// 标题拖/点区分阈值（2027-01-01 业主定）：标题区域本身可拖拽，
  /// 只是能对左键单击产生反应——位移不超此值算单击开菜单，超过
  /// 算拖窗且不再开菜单。
  static const double dragThreshold = 4;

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
  double margin = 12,
}) {
  final scale = windowScale > 0 ? windowScale : 1.0;
  final xPhysical = titleBarTitleX(
    windowLeft: windowLeftPhysical,
    windowWidth: windowWidthPhysical,
    visibleLeft: visibleLeftPhysical,
    visibleRight: visibleRightPhysical,
    titleWidth: titleWidth * scale,
    margin: margin * scale,
  );
  return xPhysical / scale;
}

class _TitleBarState extends State<TitleBar>
    with WindowListener, WidgetsBindingObserver {
  /// null = 还没算过几何 / 最大化，标题按居中画。
  double? _titleX;

  /// 当前显示器工作区在窗口坐标系的左右界（窗口逻辑像素，未除界面
  /// 比例倍率）；窗口探出屏幕时比窗口窄，菜单落点按它钳制。
  double? _visibleLeft;
  double? _visibleRight;
  static const double menuWidth =
      212; // 2027-01-01 业主定缩短：248 太长，212 装得下标签+提示+置出钮
  bool _maximized = false;
  // 2027-01-01 业主定：圆形按钮默认不放出来；标题菜单每一项最右边
  // 有置出按钮，逐项把该动作置出到标题栏/收起，选择持久化；置出
  // 只是增加快捷方式，菜单项不消失。旧整组开关存档迁移为三钮全置出。
  // 退出不许置出（2027-01-01 业主定）：退出只能在菜单里点，防误触。
  static const _pinActions = ['maximize', 'minimize', 'close'];
  final Set<String> _pinned = _loadPinned();
  static Set<String> _loadPinned() {
    final saved = lsGet('mediary.titlePins.v1');
    if (saved != null) {
      return saved.split(',').where(_pinActions.contains).toSet();
    }
    return lsGet('mediary.titleButtons.v1') == '1'
        ? {'minimize', 'maximize', 'close'}
        : {};
  }

  // 左侧固定序最小化→最大化，右侧只有关闭；只置出的才占位。
  List<String> get _leftPins =>
      ['minimize', 'maximize'].where(_pinned.contains).toList();
  List<String> get _rightPins => ['close'].where(_pinned.contains).toList();
  double get _leftWidth => TitleBar.sideWidth(_leftPins.length);
  double get _rightWidth => TitleBar.sideWidth(_rightPins.length);
  double get _groupWidth =>
      TitleBar.titleWidth +
      (_leftPins.isEmpty ? 0 : _leftWidth + TitleBar.groupGap) +
      (_rightPins.isEmpty ? 0 : TitleBar.groupGap + _rightWidth);
  int get _pinnedMask => _pinActions
      .asMap()
      .entries
      .fold(0, (m, e) => _pinned.contains(e.value) ? m | (1 << e.key) : m);
  bool _hover = false;
  bool _nativeMenuOpen = false;

  static const MethodChannel _titleMenuChannel =
      MethodChannel('mediary/title_menu');

  /// 最近一次布局的标题横坐标（左键点别处关菜单时判断点没点在标题上）。
  double _titleLeft = 0;
  bool _downOnGroup = false;
  bool _refreshing = false;
  bool _refreshQueued = false;
  bool _refreshScheduled = false;
  int _displayGen = 0;
  double? _lastDpr;
  Size? _lastViewSize;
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
      await windowManager.setTitleBarStyle(TitleBarStyle.hidden,
          windowButtonVisibility: true);
    } catch (_) {
      // 旧 runner / 无窗口环境：标题栏照画，拖动与菜单动作安静失败。
    }
    await _loadDisplays();
    await _refresh();
  }

  Future<void> _loadDisplays() async {
    // 代次守卫：跨屏拖动时 didChangeMetrics 连发，多次重读并发返回
    // 顺序不定，旧结果后到会把新清单盖回去，标题挪位来回跳。
    final gen = ++_displayGen;
    try {
      final displays = await screenRetriever.getAllDisplays();
      if (gen == _displayGen) _displays = displays;
    } catch (_) {
      if (gen == _displayGen) _displays = const [];
    }
  }

  /// 刷新合并到下一帧：拖窗口时 onWindowMove 连发，每发都打三次
  /// 平台调用 + setState 重建标题栏，MouseRegion 在光标下反复挪位、
  /// 悬浮进出连环触发，跨屏时表现为抖动，极端时悬浮回调里再抛
  /// 异常会把 MouseTracker 毒化（_debugDuringDeviceUpdate 连环断言，
  /// 热重载清不掉）。合并后一帧至多算一次。
  void _scheduleRefresh() {
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (mounted) _refresh();
    });
    WidgetsBinding.instance.scheduleFrame();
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
    // 只在缩放/尺寸真变了才重读显示器：拖动中 metrics 连发但数值
    // 没变的那些不算，免得平台调用与重算互相追赶。
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isNotEmpty) {
      final v = views.first;
      if (v.devicePixelRatio == _lastDpr && v.physicalSize == _lastViewSize) {
        _scheduleRefresh();
        return;
      }
      _lastDpr = v.devicePixelRatio;
      _lastViewSize = v.physicalSize;
    }
    _loadDisplays().then((_) => _scheduleRefresh());
  }

  @override
  void onWindowMove() => _scheduleRefresh();

  @override
  void onWindowResize() => _scheduleRefresh();

  @override
  void onWindowMaximize() => _scheduleRefresh();

  @override
  void onWindowUnmaximize() => _scheduleRefresh();

  @override
  void onWindowRestore() => _scheduleRefresh();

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
        final overlapW =
            (winLeftP + winWidthP < rightP ? winLeftP + winWidthP : rightP) -
                (winLeftP > leftP ? winLeftP : leftP);
        final overlapH =
            (winTopP + winHeightP < bottomP ? winTopP + winHeightP : bottomP) -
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
      double? visL, visR;
      if (best != null) {
        visL = (bestLeftP - winLeftP) / dpr;
        visR = (bestRightP - winLeftP) / dpr;
      }
      if (best != null && !maximized) {
        x = titleBarTitleXForScale(
          windowLeftPhysical: winLeftP,
          windowWidthPhysical: winWidthP,
          visibleLeftPhysical: bestLeftP,
          visibleRightPhysical: bestRightP,
          windowScale: dpr,
          titleWidth: _groupWidth,
          margin: TitleBar.titleLeftMargin,
        );
      }
      // 挪位取整且小于 1px 的变化不重建：亚像素抖动只会让标题在
      // 光标下反复进出悬浮区，观感就是跨屏不稳定。
      final rounded = x?.roundToDouble();
      final moved = (rounded == null) != (_titleX == null) ||
          (rounded != null &&
              _titleX != null &&
              (rounded - _titleX!).abs() >= 1);
      final visMoved = visL != _visibleLeft || visR != _visibleRight;
      if (mounted && (moved || maximized != _maximized || visMoved)) {
        setState(() {
          _titleX = rounded;
          _maximized = maximized;
          _visibleLeft = visL;
          _visibleRight = visR;
        });
      }
    } catch (_) {
      // 取不到几何就保持居中，不让标题栏成为故障源。
    } finally {
      _refreshing = false;
      if (_refreshQueued) {
        _refreshQueued = false;
        _scheduleRefresh();
      }
    }
  }

  /// 菜单落点钳制：标题被屏幕边界推到一侧时，菜单不许再死守标题
  /// 居中把一半推出屏幕外（2026-12-29 业主定）。可见范围取当前
  /// 显示器工作区与窗口的交集，换算到布局坐标（除界面比例倍率）。
  double _clampedMenuX(BuildContext context, double desiredX) {
    final uiScale = MediaQuery.devicePixelRatioOf(context) /
        View.of(context).devicePixelRatio;
    final winW = MediaQuery.sizeOf(context).width;
    var left = 0.0;
    var right = winW;
    if (_visibleLeft != null && _visibleRight != null) {
      left = (_visibleLeft! / uiScale).clamp(0.0, winW);
      right = (_visibleRight! / uiScale).clamp(0.0, winW);
    }
    return clampMenuX(
      desiredX: desiredX,
      menuWidth: menuWidth,
      visibleLeft: left,
      visibleRight: right,
    );
  }

  /// 弹标题菜单：优先原生弹出窗口（跨出整个窗口、系统钳进工作区，
  /// 落点不再死守标题居中也不怕被窗口边缘裁）；旧 runner 无通道时
  /// 回退 Flutter MenuAnchor 并钳制落点。[anchor] 是布局坐标的菜单
  /// 左上角，可为负、可超出窗口——原生路径原样换算成客户区物理像素。
  Future<void> _showTitleMenu(MenuController controller, Offset anchor) async {
    if (_nativeMenuOpen || controller.isOpen) return;
    // 原生菜单只 Windows 有；macOS/Linux 直接走窗口内菜单，
    // 不许调通道拿假成功把菜单吞掉。
    if (!Platform.isWindows) {
      controller.open(
          position: Offset(_clampedMenuX(context, anchor.dx), anchor.dy));
      return;
    }
    final uiScale = MediaQuery.devicePixelRatioOf(context) /
        View.of(context).devicePixelRatio;
    final dpr = View.of(context).devicePixelRatio;
    int argb(Color c) => c.toARGB32();
    setState(() => _nativeMenuOpen = true);
    try {
      final action = await _titleMenuChannel.invokeMethod<String>('show', {
        'x': anchor.dx * uiScale * dpr,
        'y': anchor.dy * uiScale * dpr,
        'maximized': _maximized,
        'pinnedMask': _pinnedMask,
        'bg': argb(Pal.bg3),
        'hover': argb(Color.alphaBlend(Pal.veilHover, Pal.bg3)),
        'chip': argb(Pal.bg2),
        // 原生 COLORREF 没有 alpha 通道，带 alpha 的 token 必须先
        // alphaBlend 到菜单底上再传：dangerSurface/line 都是白 alpha，
        // 直传会被原生丢掉 alpha 变纯白——退出图标白底白图看不见、
        // 菜单描边一圈纯白（2026-12-29 实测根源）。
        'dangerChip': argb(Color.alphaBlend(Pal.dangerSurface, Pal.bg3)),
        'text': argb(Pal.text2),
        'hint': argb(Pal.text4),
        'icon': argb(Pal.text3),
        'danger': argb(Pal.danger),
        'line': argb(Color.alphaBlend(Pal.line, Pal.bg3)),
      });
      if (!mounted) return;
      switch (action) {
        case 'toggleMaximize':
          await _toggleMaximize();
        case 'minimize':
          await _minimize();
        case 'pinMaximize':
          _togglePin('maximize');
        case 'pinMinimize':
          _togglePin('minimize');
        case 'pinClose':
          _togglePin('close');
        case 'close':
          await TrayBridge.hide();
        case 'quit':
          await _quitApp();
      }
    } on MissingPluginException {
      // 旧 runner：回退窗口内菜单，落点钳制在可见范围内。
      if (mounted && !controller.isOpen) {
        controller.open(
            position: Offset(_clampedMenuX(context, anchor.dx), anchor.dy));
      }
    } on PlatformException {
      if (mounted && !controller.isOpen) {
        controller.open(
            position: Offset(_clampedMenuX(context, anchor.dx), anchor.dy));
      }
    } finally {
      if (mounted && _nativeMenuOpen) {
        setState(() => _nativeMenuOpen = false);
      }
    }
  }

  void _togglePin(String action) {
    setState(() {
      if (!_pinned.remove(action)) _pinned.add(action);
    });
    lsSet(
        'mediary.titlePins.v1', _pinActions.where(_pinned.contains).join(','));
    _scheduleRefresh();
  }

  // 最小化/最大化维修（2027-01-01 深挖）：window_manager 在 Windows
  // 走 PostMessage(WM_SYSCOMMAND, SC_MINIMIZE/SC_MAXIMIZE)，消息被
  // 吞时 Dart 侧毫无感知、异常全被 catch 吞掉，看起来就是「点了没
  // 反应」。改走自家原生通道直调 ShowWindow（runner 里先补齐
  // WS_MINIMIZEBOX/WS_MAXIMIZEBOX/WS_SYSMENU 样式位再动作），返回
  // 动作后状态；每步 traceLog 留痕，失败才回退 window_manager。
  Future<bool> _nativeWindowAction(String action) async {
    if (!Platform.isWindows) return false;
    try {
      final state =
          await _titleMenuChannel.invokeMethod<String>('windowAction', {
        'action': action,
      });
      traceLog('titlebar $action native -> $state');
      return state != null;
    } catch (e) {
      traceLog('titlebar $action native failed: $e');
      return false;
    }
  }

  Future<void> _minimize() async {
    if (await _nativeWindowAction('minimize')) return;
    try {
      await windowManager.minimize();
      traceLog('titlebar minimize via window_manager ok');
    } catch (e) {
      traceLog('titlebar minimize failed: $e');
    }
  }

  Future<void> _quitApp() async {
    // 退出应用顺手关服务与托盘：先让索引服务自己收尾退出，
    // 再走托盘的 quit（销毁托盘图标、解除关窗拦截、销毁窗口）。
    await LocalService.shutdown();
    await TrayBridge.quit();
  }

  Future<void> _startDragging() async {
    try {
      await windowManager.startDragging();
    } catch (_) {
      // 原生拖动起不来就安静失败，不让未处理异步异常冒泡。
    }
  }

  Future<void> _toggleMaximize() async {
    // 维修（2027-01-01）：动作后主动刷新最大化态——个别平台
    // onWindowMaximize/Unmaximize 不发，图标与菜单文案会停在旧态，
    // 看起来像还原没生效。异常安静吞，不冒泡成未处理异步错误。
    if (!await _nativeWindowAction('toggleMaximize')) {
      try {
        if (await windowManager.isMaximized()) {
          await windowManager.unmaximize();
        } else {
          await windowManager.maximize();
        }
        traceLog('titlebar toggleMaximize via window_manager ok');
      } catch (e) {
        traceLog('titlebar toggleMaximize failed: $e');
      }
    }
    _scheduleRefresh();
  }

  @override
  Widget build(BuildContext context) {
    // 顶边缩放：隐藏系统标题栏后，窗口顶边那条系统缩放边框被
    // Flutter 客户区盖住，鼠标在标题栏顶上拖不动大小（2026-12-30
    // 业主报）。window_manager 的官方解法就是 DragToResizeArea
    // 只开上三边（VirtualWindowFrame 在 Windows 也这么做），
    // 左右/下边系统边框还在，不重复开。最大化时关掉。
    // DragToResizeArea 内部 Column 带 Expanded，高度必须有界，
    // 否则布局直接抛 unbounded（菜单测试实测）。
    return SizedBox(
      height: TitleBar.height,
      child: DragToResizeArea(
        resizeEdgeSize: 8,
        // Linux 无边框全边缩放由 WindowResizeFrame 包整窗；macOS
        // 系统边框还在。只有 Windows 顶边被客户区盖住需补上三边。
        enableResizeEdges: _maximized || !Platform.isWindows
            ? const []
            : const [ResizeEdge.topLeft, ResizeEdge.top, ResizeEdge.topRight],
        child: MenuAnchor(
          style: appMenuStyle(minWidth: menuWidth),
          menuChildren: _menuChildren(),
          builder: (context, controller, child) {
            // 左键点标题栏别的地方关菜单（2026-12-29 业主定）：标题栏本身
            // 是 MenuAnchor 的锚点，点它不算「点外面」，MenuAnchor 不会
            // 自己关。用 Listener 认指针按下（不进手势竞技场）：GestureDetector
            // 的 onTapDown 会被双击识别器压到双击窗口过期才解发，关菜单
            // 就慢半拍。点在标题文字上不走这里，由标题按钮自己开/关，
            // 免得关了又被它重新打开。
            return Listener(
              onPointerDown: (event) {
                final x = event.localPosition.dx;
                final onTitle =
                    x >= _titleLeft && x <= _titleLeft + _groupWidth;
                // 维修（2027-01-01）：按钮/标题在拖动手势子树内，点击带
                // 一点位移就触发 onPanStart→startDragging，原生拖窗把
                // 刚最大化的窗口拖回还原、最小化也被拖动吞掉。按下点在
                // 标题组内就不许父级起拖/双击切换，动作只归按钮自己；
                // 标题文字的拖窗由它自己按阈值起拖（见 _titleButton），
                // 与单击开菜单区分，按钮区仍不拖。
                _downOnGroup = onTitle;
                if (!controller.isOpen) return;
                if (event.buttons != 1) return; // 只认左键
                if (!onTitle) {
                  // 延到帧后关：指针按下派发途中同步拆浮层，命中测试/
                  // 悬浮更新正在进行，异常一次就毒化 MouseTracker。
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && controller.isOpen) controller.close();
                  });
                  WidgetsBinding.instance.scheduleFrame();
                }
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) {
                  if (!_downOnGroup) unawaited(_startDragging());
                },
                onDoubleTap: () {
                  if (!_downOnGroup) unawaited(_toggleMaximize());
                },
                // 整个标题栏右键呼出同一菜单，菜单落在右键处。同样延到
                // 帧后开，不在指针派发途中建浮层。
                onSecondaryTapDown: (details) {
                  final pos = details.localPosition;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) unawaited(_showTitleMenu(controller, pos));
                  });
                  WidgetsBinding.instance.scheduleFrame();
                },
                child: Container(
                  height: TitleBar.height,
                  decoration: BoxDecoration(
                    color: Pal.bg1,
                    border: Border(bottom: BorderSide(color: Pal.line)),
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final centered = (constraints.maxWidth - _groupWidth) / 2;
                      // 界面比例缩放时布局坐标是窗口逻辑坐标除以倍率，
                      // _titleX 按窗口坐标算的，要除回来（倍率 = MediaQuery
                      // dpr / View dpr，main builder 统一缩放留下的比值）。
                      final uiScale = MediaQuery.devicePixelRatioOf(context) /
                          View.of(context).devicePixelRatio;
                      final groupX =
                          _titleX == null ? centered : _titleX! / uiScale;
                      final titleX = groupX +
                          (_leftPins.isEmpty
                              ? 0
                              : _leftWidth + TitleBar.groupGap);
                      _titleLeft = groupX;
                      return Stack(
                        children: [
                          Positioned(
                            left: groupX,
                            top: 0,
                            bottom: 0,
                            width: _groupWidth,
                            child: Row(
                              children: [
                                for (var i = 0; i < _leftPins.length; i++) ...[
                                  if (i > 0)
                                    const SizedBox(width: TitleBar.buttonGap),
                                  _pinnedButton(_leftPins[i]),
                                ],
                                if (_leftPins.isNotEmpty)
                                  const SizedBox(width: TitleBar.groupGap),
                                _titleButton(controller, titleX),
                                if (_rightPins.isNotEmpty)
                                  const SizedBox(width: TitleBar.groupGap),
                                for (var i = 0; i < _rightPins.length; i++) ...[
                                  if (i > 0)
                                    const SizedBox(width: TitleBar.buttonGap),
                                  _pinnedButton(_rightPins[i]),
                                ],
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 菜单排布：图标放小圆角底块里对齐成列，文字后跟一句小字说明
  /// 这项的去向；窗口动作一组，关闭/退出一组，中间细线分隔，
  /// 退出用危险色点出它是真退出。
  List<Widget> _menuChildren() {
    // 每一项最右边一颗置出按钮（2027-01-01 业主定）：点它逐项把
    // 该动作置出到标题栏/收起，菜单项本身不消失，纯增加快捷方式。
    // 置出图标只用一个箭头（2027-01-01 业主定）：方向暗示置出后居左
    // 还是居右——最小化/最大化左箭头，关闭右箭头；已置出靠底色/色区分。
    Widget pin(String action, String label, {required bool left}) {
      final pinned = _pinned.contains(action);
      return Tooltip(
        message: pinned ? '收起$label按钮' : '置出$label按钮',
        child: Semantics(
          button: true,
          label: pinned ? '收起$label' : '置出$label',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _togglePin(action),
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: pinned ? Pal.accentSoft : Pal.bg2,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Icon(
                left ? Icons.arrow_back : Icons.arrow_forward,
                size: 13,
                color: pinned ? Pal.accent : Pal.text3,
              ),
            ),
          ),
        ),
      );
    }

    Widget trailing(String action, String label, bool left,
            [String? hint]) =>
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hint != null) ...[
              Text(hint, style: TextStyle(fontSize: 11, color: Pal.text4)),
              const SizedBox(width: 8),
            ],
            pin(action, label, left: left),
          ],
        );

    return [
      appMenuItem(
        icon: _maximized ? Icons.filter_none : Icons.crop_square,
        label: _maximized ? '还原' : '最大化',
        width: 200,
        trailing: trailing('maximize', _maximized ? '还原' : '最大化', true),
        onPressed: _toggleMaximize,
      ),
      appMenuItem(
        icon: Icons.horizontal_rule,
        label: '最小化',
        width: 200,
        trailing: trailing('minimize', '最小化', true),
        onPressed: () => unawaited(_minimize()),
      ),
      appMenuDivider(),
      appMenuItem(
        icon: Icons.close,
        label: '关闭窗口',
        width: 200,
        trailing: trailing('close', '关闭窗口', false, '收进托盘'),
        onPressed: () => TrayBridge.hide(),
      ),
      appMenuItem(
        // 退出用 logout（门+箭头）不用电源：电源读起来像关机，
        // 这里是退出应用（2026-12-30 业主定改）。
        icon: Icons.logout,
        label: '退出应用',
        danger: true,
        width: 200,
        trailing: Text('关服务与托盘',
            style: TextStyle(fontSize: 11, color: Pal.text4)),
        onPressed: _quitApp,
      ),
    ];
  }

  /// 置出的圆形快捷按钮：动作与菜单项同一份，菜单项不因置出消失。
  Widget _pinnedButton(String action) {
    return switch (action) {
      'minimize' => _circleButton(
          icon: Icons.horizontal_rule,
          label: '最小化',
          onPressed: widget.onMinimize ?? () => unawaited(_minimize()),
        ),
      'maximize' => _circleButton(
          icon: _maximized ? Icons.filter_none : Icons.crop_square,
          label: _maximized ? '还原' : '最大化',
          onPressed:
              widget.onToggleMaximize ?? () => unawaited(_toggleMaximize()),
        ),
      _ => _circleButton(
          icon: Icons.close,
          label: '关闭窗口',
          onPressed: widget.onClose ?? () => TrayBridge.hide(),
        ),
    };
  }

  /// 圆形窗口按钮：主题暗灰底（Pal.bg3）、图标居中、悬浮底色浮起
  /// 一档（Pal.bg4）图标变亮。用 Listener 认按下即触发，与标题按钮
  /// 同理避开父级双击识别器延迟；不建浮层，无 MouseTracker 风险。
  Widget _circleButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    bool danger = false,
  }) {
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child:
            _CircleButtonFace(icon: icon, onPressed: onPressed, danger: danger),
      ),
    );
  }

  /// 标题文字本身就是操作按钮（无箭头）：悬浮时底色浮起、文字变亮。
  /// 标题区域本身可拖拽（2027-01-01 业主定）：左键按下先记落点，
  /// 位移超 [TitleBar.dragThreshold] 算拖窗（起拖后不再开菜单），
  /// 位移内松手算单击、在标题下方开/关窗口操作菜单。开合延到帧后
  /// （不在派发途中建/拆浮层，防 MouseTracker 毒化）。
  Widget _titleButton(MenuController controller, double titleX) {
    final active = _hover || controller.isOpen || _nativeMenuOpen;
    Offset? downAt;
    var dragging = false;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (mounted && !_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (mounted && _hover) setState(() => _hover = false);
      },
      child: Listener(
        onPointerDown: (event) {
          if (event.buttons != 1) return;
          downAt = event.position;
          dragging = false;
        },
        onPointerMove: (event) {
          if (downAt == null || dragging) return;
          if ((event.position - downAt!).distance <= TitleBar.dragThreshold) {
            return;
          }
          dragging = true;
          // 起拖归标题自己，父级 GestureDetector 已被 _downOnGroup
          // 挡住不会重复起拖；按钮区不进这里，点击不被拖窗吞。
          if (widget.onTitleDragStart != null) {
            widget.onTitleDragStart!();
          } else {
            unawaited(_startDragging());
          }
        },
        onPointerUp: (event) {
          final wasDragging = dragging;
          downAt = null;
          dragging = false;
          if (wasDragging) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (controller.isOpen) {
              controller.close();
            } else {
              unawaited(_showTitleMenu(
                controller,
                Offset(
                  titleX + TitleBar.titleWidth / 2 - menuWidth / 2,
                  TitleBar.height,
                ),
              ));
            }
          });
          WidgetsBinding.instance.scheduleFrame();
        },
        onPointerCancel: (_) {
          downAt = null;
          dragging = false;
        },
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

/// 圆形按钮面：悬浮态自持，setState 只重建这一颗圆，不连带标题栏。
class _CircleButtonFace extends StatefulWidget {
  const _CircleButtonFace(
      {required this.icon, required this.onPressed, this.danger = false});
  final IconData icon;
  final VoidCallback onPressed;
  final bool danger;
  @override
  State<_CircleButtonFace> createState() => _CircleButtonFaceState();
}

class _CircleButtonFaceState extends State<_CircleButtonFace> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (mounted && !_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (mounted && _hover) setState(() => _hover = false);
      },
      child: Listener(
        onPointerDown: (event) {
          if (event.buttons != 1) return;
          widget.onPressed();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: TitleBar.buttonSize,
          height: TitleBar.buttonSize,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            // 主题暗灰：bg3 常态、bg4 悬浮，圆形似红绿灯但不借其色。
            color: _hover ? Pal.bg4 : Pal.bg3,
            shape: BoxShape.circle,
          ),
          child: Icon(
            widget.icon,
            size: 13,
            color: widget.danger ? Pal.danger : (_hover ? Pal.text : Pal.text3),
          ),
        ),
      ),
    );
  }
}

/// Linux 去系统栏（gtk_window_set_decorated(false)）后四边系统
/// 缩放边框全没，须自绘全边缩放框包整窗；Windows/macOS 系统
/// 边框还在（Windows 顶边由 TitleBar 补），原样返回。
class WindowResizeFrame extends StatelessWidget {
  const WindowResizeFrame({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (kIsWeb || !Platform.isLinux) return child;
    return DragToResizeArea(resizeEdgeSize: 8, child: child);
  }
}
