// MED-IARY CONTRACT
// 职责：Shell：三栏骨架、键盘与滚轮闸门
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Shell：三栏骨架、键盘与滚轮闸门
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

/// 底部常驻 chrome 的两档高度。
///
/// 提示（Toast / 询问卡）只允许出现在这两条**之上**，不允许压在上面：
/// 以前 Toast 写死 `bottom: 26`，正好盖住 28 高的状态栏；询问卡又用
/// 「有 Toast 就 74、没有就 22」这种手算偏移，两块提示互相叠。高度写在这里
/// 一次，[StatusBar]、[_SelectionBar] 和提示通道都读同一个数，改一处三处同步。
const double kStatusBarHeight = 28;

/// 状态栏那行等宽数字的字号与行高倍数（和 [StatusBar] 里 `numStyle` 同源）。
const double kStatusBarFontSize = 10;
const double kStatusBarLineHeight = 1.4;

/// 状态栏的上下留白：1× 字号时 (28 - 14) / 2。
const double kStatusBarPadY =
    (kStatusBarHeight - kStatusBarFontSize * kStatusBarLineHeight) / 2;

/// 状态栏的**实际**高度：字号放大时跟着行盒长高。
///
/// 以前到处用常数 28 当高度，字号一到 200% 行盒就有 28 高，字的下半截
/// 正好被盒子裁掉（截图里「已匹配 …」只剩上半截）。高度只有这一个出处：
/// 状态栏自己、以及提示通道要避开的底边，都读它。
double statusBarHeightOf(BuildContext context) {
  final lineBox = MediaQuery.textScalerOf(context).scale(kStatusBarFontSize) *
      kStatusBarLineHeight;
  final h = lineBox + kStatusBarPadY * 2;
  return h > kStatusBarHeight ? h : kStatusBarHeight;
}

/// 提示通道的右边距与最大宽度。
///
/// 一屏只留一条通道：右下角、贴着底部 chrome 上沿。不居中——居中会横着压
/// 住内容区的正中间，而多数操作发生在内容区；靠右至少和工具栏、信息面板在
/// 同一侧，眼睛不用横跳。
const double kNoticeMaxWidth = 480;

