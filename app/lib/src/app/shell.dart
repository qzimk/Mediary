/// Shell：三栏骨架、键盘与滚轮闸门
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

class Shell extends StatefulWidget {
  const Shell({super.key, required this.lib, required this.thumbs});
  final Library lib;
  final ThumbEngine thumbs;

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

  /// 全量回归用：在预览里连按 N 次「下一张」。U1「预览连切」这条案例靠它。
  static void Function(int n)? debugStepPreview;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final FocusNode _rootFocus = FocusNode();

  /// 信息面板现在是一个**常驻可收起的右侧栏**（占位挤压内容），不再是浮层：
  /// 展开时点文件就把详情送进来，收起后点文件只改选中态，不会自己弹出来。
  bool _showInspector = false;

  /// 面板宽度：用户可拖。默认 312，夹在 [min, max] 之间，并且不超过窗口
  /// 可用宽度的一半——把图库挤到只剩两列的三栏布局不算「宽」，算坏。
  double _inspectorW = kInspectorDefaultW;
  static const double kInspectorDefaultW = 312;
  static const double kInspectorMinW = 264; // 264 = 内容区 240 + 两侧留边 12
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

  /// 上一帧的窗口尺寸。只用来判断「窗口正在被拖着改大小」。
  static Size _lastSize = Size.zero;

  String? _toast;
  Timer? _toastTimer;
  Timer? _offerTimer;

  @override
  void initState() {
    super.initState();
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
            openFirst((i) => i.kind == MediaKind.pdf, 'pdf');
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
      Shell.debugStepPreview = (int n) {
        // 连按「下一张」：U1 这条案例要的就是「上一张还在取，下一张已经来了」。
        for (var i = 0; i < n; i++) {
          _stepPreview(1);
        }
        final s = _preview.value;
        traceLog('DBG step n=$n at=${s?.index ?? -1}/${s?.list.length ?? 0} '
            'partial=${_previewPartial ? 1 : 0} busy=${TaskScheduler.instance.focusBusy}');
      };
    }
    // 侧栏形态是个跨会话的偏好：折叠过一次的人通常想一直折叠。
    // v2：默认改成窄条（Pixtale 那种只剩图标的一条）。默认值变了就得换键，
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
    widget.lib.addListener(_onLibraryChanged);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    widget.lib.removeListener(_onLibraryChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _rootFocus.dispose();
    _toastTimer?.cancel();
    _offerTimer?.cancel();
    _preview.dispose();
    _inspectorGhost.dispose();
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
      if (!stillValid) _closePreview();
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
    // 连按空格 / 连点两下：关掉之后 200ms 内不重开，让那一下安静作废。
    // 不这么做的话，开—关—开会在灯箱上闪一下，像卡了一下。
    if (DateTime.now().difference(_closedAt) < _reopenGuard) return;
    // 预览要走“当前页完整结果”，而不是已展开的那一段，否则翻到末尾就断了。
    final list = widget.lib.filteredForSelection();
    final index = widget.lib.indexOfInView(item);
    if (index < 0) return;
    widget.lib.markViewed(item);
    // 宣布焦点：此刻只有这一张图对用户有意义。构视图会从 1ms 让出拉到 24ms，
    // 卡片缩略图与后台重活不再新开 —— 用户按「下一张」时等的是这张图自己。
    _focus?.end();
    _focus = TaskScheduler.instance.beginFocus('preview');
    _previewPartial = widget.lib.previewPartial;
    _preview.value = PreviewSession(list: list, index: index);
    _rootFocus.requestFocus();
  }

  void _closePreview() {
    if (_preview.value == null) return;
    _closedAt = DateTime.now();
    _preview.value = null;
    _focus?.end();
    _focus = null;
    // 闸门开了：把预览期间攒下的卡片图重新放行。
    ThumbPace.reset();
    // 焦点期 request() 直接回了 deferred 占位（不排队），在屏卡片不会自己
    // 重来。这条信号正是它们等的那个"可以出图了"。
    ThumbEngine.scrollSignal.value++;
    _rootFocus.requestFocus();
  }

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

  void _stepPreview(int delta) {
    final s = _preview.value;
    if (s == null) return;
    final next = s.index + delta;
    if (next < 0 || next >= s.list.length) return;
    // 新的一张重新领一份焦点：上一张的租约作废，排队中的取字节插到队首。
    _focus?.end();
    _focus = TaskScheduler.instance.beginFocus('preview');
    TaskScheduler.instance.noteInteraction();
    _preview.value = s.at(next);
    widget.lib.markViewed(s.list[next]);
  }