class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.lib,
    required this.thumbs,
    this.initialFile,
  });
  final Library lib;
  final ThumbEngine thumbs;

  /// 启动参数里要打开的文件（绝对路径）。由 `main` 从命令行拿到后传进来，
  /// 为空表示普通启动。见 [_ShellState.openPath]。
  final String? initialFile;

  /// 取证钩子：见 [_ShellState.initState]。
  static void Function()? debugOpenFirstVideo;

  /// 全量回归用：按类型打开第一条预览（image / audio / pdf / html / doc）。
  static void Function(String kind)? debugOpenFirstKind;

  /// 全量回归用：展开侧栏（默认是窄图标条，截图看不到「设备」区的盘符文字）。
  static void Function()? debugExpandSidebar;

  /// 全量回归用：折回窄图标条。展开是默认态，没有这条就没法把「56 宽的
  /// 图标条 + 选中左缘那一条」也拍进报告。
  static void Function()? debugCollapseSidebar;

  /// 全量回归用：关掉预览（预览是模态层，不关掉后面的 page= 切页看不到）。
  static void Function()? debugClosePreview;

  /// 全量回归用：把文字真的写进搜索框。
  ///
  /// `search=` 只改查询、不动输入框；要量「输入文字的墨迹在不在壳的几何中线
  /// 上」就必须让文字真的画在框里（placeholder 与已输入两种情况墨迹不同）。
  static void Function(String text)? debugSetSearchText;

  /// 全量回归用：在预览里连按 N 次「下一张」。U1「预览连切」这条案例靠它。
  static void Function(int n)? debugStepPreview;

  /// 取图用：按文件名片段打开预览（索引里的第一张命中）。
  ///
  /// 回归通道只能「打开某类里的第一张」，而第一张随截图/新文件变化；
  /// 要对着同一张图做改前改后对比时，需要一个确定的入口。
  static void Function(String name)? debugOpenNamed;

  /// 取图用：展开 / 收起信息面板。
  ///
  /// 面板开合是跨会话偏好，回归脚本没法靠注入鼠标点工具栏那颗开关
  /// （坐标会随 DPI 与侧栏形态漂移），所以留一条只改内存与偏好的通道。
  static void Function(bool open)? debugSetInspector;

  /// 取图用：把信息面板设成某个宽度（264 / 560）。
  ///
  /// 宽度同样要拖把手才改得了，坐标会漂；这条通道只改内存与偏好。
  static void Function(double w)? debugSetInspectorWidth;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final FocusNode _rootFocus = FocusNode();
  final TableSelectionController _tableSelection = TableSelectionController();

  /// 信息面板现在是一个**常驻可收起的右侧栏**（占位挤压内容），不再是浮层：
  /// 展开时点文件就把详情送进来，收起后点文件只改选中态，不会自己弹出来。
  bool _showInspector = false;

  /// 面板宽度：用户可拖。默认 312，夹在 [min, max] 之间，并且不超过窗口
  /// 可用宽度的一半——把图库挤到只剩两列的三栏布局不算「宽」，算坏。
  double _inspectorW = kInspectorDefaultW;
  static const double kInspectorDefaultW = 312;
  /// 最小宽按内容需求算账（2026-12-31 只读区乱排后重定）：
  /// 左边距 20 + 右边距 34（原边距 20 + 小滚动条热区 14，内容左推占位）
  /// + 只读卡左右内距 24 + 标签栏 64 + 标签值间距 10 + 值栏 128
  /// （值栏下限 120 再留 8 呼吸）= 280。旧值 264 是滚动条占位左推
  /// 之前的账：左推 14 后卡内只剩 186 < 64+10+120，两列塌成上下
  /// 堆叠。字号放大时标签栏跟着涨、值栏不够会退上下堆叠——堆叠
  /// 左对齐不乱（见 file_panel 只读卡），不靠继续放大下限硬撑。
  static const double kInspectorMinW = 280;
  static const double kInspectorMaxW = 560;

  /// 拖动中的「虚拟边」：null = 没在拖。
  ///
  /// 拖动期间面板宽度**不动**——面板和图库都不重排，只让这根高亮条跟着指针走，
  /// 松手才一次性落位。逐帧改宽度会把整棵 Shell 重建一遍、面板内容重排一遍：
  /// 线追不上手，面板里的缩略图还会被一帧帧放大。
  final ValueNotifier<double?> _inspectorGhost = ValueNotifier<double?>(null);

  /// 侧栏双形态：展开（236）/ 折叠（56，只剩图标）。
  ///
  /// 折叠宽度 60 → 56（2026-12-07，照 Figma 的 `--rail-width`）：56 = 32 的
  /// 图标钮 + 左右各 12 的留边，四边等距；60 是「32 的钮 + 随便留点」。
  bool _sidebarCollapsed = false;

  /// 窄逻辑宽自动收栏时，手动展开只作窗口内抽屉，不挤主区。
  bool _sidebarOverlayOpen = false;
  double _sidebarWidth = kSidebarDefaultW;
  static const double kSidebarDefaultW = 272;
  // 顶行收紧后（2026-12-31）最小宽 260→236：更新区仍够放状态文案。
  static const double kSidebarMinW = 236;
  static const double kSidebarMaxW = 420;

  /// 左栏拖动中的虚拟边：与右栏同一套，拖动只画高亮线、不挤压文件
  /// 板块，松手才一次性落位。逐帧改宽会让文件板块每帧重排列数，
  /// 反应迟缓正是这么来的。
  final ValueNotifier<double?> _sidebarGhost = ValueNotifier<double?>(null);

  /// 拖动落位不走宽度动画：松手即应用；折叠/展开才动画。
  bool _sidebarInstant = false;

  void _commitSidebarW(double w) {
    setState(() {
      _sidebarInstant = true;
      _sidebarWidth = w.clamp(kSidebarMinW, kSidebarMaxW);
    });
    lsSet('mediary.ui.sidebar.w', _sidebarWidth.round().toString());
  }

  /// 预览的开关与翻页只改这个 notifier。
  ///
  /// 以前是 `setState(_previewOpen = ...)`：关一次蒙板要把整个 shell（侧栏、
  /// 工具栏、整面图库）重建一遍，翻一张图也要。现在预览层自己订阅这一个值，
  /// 开关/翻页时图库那棵树完全不动——关闭不再"卡一下"，左右翻页也不再连带
  /// 重建几千个卡片 widget。
  final ValueNotifier<PreviewSession?> _preview =
      ValueNotifier<PreviewSession?>(null);
  bool get _previewOpen => _preview.value != null;

  /// 当前那份焦点租约。预览开着就一直握着——它在的时候，卡片缩略图与后台
  /// 重活不再新开，构视图的让出间隔从 1ms 拉到 24ms。
  FocusHandle? _focus;

  /// 最近一次关预览的时间。
  ///
  /// 连按两下空格会「开—关—开」，中间那一开一关用户根本没想表达，看到的是
  /// 闪一下。所以关掉之后 200ms 内不再响应重开，让那一下安静地作废。
  DateTime _closedAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _reopenGuard = Duration(milliseconds: 200);

  /// 打开这次预览时列表有没有整理完。翻页不变，关掉重开才重算。
  bool _previewPartial = false;

  /// 这次预览的条目是「从系统递进来的、索引里还没有的」那一个。
  ///
  /// 这种事只发生在「打开方式」这条路上：文件可能比索引先到（刚下载完、
  /// 在还没扫过的盘上）。这种会话没有上下文列表，也不能因为「库里查不到」
  /// 就被 [_onLibraryChanged] 关掉——索引落定后由 [_adoptIndexedPreview]
  /// 换成正常会话。
  bool _previewPinned = false;

  /// 预览已经盖住图库：把图库从绘制树里摘掉。
  ///
  /// 预览是一层不透明的全屏内容，后面的图库一帧都看不见，但合成器仍然每帧
  /// 把那一屏卡片图层合成一遍。实测预览开着时每帧光栅 9–25ms、帧总长
  /// 14–23ms，S3/S7（预览反复开关、连续打开预览）的掉帧整片都落在这里。
  /// 入场那 120ms 是淡入，那时还要看得见图库，所以淡入结束后（180ms）
  /// 才摘；关闭时第一帧就装回去（`Opacity(0)` 不绘制子树，但保留布局与
  /// 状态，所以滚动位置、卡片状态都不受影响）。
  bool _galleryCovered = false;

  /// 视频输出纹理的预热只付一次；预热块本身只在非视频灯箱里短暂挂载。
  bool _videoWarmed = false;
  String? _warmVideoPath;
  Timer? _warmTimer;

  void _cancelVideoWarmup() {
    _warmTimer?.cancel();
    _warmTimer = null;
    if (_warmVideoPath != null && mounted) {
      setState(() => _warmVideoPath = null);
    }
  }

  void _scheduleVideoWarmup() {
    if (_videoWarmed || _warmVideoPath != null) return;
    _warmTimer?.cancel();
    // 等灯箱打开稳定后再做：既不在启动时和首屏抢资源，也不撞外部截图的
    // 快门。runner 另外会等 VWARM end，双重错开而不是靠运气。
    _warmTimer = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted || _videoWarmed || _warmVideoPath != null) return;
      final session = _preview.value;
      if (session == null || session.item.kind == MediaKind.video) return;
      for (final item in widget.lib.items) {
        final path = item.absPath;
        // 预热是后台行为，不拿 mov 赌原生解码（2026-12-28 解析 mov
        // 闪退），隔离名单里的更不碰；只挑 mp4/m4v 付纹理成本。
        if (item.kind == MediaKind.video &&
            path != null &&
            path.isNotEmpty &&
            (item.ext == 'mp4' || item.ext == 'm4v') &&
            !videoQuarantined(path)) {
          setState(() => _warmVideoPath = path);
          return;
        }
      }
    });
  }

  void _onPreviewToggle() {
    final session = _preview.value;
    if (session == null || session.item.kind == MediaKind.video) {
      // 用户要看视频了，解码器立即还给真正的预览；预热没做完就下次再做。
      _cancelVideoWarmup();
    } else {
      _scheduleVideoWarmup();
    }
    final open = session != null;
    if (!open) {
      if (_galleryCovered) setState(() => _galleryCovered = false);
      return;
    }
    if (_galleryCovered) return;
    Future<void>.delayed(const Duration(milliseconds: 180), () {
      if (!mounted || _preview.value == null || _galleryCovered) return;
      setState(() => _galleryCovered = true);
    });
  }

  /// 上一帧的窗口尺寸。只用来判断「窗口正在被拖着改大小」。
  static Size _lastSize = Size.zero;

  String? _toast;
  Timer? _toastTimer;
  Timer? _offerTimer;

  @override
  void initState() {
    super.initState();
    // 首页空态 / 设置页 / 文件夹视图都要能拉起同一个「添加存储源」对话框。
    widget.lib.onAddStorageSource = _addStorageSourceDialog;
    // 取证通道：外部写一行 `openvideo` 就能把预览打到第一条视频上，
    // 不必注入鼠标点击（PostMessage 点击在本机坐标漂移，点不准卡片）。
    if (traceEnabled) {
      void openFirst(bool Function(MediaItem) test, String tag) {
        final list = widget.lib.filteredForSelection();
        for (var i = 0; i < list.length; i++) {
          if (test(list[i])) {
            _openPreview(list[i]);
            traceLog('DBG open $tag ${list[i].name} idx=$i of ${list.length}');
            return;
          }
        }
        // 当前视图里没有，就去全量条目里找一次：这类文件可能只是被「设置 →
        // 文件类型」隐藏了（html 就常被隐藏），视图里根本不会铺开，但回归
        // 通道要能把每一类预览都打开一次——否则 D10-HTML 拍到的是网格，
        // 与 C8/D11 撞图，A7 直接红。
        for (final item in widget.lib.items) {
          if (test(item)) {
            _openPreview(item);
            traceLog('DBG open $tag ${item.name} (全量条目命中，视图内不可见)');
            return;
          }
        }
        traceLog('DBG open $tag: none in ${list.length} items');
      }

      Shell.debugOpenFirstVideo =
          () => openFirst((i) => i.kind == MediaKind.video, 'video');
      // 全量回归要能从外面把每一类预览都打开一次：图片 / 音频 / PDF / HTML。
      Shell.debugOpenFirstKind = (kind) {
        switch (kind) {
          case 'image':
            openFirst((i) => i.kind == MediaKind.image, 'image');
          case 'audio':
            openFirst((i) => i.kind == MediaKind.audio, 'audio');
          case 'pdf':
            openFirst((i) => i.isPdf, 'pdf');
          case 'html':
            openFirst((i) => i.kind == MediaKind.html, 'html');
          case 'doc':
            openFirst(
                (i) =>
                    i.kind == MediaKind.text ||
                    i.kind == MediaKind.markdown ||
                    i.kind == MediaKind.code,
                'doc');
          default:
            traceLog('DBG open kind=$kind unknown');
        }
      };
      Shell.debugExpandSidebar = () {
        if (_sidebarCollapsed) setState(() => _sidebarCollapsed = false);
        traceLog('DBG sidebar expanded');
      };
      Shell.debugCollapseSidebar = () {
        if (!_sidebarCollapsed) setState(() => _sidebarCollapsed = true);
        traceLog('DBG sidebar collapsed');
      };
      Shell.debugClosePreview = () {
        _closePreview();
        traceLog('DBG preview closed');
      };
      Shell.debugSetSearchText = (String text) {
        _searchCtrl.text = text;
        _searchCtrl.selection = TextSelection.collapsed(offset: text.length);
        widget.lib.setQuery(text);
        traceLog('DBG searchtext len=${text.length}');
      };
      Shell.debugStepPreview = (int n) {
        // 连按「下一张」：U1 这条案例要的就是「上一张还在取，下一张已经来了」。
        for (var i = 0; i < n; i++) {
          _stepPreview(1);
        }
        final s = _preview.value;
        traceLog('DBG step n=$n at=${s?.index ?? -1}/${s?.list.length ?? 0} '
            'partial=${_previewPartial ? 1 : 0} busy=${TaskScheduler.instance.focusBusy}');
      };
      Shell.debugSetInspector = (bool open) {
        if (_showInspector != open) setState(() => _showInspector = open);
        lsSet('mediary.ui.inspector', open ? 'open' : 'closed');
        traceLog('DBG inspector open=${open ? 1 : 0}');
      };
      Shell.debugOpenNamed = (String q) {
        for (final item in widget.lib.items) {
          if (item.name.contains(q)) {
            _openPreview(item);
            traceLog('DBG opennamed $q -> ${item.name}');
            return;
          }
        }
        traceLog('DBG opennamed $q: none');
      };
      Shell.debugSetInspectorWidth = (double w) {
        _commitInspectorW(w.clamp(kInspectorMinW, kInspectorMaxW));
        traceLog('DBG inspectorw w=${_inspectorW.round()}');
      };
    }
    // 系统「打开方式 / 双击文件」进来：路径由 `main` 从命令行取到。
    // 放到首帧之后，免得预览入场和首屏骨架抢同一段启动时间。
    final initial = widget.initialFile;
    if (initial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(openPath(initial));
      });
    }
    // 已经在运行时又来一次「打开方式」：原生 runner 拦下第二实例，把这个
    // 路径通过托盘通道递过来（见 `windows/runner/flutter_window.cpp`）。
    // 先取一次暂存的：第二实例可能在 Dart 挂上处理器之前就到了。
    TrayBridge.onOpenPath = (path) => openPath(path);
    unawaited(TrayBridge.takePendingPath().then((path) {
      if (!mounted || path == null || path.isEmpty) return;
      unawaited(openPath(path));
    }));
    // 侧栏形态是个跨会话的偏好：折叠过一次的人通常想一直折叠。
    // v2：默认改成窄条（只剩图标的一条）。默认值变了就得换键，
    // 否则老存档里的 'expanded' 会把它顶回去，用户以为没改。
    final saved = lsGet('mediary.ui.v2');
    _sidebarCollapsed = saved == null || saved == 'collapsed';
    // 面板开合也是跨会话的形态偏好：收起来的人下次不该又被推回来。
    _showInspector = lsGet('mediary.ui.inspector') == 'open';
    // 宽度也是跨会话偏好。旧版本没这个键，就落回默认 312，不写回存储。
    final savedW = double.tryParse(lsGet('mediary.ui.inspector.w') ?? '');
    if (savedW != null && savedW.isFinite) {
      _inspectorW = savedW.clamp(kInspectorMinW, kInspectorMaxW);
    }
    final savedSidebarW = double.tryParse(lsGet('mediary.ui.sidebar.w') ?? '');
    if (savedSidebarW != null && savedSidebarW.isFinite) {
      _sidebarWidth = savedSidebarW.clamp(kSidebarMinW, kSidebarMaxW);
    }
    widget.lib.addListener(_onLibraryChanged);
    _preview.addListener(_onPreviewToggle);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  @override
  void dispose() {
    if (widget.lib.onAddStorageSource == _addStorageSourceDialog) {
      widget.lib.onAddStorageSource = null;
    }
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    widget.lib.removeListener(_onLibraryChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _rootFocus.dispose();
    _toastTimer?.cancel();
    _offerTimer?.cancel();
    _warmTimer?.cancel();
    _preview.removeListener(_onPreviewToggle);
    _preview.dispose();
    _inspectorGhost.dispose();
    _sidebarGhost.dispose();
    _tableSelection.dispose();
    super.dispose();
  }

  void _onLibraryChanged() {
    if (!mounted) return;
    final messages = widget.lib.takeToasts();
    if (messages.isNotEmpty) _showToast(messages.last);
    // 询问卡出现后 15 秒自动收走：它默认只降权，不回答也不影响使用，
    // 没必要一直压在内容上。
    if (widget.lib.attentionOfferVisible) {
      _offerTimer ??= Timer(const Duration(seconds: 15), () {
        _offerTimer = null;
        widget.lib.dismissAttentionOffer();
      });
    } else {
      _offerTimer?.cancel();
      _offerTimer = null;
    }
    if (!_searchFocus.hasFocus && _searchCtrl.text != widget.lib.query) {
      _searchCtrl.text = widget.lib.query;
      _searchCtrl.selection =
          TextSelection.collapsed(offset: _searchCtrl.text.length);
    }
    final session = _preview.value;
    if (session != null && session.list.isNotEmpty) {
      final stillValid = widget.lib.items.any((i) => i.id == session.item.id);
      if (!stillValid) {
        // 从系统「打开方式」进来的条目可能比索引先到：索引一落定就换成正常
        // 会话，在那之前保持开着——不能因为「库里暂时还没有」就把用户刚
        // 打开的文件关掉。
        if (_previewPinned) {
          _adoptIndexedPreview(session);
        } else {
          _closePreview();
        }
      }
    }
    _scheduleRepaint();
  }

  /// Background scanning notifies in bursts. Rebuilding the whole shell on
  /// every notification was a second major jank source, so repaints are
  /// coalesced to at most one per frame.
  bool _repaintQueued = false;
  void _scheduleRepaint() {
    if (_repaintQueued || !mounted) return;
    _repaintQueued = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _repaintQueued = false;
      if (mounted) setState(() {});
    });
  }

  void _showToast(String message) {
    _toastTimer?.cancel();
    setState(() => _toast = message);
    _toastTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  void _openPreview(MediaItem item) {
    // 这一段全在 UI isolate 上同步跑（找下标、标已看、建会话）。它要是花掉
    // 几十毫秒，下一帧的 `wait` 就会正好长这么多——记个名字好对账。
    traceSpan('pvOpen', () {
      _openPreviewSync(item);
    });
  }

  /// 打开一个「从系统递进来的文件路径」。
  ///
  /// 走的就是卡片点击那条 [_openPreview]：预览层只有一套，这里只决定条目从
  /// 哪来。索引里有这个文件就用索引条目（能左右翻页、元数据齐全）；索引里还
  /// 没有（刚下载完 / 盘还没扫过）就用磁盘上的这一个现场拼一条，能看，只是
  /// 没有上下文列表。
  Future<void> openPath(String raw) async {
    if (raw.isEmpty) return;
    final normalized = raw.replaceAll('\\', '/');
    MediaItem? item;
    for (final candidate in widget.lib.items) {
      final abs = candidate.absPath;
      if (abs != null && abs.replaceAll('\\', '/') == normalized) {
        item = candidate;
        break;
      }
    }
    final pinned = item == null;
    if (item == null) {
      final file = await localFileAt(raw);
      if (file == null) return;
      final slash = normalized.lastIndexOf('/');
      item = MediaItem(
        sourceId: Library.localSourceId,
        rel: normalized,
        name: file.name,
        dir: slash > 0 ? normalized.substring(0, slash) : '',
        kind: kindForName(file.name),
        size: file.size,
        modified: file.lastModified,
        createdAt: file.lastModified,
        // absPath 给视频 / PDF 直接交给解码器；file 给图片 / 文本按字节读。
        // 两条都不经过索引服务，所以「还没入索引」也能看。
        absPath: raw,
        file: file,
      );
    }
    if (!mounted) return;
    _previewPinned = pinned;
    _openPreview(item);
  }

  /// 索引落定后，把「还没入索引时打开的那一条」换成正常会话。
  ///
  /// 找不到就什么都不做：文件可能确实不在索引范围里（比如在系统目录），
  /// 那时保持当前这张能看的状态就行，不该把用户刚打开的东西关掉。
  void _adoptIndexedPreview(PreviewSession session) {
    MediaItem? hit;
    for (final candidate in widget.lib.items) {
      if (candidate.id == session.item.id) {
        hit = candidate;
        break;
      }
    }
    if (hit == null) return;
    _previewPinned = false;
    final list = widget.lib.filteredForSelection();
    final index = widget.lib.indexOfInView(hit);
    widget.lib.markViewed(hit);
    if (index < 0) return;
    _preview.value = PreviewSession(list: list, index: index);
  }

  /// 云端占位打开：先明示取回（进度+取消），取回成功才进影幕；
  /// 失败按结构化错误码提示，不假装本地打开（设计文档 §4）。
  Future<void> _fetchThenOpen(MediaItem item) async {
    final token = CloudCancelToken();
    final progress = ValueNotifier<(int, int)>((0, -1));
    var dialogOpen = true;
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: Text('正在从云端拉取',
            style: TextStyle(fontSize: 15, color: Pal.text)),
        content: ValueListenableBuilder<(int, int)>(
          valueListenable: progress,
          builder: (ctx, p, child) {
            final (received, total) = p;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Tx.body2),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: total > 0 ? received / total : null,
                  color: Pal.accent,
                  backgroundColor: Pal.line,
                ),
                const SizedBox(height: 6),
                Text(
                  total > 0
                      ? '${(received / 1024).toStringAsFixed(0)} / '
                          '${(total / 1024).toStringAsFixed(0)} KB'
                      : '${(received / 1024).toStringAsFixed(0)} KB',
                  style: Tx.faint,
                ),
              ],
            );
          },
        ),
        actions: [
          TextButton(
            onPressed: () => token.cancel(),
            child: const Text('取消'),
          ),
        ],
      ),
    ).whenComplete(() => dialogOpen = false));
    try {
      await widget.lib.fetchCloudItem(
        item,
        cancelToken: token,
        onProgress: (received, total) => progress.value = (received, total),
      );
      if (dialogOpen && mounted) Navigator.pop(context);
      if (mounted) _openPreviewSync(item);
    } on MediaryError catch (e) {
      if (dialogOpen && mounted) Navigator.pop(context);
      widget.lib.toast(e.message);
    } finally {
      progress.dispose();
    }
  }

  void _openPreviewSync(MediaItem item) {
    // 云端占位且内容还没取回：先取回再打开，不进空影幕。
    if (item.cloudPlaceholder && item.demoBytes == null) {
      unawaited(_fetchThenOpen(item));
      return;
    }
    // 连按空格 / 连点两下：关掉之后 200ms 内不重开，让那一下安静作废。
    // 不这么做的话，开—关—开会在灯箱上闪一下，像卡了一下。
    if (DateTime.now().difference(_closedAt) < _reopenGuard) return;
    // 预览要走“当前页完整结果”，而不是已展开的那一段，否则翻到末尾就断了。
    final list = widget.lib.filteredForSelection();
    final index = widget.lib.indexOfInView(item);
    // 条目不在当前视图里（比如 html 被「设置 → 文件类型」隐藏、或从全量条目里
    // 打开）时不能静默不打开：退化成单张会话，能看，只是不能翻页。
    final session = index < 0
        ? PreviewSession(list: [item], index: 0)
        : PreviewSession(list: list, index: index);
    widget.lib.markViewed(item);
    // 宣布焦点：此刻只有这一张图对用户有意义。构视图会从 1ms 让出拉到 24ms，
    // 卡片缩略图与后台重活不再新开 —— 用户按「下一张」时等的是这张图自己。
    _focus?.end();
    _focus = TaskScheduler.instance.beginFocus('preview');
    _previewPartial = widget.lib.previewPartial;
    _preview.value = session;
    // 队列是应用级的：打开音频 / 视频只把这一条纳进队列（不把同视图
    // 全部塞进来）；已在队列里则只跟随当前位，保留用户已建的队列。
    if (item.kind == MediaKind.audio || item.kind == MediaKind.video) {
      PlayQueue.i.seedOne(item);
    }
    _rootFocus.requestFocus();
  }

  void _closePreview() => traceCalc('pvClose', () {
        if (_preview.value == null) return;
        _closedAt = DateTime.now();
        _previewPinned = false;
        _preview.value = null;
        if (traceEnabled) {
          traceLog('PVMEM stage=close rss=${rssMB().toStringAsFixed(1)}');
        }
        _focus?.end();
        _focus = null;
        // 闸门开了：把预览期间攒下的卡片图重新放行。
        ThumbPace.reset();
        // 焦点期 request() 直接回了 deferred 占位（不排队），在屏卡片不会自己
        // 重来。这条信号正是它们等的那个"可以出图了"。
        ThumbEngine.scrollSignal.value++;
        _rootFocus.requestFocus();
      });

  /// 回退（三个入口共用）：灯箱 → 搜索 → 上一页。
  ///
  /// 顺序就是用户的撤销直觉：先关掉盖在最上面的灯箱，再退掉搜索，
  /// 最后才退页面。没有可退的东西时什么也不做，不弹提示。
  void _goBack() {
    if (_preview.value != null) {
      _closePreview();
      return;
    }
    widget.lib.goBack();
  }

  /// 灯箱右栏的「关联内容」：就地换当前文件，不关闭灯箱。
  ///
  /// 目标就在当前胶片条里时只改下标；不在（被当前视图筛掉、或从别处跳来）
  /// 就按它重开一次会话——灯箱仍开着，胶片条换成当前视图并停在它身上。
  void _switchPreviewItem(MediaItem item) {
    final s = _preview.value;
    if (s == null) return;
    final i = s.list.indexWhere((e) => e.id == item.id);
    if (i >= 0) {
      _preview.value = s.at(i);
      // 队列的「当前」跟着灯箱走：在灯箱里翻到别的一首，底栏显示的那条也要换。
      PlayQueue.i.follow(item);
      widget.lib.markViewed(item);
      return;
    }
    _openPreviewSync(item);
  }

  void _stepPreview(int delta) => traceCalc('pvStep', () {
        final s = _preview.value;
        if (s == null) return;
        final next = s.index + delta;
        if (next < 0 || next >= s.list.length) return;
        // 新的一张重新领一份焦点：上一张的租约作废，排队中的取字节插到队首。
        _focus?.end();
        _focus = TaskScheduler.instance.beginFocus('preview');
        TaskScheduler.instance.noteInteraction();
        _preview.value = s.at(next);
        PlayQueue.i.follow(s.list[next]);
        widget.lib.markViewed(s.list[next]);
      });

  bool _onHardwareKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final key = event.logicalKey;

    if (_previewOpen) {
      if (key == LogicalKeyboardKey.escape) {
        // 应用内全屏中 Esc 先退出全屏，不关影幕。
        if (PreviewOverlay.onEscapeKey?.call() ?? false) return true;
        _closePreview();
        return true;
      }
      // 文档放映中翻页键先翻页（方向键/空格/PageUp/PageDown/
      // Home/End），没在放映才切文件。
      if (PreviewOverlay.onPageKey?.call(key) ?? false) return true;
      // Alt+← 先退影幕内同目录/相似跳转来路，无栈才切上一文件。
      if (key == LogicalKeyboardKey.arrowLeft &&
          (HardwareKeyboard.instance.isAltPressed ||
              HardwareKeyboard.instance.isMetaPressed) &&
          (PreviewOverlay.onBackKey?.call() ?? false)) {
        return true;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        _stepPreview(-1);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _stepPreview(1);
        return true;
      }
      return false;
    }

    if (_searchFocus.hasFocus) {
      if (key == LogicalKeyboardKey.escape) {
        _searchFocus.unfocus();
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.slash) {
      _searchFocus.requestFocus();
      return true;
    }
    // Alt+← / Alt+→：Windows 上人人都按的组合。没有前进栈，前进忽略。
    if (key == LogicalKeyboardKey.arrowLeft &&
        (HardwareKeyboard.instance.isAltPressed ||
            HardwareKeyboard.instance.isMetaPressed)) {
      _goBack();
      return true;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (widget.lib.selected.isNotEmpty) {
        widget.lib.clearSelection();
        return true;
      }
      return false;
    }
    if (key == LogicalKeyboardKey.keyF) {
      final item = widget.lib.selectedItem;
      if (item != null) {
        widget.lib.toggleFav(item);
        return true;
      }
    }
    if (key == LogicalKeyboardKey.space) {
      final item = widget.lib.selectedItem;
      if (item != null) {
        _openPreview(item);
        return true;
      }
    }
    if (key == LogicalKeyboardKey.keyA &&
        (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed)) {
      widget.lib.selectAll(widget.lib.filteredForSelection());
      return true;
    }
    return false;
  }

  /// 面板最多能拖到多宽：窗口宽度的一半，且不超过 560。
  ///
  /// 上限用「一半」而不是「窗口 - 列表最小宽」：窗口一窄，任何硬算出来的
  /// 剩余宽度都会把图库压到两列，那已经不是「调宽」而是「换布局」了。
  double _inspectorLimit(BuildContext context) {
    final half = MediaQuery.sizeOf(context).width * 0.5;
    return half < kInspectorMinW
        ? kInspectorMinW
        : (half > kInspectorMaxW ? kInspectorMaxW : half);
  }

  /// 面板宽度落位：松手和双击复位都走这里，一次改完。
  ///
  /// 这里**不**报 `noteResize`：那个 120ms 窗口是给「宽度每帧都变」兜底的，
  /// 现在宽度只在松手变一次，再推迟就成了面板先动、图库晚 160ms 才跟上。
  /// 拖动期间什么都不变，也就不需要谁让路。
  void _commitInspectorW(double w) {
    setState(() => _inspectorW = w);
    lsSet('mediary.ui.inspector.w', w.round().toString());
  }

  /// 「添加存储源」。
  ///
  /// 存储源是存储空间的逻辑分隔单位：一块盘、一个 U 盘、一个映射网络盘都是。
  /// 候选＝服务报的盘 ∪ 索引里出现过的盘 ∪ 已登记的盘，保证「插上就能看见」；
  /// iCloud / 云盘 / 存储桶 / NAS / S3 / FTP 这些远程载体本轮只给入口，明确
  /// 标「未接入」，不会假装连上。
  Future<void> _addStorageSourceDialog() async {
    final lib = widget.lib;
    // 先出弹窗后填数据：refreshDriveStates 要等服务探盘，await 在弹窗前
    // 就是点完半天没反应。后台刷新，AnimatedBuilder 收到通知自动补行。
    unawaited(lib.refreshDriveStates());
    List<String> lettersOf() => <String>{
          ...lib.driveOnline.keys,
          ...lib.driveIndexedLetters,
          ...lib.driveKinds.keys,
          ...lib.storageSources.where((s) => s.isLocal).map((s) => s.letter),
        }.where((e) => e.isNotEmpty).toList()
          ..sort();
    final picked = await showDialog<StorageSource>(
      context: context,
      builder: (context) => AnimatedBuilder(
        animation: lib,
        builder: (context, _) {
          final letters = lettersOf();
          return AlertDialog(
            backgroundColor: Pal.bg2,
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('添加存储源', style: TextStyle(fontSize: 15, color: Pal.text)),
                const SizedBox(width: Insets.inline),
                const InfoDot(
                    text: '存储源 = 存储空间的逻辑分隔单位。一块盘、一个 U 盘、'
                        '一个映射网络盘各是一个；同一台机器可以同时接多个。'),
              ],
            ),
            content: SizedBox(
              // 弹窗宽随窗口收：写死 420 在窄窗口会溢出警示条。
              width:
                  (MediaQuery.sizeOf(context).width - 96).clamp(280.0, 420.0),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('本机与网络卷', style: Tx.body2),
                    ),
                    if (letters.isEmpty)
                      Text('索引服务还没报回任何磁盘',
                          style: TextStyle(fontSize: 12, color: Pal.text3))
                    else
                      for (final d in letters)
                        _storageCandidateRow(
                            lib,
                            d,
                            () => Navigator.pop(
                                context, _sourceForLetter(lib, d))),
                    const SizedBox(height: 12),
                    Divider(height: 1, color: Pal.line),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(0, 10, 0, 4),
                      child: Row(
                        children: [
                          Text('其它载体', style: Tx.body2),
                          const SizedBox(width: Insets.inline),
                          const PreviewBadge(),
                        ],
                      ),
                    ),
                    // WebDAV 是 0.4 首个真接通的远程载体：走同意门 +
                    // 测试连接，不再是前瞻行。其余载体仍前瞻。
                    _webDavCarrierRow(lib),
                    for (final kind in const [
                      StorageSourceKind.iCloud,
                      StorageSourceKind.cloudDrive,
                      StorageSourceKind.objectBucket,
                      StorageSourceKind.s3,
                      StorageSourceKind.nas,
                      StorageSourceKind.ftp,
                    ])
                      _remoteCarrierRow(kind),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消')),
            ],
          );
        },
      ),
    );
    if (picked == null || !mounted) return;
    lib.addStorageSource(picked);
  }

  StorageSource _sourceForLetter(Library lib, String letter) {
    final kind = StorageSourceKind.kindForVolume(
        lib.driveKinds[letter], lib.driveLabels[letter]);
    return StorageSource.local(
      letter: letter,
      kind: kind,
      label: lib.driveLabels[letter],
    );
  }

  Widget _storageCandidateRow(Library lib, String d, VoidCallback onTap) {
    final added = lib.storageSourceForLetter(d) != null;
    final online = lib.isDriveOnline(d);
    final count = lib.driveCounts[d] ?? 0;
    final scanned = lib.driveScannedAt[d] != null;
    final kind = StorageSourceKind.kindForVolume(
        lib.driveKinds[d], lib.driveLabels[d]);
    final label = lib.driveLabels[d] ?? '';
    // 已添加的行是状态、不是动作：不可点、无悬停、光标不装可点，
    // 右端勾 +「已添加」标明。以前它照样能点，点了关弹窗跳页，
    // 看起来像又添加了一遍。
    return InkWell(
      onTap: added ? null : onTap,
      mouseCursor: added ? SystemMouseCursors.basic : SystemMouseCursors.click,
      // 对话框里的可点行：悬停面圆角（设计系统 §7），不贴满整行出直角色块。
      borderRadius: BorderRadius.circular(Radii.control),
      hoverColor: added ? Colors.transparent : Pal.veilHover,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          children: [
            Icon(_sourceIcon(kind),
                size: 15,
                color: added ? Pal.text4 : (online ? Pal.text3 : Pal.text4)),
            const SizedBox(width: 8),
            Text('$d 盘',
                style: TextStyle(
                    fontSize: 12, color: added ? Pal.text3 : Pal.text)),
            const SizedBox(width: 6),
            Text(kind.label, style: Tx.faint.copyWith(fontSize: 10)),
            // 卷标占满中间（真 auto-layout）：状态与动作靠右缘，
            // 不靠 Spacer + Flexible 平分剩余宽把右端顶到中间。
            Expanded(
              child: label.isEmpty
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Tx.faint.copyWith(fontSize: 10)),
                    ),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 110),
              child: Text(
                online ? (scanned ? '$count 个条目' : '尚未索引') : '离线',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 10, color: Pal.text4),
              ),
            ),
            const SizedBox(width: 8),
            if (added) ...[
              Icon(Icons.check, size: 12, color: Pal.text4),
              const SizedBox(width: 3),
              Text('已添加', style: TextStyle(fontSize: 10, color: Pal.text4)),
            ] else
              Text('添加', style: TextStyle(fontSize: 10, color: Pal.accent)),
          ],
        ),
      ),
    );
  }

  Widget _webDavCarrierRow(Library lib) => InkWell(
        onTap: () async {
          final result = await showWebDavAddDialog(context);
          if (result == null || !mounted) return;
          Navigator.pop(context);
          lib.addWebDavSource(result.source, result.config);
        },
        borderRadius: BorderRadius.circular(Radii.control),
        hoverColor: Pal.veilHover,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            children: [
              Icon(Icons.cloud_outlined, size: 15, color: Pal.text3),
              const SizedBox(width: 8),
              Expanded(
                child: Text('WebDAV',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: Pal.text2)),
              ),
              const SizedBox(width: 8),
              Text('连接', style: TextStyle(fontSize: 10, color: Pal.accent)),
            ],
          ),
        ),
      );

  // 前瞻入口不是死行：可点开详情（收益/进度/0.4/本地优先），见设计系统「版本前瞻」。
  Widget _remoteCarrierRow(StorageSourceKind kind) => InkWell(
        onTap: () => showCloudPreviewDialog(context, kindLabel: kind.label),
        borderRadius: BorderRadius.circular(Radii.control),
        hoverColor: Pal.veilHover,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            children: [
              Icon(_sourceIcon(kind), size: 15, color: Pal.text3),
              const SizedBox(width: 8),
              Expanded(
                child: Text(kind.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: Pal.text2)),
              ),
              const SizedBox(width: 8),
              const PreviewBadge(),
            ],
          ),
        ),
      );

  IconData _sourceIcon(StorageSourceKind kind) => switch (kind) {
        StorageSourceKind.localDisk => Icons.storage_rounded,
        StorageSourceKind.removable => Icons.usb,
        StorageSourceKind.networkShare => Icons.cloud_queue,
        StorageSourceKind.virtualDisk => Icons.cloud_done_outlined,
        StorageSourceKind.nas => Icons.dns_outlined,
        StorageSourceKind.iCloud ||
        StorageSourceKind.cloudDrive ||
        StorageSourceKind.objectBucket ||
        StorageSourceKind.s3 ||
        StorageSourceKind.ftp ||
        StorageSourceKind.webdav =>
          Icons.cloud_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final swBuild = BuildProbe.on ? (Stopwatch()..start()) : null;
    final lib = widget.lib;
    // 只有真正要画列表的页面才问 `filtered()`。
    //
    // 以前这里无条件调用，而 key 里带着 `page`：于是「切到内容集合」也会把
    // 全部文件那一套判成失效，后台立刻从 18 万条里重扫一遍（实测 scan 3.6s
    // + sort 374ms，185 次让出，整段帧 p50 64ms、jank 49/49）。用户眼里就是
    // 「封面墙先铺图，点哪儿都慢半拍」——页面根本不需要那份列表，重活却按
    // 最高优先级排在它前面。首页 / 集合 / 设置 / 重复图片都不画文件列表，
    // 一律给空表，等真的回到列表页再由 `filtered()` 去排。
    final bool listPage = lib.page != 'recap' &&
        lib.page != 'collections' &&
        lib.page != 'settings' &&
        lib.page != 'dups' &&
        lib.page != 'batchEdit';
    final items = listPage ? lib.filtered() : const <MediaItem>[];
    final size = MediaQuery.sizeOf(context);
    // 窗口在被拖着改大小：告诉 Library 一声，它会在 120ms 内挡住增量加载。
    // 这里只记时间戳、不 setState —— 记在 build 里是安全的副作用。
    if (size != _lastSize) {
      _lastSize = size;
      lib.noteResize();
    }
    final isWide = size.width >= 1120;
    // 界面比例放大后逻辑宽变小（140%/175% 同理）：窄于三栏宽就自动
    // 收左栏成图标条、收右栏，内容在窗口内重排，不许怼到窗外。
    // 用户偏好不改，手动展开走抽屉（见下方 overlay）。
    final autoCollapseSidebar = !isWide;
    final sidebarCollapsed = _sidebarCollapsed || autoCollapseSidebar;
    final sidebarW = sidebarCollapsed ? 56.0 : _sidebarWidth;
    // 信息栏双形态（2026-12-31 业主定，与左栏一致）：宽窗挤占并排，
    // 窄窗覆盖抽屉。旧逻辑窄窗直接不建面板——按钮点了没反应、呼不出。
    final showInspector = _showInspector && isWide;
    final inspectorOverlay = _showInspector && !isWide;
    // 只有真的创建 TableView 时才使用外部固定 Dock。空结果与专属页面仍走原选择条。
    final tableMode = items.isNotEmpty &&
        lib.view == LibraryView.table &&
        lib.page != 'recap' &&
        lib.page != 'collections' &&
        lib.page != 'settings' &&
        lib.page != 'dups' &&
        lib.page != 'batchEdit';

    final out = buildSpan(
        'shell',
        () => perfSpan(
            'shell',
            () => Focus(
                  focusNode: _rootFocus,
                  autofocus: true,
                  // 鼠标侧键不再映射到回退（业主 2026-12-24）：这里原来挂着一层
                  // Listener 监听「后退侧键」。回退只剩顶栏箭头与 Alt+←。
                  child: Scaffold(
                    backgroundColor: Pal.bg,
                    body: Column(
                      children: [
                        if (TitleBar.supported) const TitleBar(),
                        Expanded(
                          child: Stack(
                            children: [
                              Positioned.fill(
                                child: Row(
                                  children: [
                                    AnimatedContainer(
                                      // 折叠/展开走动画；拖动松手落位不动画，
                                      // 一次应用，不再动态挤压文件板块。
                                      duration: _sidebarInstant
                                          ? Duration.zero
                                          : Motion.layout,
                                      curve: Motion.standard,
                                      width: sidebarW,
                                      // 宽度动画期间内容按目标宽排版再裁剪，
                                      // 不把展开内容挤进窄宽（溢出警示条根源）。
                                      child: ClipRect(
                                        child: OverflowBox(
                                          alignment: Alignment.centerLeft,
                                          minWidth: sidebarW,
                                          maxWidth: sidebarW,
                                          child: Sidebar(
                                            lib: lib,
                                            collapsed: sidebarCollapsed,
                                            onToggleCollapsed: () =>
                                                setState(() {
                                              if (autoCollapseSidebar) {
                                                _sidebarOverlayOpen =
                                                    !_sidebarOverlayOpen;
                                                return;
                                              }
                                              _sidebarInstant = false;
                                              _sidebarCollapsed =
                                                  !_sidebarCollapsed;
                                              lsSet(
                                                  'mediary.ui.v2',
                                                  _sidebarCollapsed
                                                      ? 'collapsed'
                                                      : 'expanded');
                                            }),
                                            onAddStorageSource:
                                                _addStorageSourceDialog,
                                            onOpenItem: _openPreview,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (!sidebarCollapsed)
                                      // 与右栏同一把手：拖动只报候选宽画高亮线，
                                      // 文件板块不动；松手才落位，双击复位。
                                      PaneDragHandle(
                                        width: _sidebarWidth,
                                        minW: kSidebarMinW,
                                        maxW: kSidebarMaxW,
                                        side: PaneHandleSide.right,
                                        onGhost: (w) => _sidebarGhost.value = w,
                                        onCommit: _commitSidebarW,
                                        onRestore: () =>
                                            _commitSidebarW(kSidebarDefaultW),
                                      ),
                                    Expanded(
                                      child: Column(
                                        children: [
                                          Toolbar(
                                            lib: lib,
                                            searchCtrl: _searchCtrl,
                                            searchFocus: _searchFocus,
                                            showInspector: _showInspector,
                                            onToggleInspector: () =>
                                                setState(() {
                                              _showInspector = !_showInspector;
                                              lsSet(
                                                  'mediary.ui.inspector',
                                                  _showInspector
                                                      ? 'open'
                                                      : 'closed');
                                            }),
                                            onSearchChanged: lib.setQuery,
                                            onBack: _goBack,
                                          ),
                                          if (lib.page == 'recent')
                                            _RecentModes(lib: lib),
                                          // 「重复图片」页本身就是一个结果列表，不受类型显隐、
                                          // 大小、时间这些筛选影响；把筛选条画在上面只会让人
                                          // 以为它能收窄重复组，所以整条隐藏。
                                          if (lib.page != 'recap' &&
                                              lib.page != 'collections' &&
                                              lib.page != 'settings' &&
                                              lib.page != 'dups' &&
                                              lib.page != 'batchEdit')
                                            FilterChips(lib: lib),
                                          // 状态横条占自己的行，不压在内容上。
                                          //
                                          // 它们以前是 `Positioned(top: 0)` 盖在图库
                                          // 第一行卡片上：用户既看不到那行卡，又不知道
                                          // 那 46px 是被谁吃掉的。许可条 / 离线条读的
                                          // 是「现在整盘处于什么状态」，本质上和选择条
                                          // 同一类——那就该挤开内容、而不是盖上去。
                                          if (lib.pendingHeavy != null ||
                                              lib.heavyRunning)
                                            HeavyWorkBar(lib: lib),
                                          if (lib.scopeOffline)
                                            OfflineDriveBar(lib: lib),
                                          Expanded(
                                            // Opacity(0) 仍参与命中测试：影幕盖住
                                            // 时指针穿过透明处还能悬停触发图库的
                                            // Tooltip，浮层语义嫁接失效报 AXTree
                                            // 错误（2026-12-29）。盖住就一并断指针。
                                            child: IgnorePointer(
                                              ignoring: _galleryCovered,
                                              child: Opacity(
                                                opacity:
                                                    _galleryCovered ? 0 : 1,
                                                child: widget.lib.page ==
                                                        'batchEdit'
                                                    ? BatchEditPage(
                                                        lib: widget.lib,
                                                        thumbs: widget.thumbs)
                                                    : GalleryView(
                                                        lib: widget.lib,
                                                        thumbs: widget.thumbs,
                                                        items: items,
                                                        onOpen: _openPreview,
                                                        selectionController:
                                                            _tableSelection,
                                                      ),
                                              ),
                                            ),
                                          ),

                                          /// 表格使用固定 Dock；其他视图保留原来的选中才出现的选择条。
                                          SelectionBar(
                                            lib: lib,
                                            onOpen: _openPreview,
                                            tableController: _tableSelection,
                                            tableMode: tableMode,
                                          ),
                                          // 播放模块已搬到左栏底部常驻，不再占内容区底栏。
                                          StatusBar(
                                            lib: lib,
                                            thumbs: widget.thumbs,
                                            count: lib.filteredTotal,
                                            loading: lib.viewLoading,
                                          ),
                                        ],
                                      ),
                                    ),
                                    // 信息面板：常驻的右侧一栏。展开时把图库挤窄（不再浮在上面
                                    // 遮内容），收起时这一栏整体不建、图库立刻长回来。
                                    //
                                    // 左缘那 8px 是拖拽把手：拖动时只画一根虚拟边（见
                                    // [_inspectorGhost]），面板与图库都不动；松手才落位。
                                    // 所以重排成本只在松手那一刻发生一次。
                                    if (showInspector)
                                      ResizablePane(
                                        width: _inspectorW.clamp(kInspectorMinW,
                                            _inspectorLimit(context)),
                                        minW: kInspectorMinW,
                                        maxW: _inspectorLimit(context),
                                        onGhost: (w) =>
                                            _inspectorGhost.value = w,
                                        onCommit: _commitInspectorW,
                                        onRestore: () => _commitInspectorW(
                                            kInspectorDefaultW),
                                        child: InspectorPanel(
                                          lib: lib,
                                          thumbs: widget.thumbs,
                                          onOpen: _openPreview,
                                          onClose: () => setState(() {
                                            _showInspector = false;
                                            lsSet('mediary.ui.inspector',
                                                'closed');
                                          }),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              if (autoCollapseSidebar &&
                                  _sidebarOverlayOpen) ...[
                                Positioned.fill(
                                  child: GestureDetector(
                                    onTap: () => setState(
                                        () => _sidebarOverlayOpen = false),
                                    child: ColoredBox(color: Pal.shadow),
                                  ),
                                ),
                                Positioned(
                                  left: 0,
                                  top: 0,
                                  bottom: 0,
                                  width: _sidebarWidth.clamp(
                                      260.0,
                                      size.width > 320
                                          ? size.width - 56
                                          : size.width),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: Pal.bg,
                                      border: Border(
                                          right: BorderSide(color: Pal.line)),
                                    ),
                                    child: Sidebar(
                                      lib: lib,
                                      collapsed: false,
                                      onToggleCollapsed: () => setState(
                                          () => _sidebarOverlayOpen = false),
                                      onAddStorageSource:
                                          _addStorageSourceDialog,
                                      onOpenItem: _openPreview,
                                    ),
                                  ),
                                ),
                              ],
                              if (inspectorOverlay) ...[
                                Positioned.fill(
                                  child: GestureDetector(
                                    onTap: () => setState(() {
                                      _showInspector = false;
                                      lsSet('mediary.ui.inspector',
                                          'closed');
                                    }),
                                    child: ColoredBox(color: Pal.shadow),
                                  ),
                                ),
                                Positioned(
                                  right: 0,
                                  top: 0,
                                  bottom: 0,
                                  width: _inspectorW.clamp(
                                      kInspectorMinW,
                                      size.width > 320
                                          ? size.width - 56
                                          : size.width),
                                  child: TweenAnimationBuilder<double>(
                                    tween: Tween(begin: 1, end: 0),
                                    duration: Motion.layout,
                                    curve: Motion.standard,
                                    builder: (context, t, child) =>
                                        Transform.translate(
                                      offset: Offset(
                                          t *
                                              _inspectorW.clamp(
                                                  kInspectorMinW,
                                                  size.width > 320
                                                      ? size.width - 56
                                                      : size.width),
                                          0),
                                      child: child,
                                    ),
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: Pal.bg,
                                        border: Border(
                                            left:
                                                BorderSide(color: Pal.line)),
                                      ),
                                      child: InspectorPanel(
                                        lib: lib,
                                        thumbs: widget.thumbs,
                                        onOpen: _openPreview,
                                        onClose: () => setState(() {
                                          _showInspector = false;
                                          lsSet('mediary.ui.inspector',
                                              'closed');
                                        }),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                              // 拖面板时的虚拟边：只画线，不改宽度、不重排任何东西。
                              // 落点算在把手那条线的中心上，松手后面板左缘正好接上这根条。
                              Positioned.fill(
                                child: PaneGhostOverlay(ghost: _inspectorGhost),
                              ),
                              Positioned.fill(
                                child: PaneGhostOverlay(
                                    ghost: _sidebarGhost, fromLeft: true),
                              ),
                              // 提示通道：底部 chrome 之上、右侧对齐、竖着排。
                              //
                              // 三条规矩（这是这一层存在的全部理由）：
                              // 1. 永远在状态栏 / 选择条**之上**——它们说的是「现在是什么状态」，
                              //    提示说的是「刚才做了一件什么事」，后者不能盖住前者；
                              // 2. 一屏只有这一条通道：询问卡和 Toast 排在同一列里，间距 8，
                              //    不再各自算一个 bottom 偏移然后互相压；
                              // 3. 靠右不居中：内容区正中间是最常看的地方，提示不该停在那儿。
                              Positioned(
                                right: Insets.xl,
                                bottom: (tableMode
                                        ? statusBarHeightOf(context) +
                                            tableSelectionBarHeightOf(context)
                                        : lib.selected.isEmpty
                                            ? statusBarHeightOf(context)
                                            : statusBarHeightOf(context) +
                                                selectionBarHeightOf(context)) +
                                    Insets.sm,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                      maxWidth: kNoticeMaxWidth),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      if (lib.attentionOfferVisible &&
                                          !_previewOpen) ...[
                                        AttentionOfferCard(
                                            key: const ValueKey('attn-offer'),
                                            lib: lib),
                                        const SizedBox(height: Insets.sm),
                                      ],
                                      // 进出都给过程：进 120ms 上浮 6px，出 110ms 收走。
                                      IgnorePointer(
                                        child: AnimatedSwitcher(
                                          duration: Motion.overlay,
                                          switchInCurve: Motion.decelerate,
                                          switchOutCurve: Motion.accelerate,
                                          transitionBuilder: (child, anim) =>
                                              FadeTransition(
                                            opacity: anim,
                                            child: SlideTransition(
                                              position: Tween(
                                                      begin:
                                                          const Offset(0, 0.25),
                                                      end: Offset.zero)
                                                  .animate(anim),
                                              child: child,
                                            ),
                                          ),
                                          child: _toast == null
                                              ? const SizedBox.shrink(
                                                  key: ValueKey('toast-none'))
                                              : ToastView(
                                                  key: ValueKey(_toast),
                                                  message: _toast!),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              // 预览层常驻一个空槽：开关、翻页只重建这一层的内容，图库不动。
                              // 入场只做 120ms 的淡入（Opacity 层只改 alpha，不重新栅格化子树）；
                              // 之前的 0.985→1 缩放会让整个预览子树每帧重新 raster，纯亏帧。
                              Positioned.fill(
                                child: ValueListenableBuilder<PreviewSession?>(
                                  valueListenable: _preview,
                                  builder: (context, session, _) {
                                    if (session == null ||
                                        session.list.isEmpty) {
                                      return const SizedBox.shrink();
                                    }
                                    return _FadeIn(
                                      child: PreviewOverlay(
                                        lib: lib,
                                        thumbs: widget.thumbs,
                                        list: session.list,
                                        index: session.index,
                                        partial: _previewPartial,
                                        onClose: _closePreview,
                                        onSwitchItem: _switchPreviewItem,
                                        onIndex: (index) {
                                          _preview.value = session.at(index);
                                          lib.markViewed(session.list[index]);
                                        },
                                      ),
                                    );
                                  },
                                ),
                              ),
                              if (_warmVideoPath != null)
                                Positioned(
                                  right: 0,
                                  bottom: 0,
                                  child: VideoWarmup(
                                    path: _warmVideoPath!,
                                    onDone: () {
                                      if (!mounted) return;
                                      setState(() {
                                        _videoWarmed = true;
                                        _warmVideoPath = null;
                                      });
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                )));
    if (swBuild != null) {
      swBuild.stop();
      BuildProbe.add(swBuild.elapsedMicroseconds, tag: 'shell');
    }
    return out;
  }
}

/// 选择条：选中才出现，贴着状态栏上沿（sticky），
/// 不浮在内容上——浮层会盖住最后一行卡片，而这里是「你正在对一批东西做事」
/// 的常驻提示，本来就该占位。
/// 重活许可横条。
///
/// 语义（用户拍定）：任何预估 >300ms 的活都不自动跑。没点头之前是一条
/// **横向**的许可条，写明「做什么 / 多少条目 / 大约多久」；点头之后同一条
/// 变成进度横杠，挡在内容前面，带取消。缩略图是逐张几十毫秒，不走这里。
class HeavyWorkBar extends StatelessWidget {
  const HeavyWorkBar({super.key, required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final job = lib.pendingHeavy;
    final running = lib.heavyRunning;
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      decoration: BoxDecoration(
        // 0xF4151A21 是冷蓝残渣；这是一条状态带，用 bg2 就够。
        color: Pal.bg2,
        border: Border(bottom: BorderSide(color: Pal.line)),
      ),
      child: Row(
        children: [
          Icon(running ? Icons.sync : Icons.info_outline,
              size: 14, color: Pal.accent),
          const SizedBox(width: 8),
          Text(
            running ? lib.heavyNote : (job?.title ?? ''),
            style: Tx.body2.copyWith(color: Pal.text),
          ),
          if (!running && job != null) ...[
            const SizedBox(width: 10),
            Expanded(
              child: Text(job.detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.faint.copyWith(fontSize: 10)),
            ),
            _barButton('开始', filled: true, onTap: lib.startHeavy),
            const SizedBox(width: 8),
            _barButton('以后再说', onTap: lib.dismissHeavy),
          ] else if (running) ...[
            const SizedBox(width: 12),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(Radii.chip),
                child: LinearProgressIndicator(
                  value: lib.heavyProgress <= 0 ? null : lib.heavyProgress,
                  minHeight: 3,
                  backgroundColor: Pal.veilStrong,
                  valueColor: AlwaysStoppedAnimation(Pal.accent),
                ),
              ),
            ),
            const SizedBox(width: 12),
            _barButton('取消', onTap: lib.cancelHeavy),
          ],
        ],
      ),
    );
  }

  Widget _barButton(String label,
      {bool filled = false, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: filled ? Pal.accentSoft : Pal.veil,
          borderRadius: BorderRadius.circular(Radii.pill),
        ),
        child: Text(label,
            style: Tx.dim.copyWith(
                fontSize: 10, color: filled ? Pal.accent2 : Pal.text3)),
      ),
    );
  }
}

/// 盘离线：行还在、上次索引的条目也还在，只是读不到。
///
/// 「离线」和「空」必须分开说：盘拔了却显示「这个盘里没有文件」，用户会
/// 以为索引坏了。
class OfflineDriveBar extends StatelessWidget {
  const OfflineDriveBar({super.key, required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final d = lib.scopeDrive ?? '';
    final n = lib.drivePartitions[d]?.length ?? 0;
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      decoration: BoxDecoration(
        color: Pal.bg2,
        border: Border(bottom: BorderSide(color: Pal.line)),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined, size: 14, color: Pal.text3),
          const SizedBox(width: 8),
          Text('$d 盘当前离线', style: Tx.body2.copyWith(color: Pal.text2)),
          const SizedBox(width: 10),
          Expanded(
            child: n > 0
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: InfoDot(text: '上次索引的 $n 个条目还在，插回去就能接着看'),
                  )
                : Text(
                    '插回这块盘后会自动恢复',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Tx.faint.copyWith(fontSize: 10),
                  ),
          ),
          GestureDetector(
            onTap: () => lib.refreshDriveStates(announce: true),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Pal.veil,
                borderRadius: BorderRadius.circular(Radii.pill),
              ),
              child: Text('重新检测',
                  style: Tx.dim.copyWith(fontSize: 10, color: Pal.text3)),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一次灯箱会话：翻页只换索引，不重算列表。
class PreviewSession {
  const PreviewSession({required this.list, required this.index});
  final List<MediaItem> list;
  final int index;

  MediaItem get item => list[index];
  PreviewSession at(int i) => PreviewSession(list: list, index: i);
}

/// 灯箱入场：从黑幕里浮出来，只调一层纯色的 alpha。
/// `Transform.scale` 每帧都会让被包住的整棵子树重新栅格化——灯箱里是
/// 一张全屏图和一条胶片条，重栅格一次几十毫秒，正是"打开/关闭都卡一下"的
/// 来源之一。`Opacity` 好一些，但它仍然是合成层：每一帧都要先把整棵灯箱
/// 渲进离屏纹理再混合回来（saveLayer），120ms 内约 20 帧光栅翻倍。
/// 这里改成「最上面盖一块黑幕、把黑幕的 alpha 从 1 收到 0」：只有一次全屏
/// 填充混合，不建层、不分配离屏纹理。灯箱自己的底色本来就接近黑，观感一致。
class _FadeIn extends StatelessWidget {
  const _FadeIn({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduce) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: 0),
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      builder: (context, veil, inner) => Stack(
        fit: StackFit.passthrough,
        children: [
          inner!,
          if (veil > 0.002)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: Pal.bg.withValues(alpha: veil),
                ),
              ),
            ),
        ],
      ),
      child: child,
    );
  }
}