  bool _onHardwareKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final key = event.logicalKey;

    if (_previewOpen) {
      if (key == LogicalKeyboardKey.escape) {
        _closePreview();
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
    final isWide = MediaQuery.sizeOf(context).width >= 1120;
    // 窄窗口放不下三栏：面板宁可不开，也不去压掉图库的可读宽度。
    final showInspector = _showInspector && isWide;

    final out = perfSpan(
        'shell',
        () => Focus(
              focusNode: _rootFocus,
              autofocus: true,
              child: Listener(
                // 鼠标侧键（后退）也走同一个回退：Windows 上这是最自然的一下。
                onPointerDown: (e) {
                  if (e.buttons == kBackMouseButton) _goBack();
                },
                child: Scaffold(
                  backgroundColor: Pal.bg,
                  body: Stack(
                    children: [
                      Positioned.fill(
                        child: Row(
                          children: [
                            AnimatedContainer(
                              duration: Motion.layout,
                              curve: Motion.standard,
                              width: _sidebarCollapsed ? 56 : 236,
                              child: Sidebar(
                                lib: lib,
                                collapsed: _sidebarCollapsed,
                                onToggleCollapsed: () => setState(() {
                                  _sidebarCollapsed = !_sidebarCollapsed;
                                  lsSet(
                                      'mediary.ui.v1',
                                      _sidebarCollapsed
                                          ? 'collapsed'
                                          : 'expanded');
                                }),
                                onAddFolder: () => lib.importFolder(),
                              ),
                            ),
                            Expanded(
                              child: Column(
                                children: [
                                  Toolbar(
                                    lib: lib,
                                    searchCtrl: _searchCtrl,
                                    searchFocus: _searchFocus,
                                    showInspector: showInspector,
                                    onToggleInspector: () => setState(() {
                                      _showInspector = !_showInspector;
                                      lsSet('mediary.ui.inspector',
                                          _showInspector ? 'open' : 'closed');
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
                                  Expanded(
                                    child: lib.page == 'batchEdit'
                                        ? BatchEditPage(
                                            lib: lib, thumbs: widget.thumbs)
                                        : GalleryView(
                                            lib: lib,
                                            thumbs: widget.thumbs,
                                            items: items,
                                            onOpen: _openPreview,
                                          ),
                                  ),

                                  /// 选择条：选中才出现，贴着状态栏上沿（sticky），
                                  /// 不浮在内容上——浮层会盖住最后一行卡片，而这里是
                                  /// 「你正在对一批东西做事」的常驻提示，本来就该占位。
                                  _SelectionBar(
                                    lib: lib,
                                    onOpen: _openPreview,
                                  ),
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
                                width: _inspectorW.clamp(
                                    kInspectorMinW, _inspectorLimit(context)),
                                minW: kInspectorMinW,
                                maxW: _inspectorLimit(context),
                                onGhost: (w) => _inspectorGhost.value = w,
                                onCommit: _commitInspectorW,
                                onRestore: () =>
                                    _commitInspectorW(kInspectorDefaultW),
                                child: InspectorPanel(
                                  lib: lib,
                                  thumbs: widget.thumbs,
                                  onOpen: _openPreview,
                                  onClose: () => setState(() {
                                    _showInspector = false;
                                    lsSet('mediary.ui.inspector', 'closed');
                                  }),
                                ),
                              ),
                          ],
                        ),
                      ),
                      // 拖面板时的虚拟边：只画线，不改宽度、不重排任何东西。
                      // 落点算在把手那条线的中心上，松手后面板左缘正好接上这根条。
                      Positioned.fill(
                        child: PaneGhostOverlay(ghost: _inspectorGhost),
                      ),
                      // Toast 以前是「有就画、没有就消失」，进出都没有过程，读起来像画面跳了一下。
                      // 现在常驻一个 AnimatedSwitcher：进 180ms 淡入 + 上浮 6px，出 110ms 收走。
                      // 之所以不上更大的位移，是因为 Toast 在屏幕底部，大幅上滑会挡住状态栏。
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 26,
                        child: IgnorePointer(
                          child: Center(
                            child: AnimatedSwitcher(
                              duration: Motion.overlay,
                              switchInCurve: Motion.decelerate,
                              switchOutCurve: Motion.accelerate,
                              transitionBuilder: (child, anim) =>
                                  FadeTransition(
                                opacity: anim,
                                child: SlideTransition(
                                  position: Tween(
                                          begin: const Offset(0, 0.3),
                                          end: Offset.zero)
                                      .animate(anim),
                                  child: child,
                                ),
                              ),
                              child: _toast == null
                                  ? const SizedBox.shrink(
                                      key: ValueKey('toast-none'))
                                  : ToastView(
                                      key: ValueKey(_toast), message: _toast!),
                            ),
                          ),
                        ),
                      ),
                      if (lib.attentionOfferVisible && !_previewOpen)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: _toast != null ? 74 : 22,
                          child: Center(
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 180),
                              child: AttentionOfferCard(
                                  key: const ValueKey('attn-offer'), lib: lib),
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
                            if (session == null || session.list.isEmpty) {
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
                                onIndex: (index) {
                                  _preview.value = session.at(index);
                                  lib.markViewed(session.list[index]);
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ));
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
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({required this.lib, required this.onOpen});
  final Library lib;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    // 选择条只认选中集合。挂在自己的 selectionRev 上，选中一变就单独重建，
    // 不必指望外层整棵树跟着刷（外层刷新时机由图库主导，靠不住）。
    return ValueListenableBuilder<int>(
      valueListenable: lib.selectionRev,
      builder: (context, _, __) {
        final n = lib.selected.length;
        final all = lib.filteredForSelection();
        return AnimatedSize(
          duration: Motion.layout,
          curve: Motion.standard,
          alignment: Alignment.bottomCenter,
          child: n == 0
              ? const SizedBox(width: double.infinity, height: 0)
              : Container(
                  height: 40,
                  padding: const EdgeInsets.fromLTRB(16, 0, 10, 0),
                  decoration: BoxDecoration(
                    color: Pal.bg1,
                    border: Border(
                      top: BorderSide(color: Pal.line, width: Strokes.hairline),
                    ),
                  ),
                  child: Row(
                    children: [
                      Text('已选 $n 项',
                          style: Tx.body2.copyWith(
                              color: Pal.text, fontWeight: FontWeight.w600)),
                      const SizedBox(width: 14),
                      _SelAction(label: '全选', onTap: () => lib.selectAll(all)),
                      _SelAction(
                        label: '批量编辑',
                        onTap: () => lib.openBatchEdit(),
                      ),
                      _SelAction(
                        label: '收藏',
                        onTap: () {
                          for (final item in all) {
                            if (lib.selected.contains(item.id) &&
                                !lib.isFav(item)) {
                              lib.toggleFav(item);
                            }
                          }
                        },
                      ),
                      _SelAction(
                        label: '预览',
                        onTap: () {
                          final picked = all
                              .where((i) => lib.selected.contains(i.id))
                              .toList();
                          if (picked.isNotEmpty) onOpen(picked.first);
                        },
                      ),
                      const Spacer(),
                      Text('Esc 取消 · 空格预览',
                          style: Tx.faint.copyWith(fontSize: 10)),
                      const SizedBox(width: 8),
                      SoftIconButton(
                        icon: Icons.close,
                        size: 24,
                        tooltip: '取消选择',
                        onTap: lib.clearSelection,
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }
}

class _SelAction extends StatelessWidget {
  const _SelAction({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          height: 24,
          margin: const EdgeInsets.only(right: 4),
          padding: const EdgeInsets.symmetric(horizontal: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hover ? Pal.bg3 : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Text(label,
              style: Tx.dim.copyWith(color: hover ? Pal.text : Pal.text2)),
        ),
      );
    });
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

/// 灯箱入场：只淡入，不缩放。
/// `Transform.scale` 每帧都会让被包住的整棵子树重新栅格化——灯箱里是
/// 一张全屏图和一条胶片条，重栅格一次几十毫秒，正是"打开/关闭都卡一下"的
/// 来源之一。改成只调 alpha 的淡入，合成层开销可以忽略。
class _FadeIn extends StatelessWidget {
  const _FadeIn({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduce) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      builder: (context, t, inner) => Opacity(opacity: t, child: inner),
      child: child,
    );
  }
}
