import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'src/centers.dart';
import 'src/library.dart';
import 'src/models.dart';
import 'src/imps/local_service.dart';
import 'src/perf.dart';
import 'src/theme.dart';
import 'src/thumbs.dart';
import 'src/web_io.dart';
import 'src/ui/common.dart';
import 'src/ui/gallery.dart';
import 'src/ui/inspector.dart';
import 'src/ui/preview.dart';
import 'src/ui/scroll_memory.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  perfInstall();
  runApp(const MediaryApp());
}

class MediaryApp extends StatefulWidget {
  const MediaryApp({super.key});
  @override
  State<MediaryApp> createState() => _MediaryAppState();
}

class _MediaryAppState extends State<MediaryApp> {
  late final ThumbEngine thumbs;
  late final Library lib;

  @override
  void initState() {
    super.initState();
    thumbs = ThumbEngine();
    lib = Library(thumbs);
    // A preview that disproves a file's classification must reach the counts.
    // Derived flips are data changes (grouping / centre / covers), so they go
    // through notifyDerived — plain notify no longer invalidates data caches.
    onDerivedChange = () => lib.notifyDerived();
    lib.init();
    // Desktop File Access Layer: if the local index service is running, attach
    // silently so the library is already populated without picking a folder.
    // Reads the cached index first, then the service keeps scanning in the
    // background and the library refreshes when it is done.
    Future<void>.delayed(const Duration(milliseconds: 120), () async {
      await lib.connectLocal();
      if (lib.localScanning) _watchLocalScan();
    });
    // demo mode for quick evaluation: ?demo=1
    final href = Uri.base.toString();
    if (href.contains('demo=1')) {
      Future<void>.delayed(const Duration(milliseconds: 300), () => lib.loadDemo());
    }
  }

  /// Follow the service's background scan, then merge the new index once.
  Future<void> _watchLocalScan() async {
    while (mounted && lib.localScanning) {
      await Future<void>.delayed(const Duration(seconds: 3));
      final state = await LocalService.fetchScan();
      if (state == null) break;
      lib.localScanning = state.scanning;
      lib.localNote = state.summary;
      lib.notify();
      if (!state.scanning) break;
    }
    if (mounted && lib.localOnline) await lib.refreshLocal();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mediary',
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      scrollBehavior: const AppScrollBehavior(),
      home: Shell(lib: lib, thumbs: thumbs),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key, required this.lib, required this.thumbs});
  final Library lib;
  final ThumbEngine thumbs;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final FocusNode _rootFocus = FocusNode();

  bool _showInspector = false;
  bool _inspectorAuto = false;
  /// 侧栏双形态：展开（236）/ 折叠（64，只剩图标）。
  bool _sidebarCollapsed = false;
  String? _lastInspectId;
  bool _previewOpen = false;
  List<MediaItem> _previewList = const [];
  int _previewIndex = 0;

  String? _toast;
  Timer? _toastTimer;
  Timer? _offerTimer;

  @override
  void initState() {
    super.initState();
    // 侧栏形态是个跨会话的偏好：折叠过一次的人通常想一直折叠。
    _sidebarCollapsed = lsGet('mediary.ui.v1') == 'collapsed';
    widget.lib.addListener(_onLibraryChanged);
    widget.lib.selectionRev.addListener(_onSelectionChanged);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    widget.lib.removeListener(_onLibraryChanged);
    widget.lib.selectionRev.removeListener(_onSelectionChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _rootFocus.dispose();
    _toastTimer?.cancel();
    _offerTimer?.cancel();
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
      _searchCtrl.selection = TextSelection.collapsed(offset: _searchCtrl.text.length);
    }
    if (_previewOpen && _previewList.isNotEmpty) {
      final stillValid = widget.lib.items.any((i) => i.id == _previewList[_previewIndex.clamp(0, _previewList.length - 1)].id);
      if (!stillValid) _closePreview();
    }
    _scheduleRepaint();
  }

  /// 选中态变化：只处理「信息面板要不要出现」。
  ///
  /// 面板已经开着时再点别的卡片，这里什么都不做 —— 卡片自己重画边框、
  /// 面板自己换内容，主壳不重建。这正是「点卡片立刻有反应」的前提。
  void _onSelectionChanged() {
    if (!mounted) return;
    final sel = widget.lib.selectedItem;
    if (sel != null) {
      if (sel.id == _lastInspectId) return;
      _lastInspectId = sel.id;
      if (!_showInspector) {
        setState(() {
          _showInspector = true;
          _inspectorAuto = true;
        });
      }
    } else {
      _lastInspectId = null;
      if (_showInspector && _inspectorAuto) {
        setState(() {
          _showInspector = false;
          _inspectorAuto = false;
        });
      }
    }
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
    // 预览要走“当前页完整结果”，而不是已展开的那一段，否则翻到末尾就断了。
    final list = widget.lib.filteredForSelection();
    final index = list.indexWhere((i) => i.id == item.id);
    if (index < 0) return;
    widget.lib.markViewed(item);
    setState(() {
      _previewList = list;
      _previewIndex = index;
      _previewOpen = true;
    });
    _rootFocus.requestFocus();
  }

  void _closePreview() {
    if (!_previewOpen) return;
    setState(() => _previewOpen = false);
    _rootFocus.requestFocus();
  }

  void _stepPreview(int delta) {
    if (!_previewOpen) return;
    final next = _previewIndex + delta;
    if (next < 0 || next >= _previewList.length) return;
    setState(() => _previewIndex = next);
    widget.lib.markViewed(_previewList[next]);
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
    if (key == LogicalKeyboardKey.keyA && (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed)) {
      widget.lib.selectAll(widget.lib.filteredForSelection());
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final items = lib.filtered();
    final isWide = MediaQuery.sizeOf(context).width >= 1120;

    return perfSpan('shell', () => Focus(
      focusNode: _rootFocus,
      autofocus: true,
      child: Scaffold(
        backgroundColor: Pal.bg,
        body: Stack(
          children: [
            Positioned.fill(
              child: Row(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    width: _sidebarCollapsed ? 64 : 236,
                    child: Sidebar(
                      lib: lib,
                      collapsed: _sidebarCollapsed,
                      onToggleCollapsed: () => setState(() {
                        _sidebarCollapsed = !_sidebarCollapsed;
                        lsSet('mediary.ui.v1', _sidebarCollapsed ? 'collapsed' : 'expanded');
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
                          showInspector: _showInspector,
                          onToggleInspector: () => setState(() {
                            _showInspector = !_showInspector;
                            _inspectorAuto = false;
                          }),
                          onSearchChanged: lib.setQuery,
                        ),
                        if (lib.page == 'recent') _RecentModes(lib: lib),
                        if (lib.page != 'recap' && lib.page != 'collections' && lib.page != 'settings')
                          FilterChips(lib: lib),
                        Expanded(
                          child: GalleryView(
                            lib: lib,
                            thumbs: widget.thumbs,
                            items: items,
                            onOpen: _openPreview,
                          ),
                        ),
                        StatusBar(
                          lib: lib,
                          thumbs: widget.thumbs,
                          count: lib.filteredTotal,
                          loaded: items.length,
                          loading: lib.viewLoading,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            // 信息面板：浮在画廊之上（不占栅格宽度，展开时不触发一次重排）。
            if (_showInspector && isWide)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                width: 312,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  // 170ms：够顺，又不至于让人等面板。旧的 280ms 让
                  // "点了卡片" 和 "看到详情" 之间存在明显空档。
                  duration: const Duration(milliseconds: 170),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, child) => Opacity(
                    opacity: t,
                    child: Transform.translate(offset: Offset((1 - t) * 312, 0), child: child),
                  ),
                  child: InspectorPanel(
                    lib: lib,
                    thumbs: widget.thumbs,
                    floating: true,
                    onOpen: _openPreview,
                    onClose: () => setState(() {
                      _showInspector = false;
                      _inspectorAuto = false;
                    }),
                  ),
                ),
              ),
            if (_toast != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 26,
                child: IgnorePointer(
                  child: Center(child: ToastView(message: _toast!)),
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
                    child: AttentionOfferCard(key: const ValueKey('attn-offer'), lib: lib),
                  ),
                ),
              ),
            if (_previewOpen && _previewList.isNotEmpty)
              Positioned.fill(
                child: PreviewOverlay(
                  lib: lib,
                  thumbs: widget.thumbs,
                  list: _previewList,
                  index: _previewIndex,
                  onClose: _closePreview,
                  onIndex: (index) {
                    setState(() => _previewIndex = index);
                    lib.markViewed(_previewList[index]);
                  },
                ),
              ),
          ],
        ),
      ),
    ));
  }
}

/* ------------------------------------------------------------
   sidebar
------------------------------------------------------------ */
class Sidebar extends StatelessWidget {
  const Sidebar({
    super.key,
    required this.lib,
    required this.onAddFolder,
    this.collapsed = false,
    this.onToggleCollapsed,
  });
  final Library lib;
  final VoidCallback onAddFolder;
  /// 双形态：折叠后只留图标（64 宽），把横向空间让给内容。
  final bool collapsed;
  final VoidCallback? onToggleCollapsed;

  @override
  Widget build(BuildContext context) {
    final counts = lib.counts();
    // 侧栏只认「钉固」：没钉过的集合一律不出现在导航里，避免侧栏被
    // 二三十个自动集合淹没。钉固读取实时状态，不依赖集合重算。
    final pinnedCollections = lib
        .buildCollections()
        .where((v) => lib.isPinned(v.collection.id) && !v.collection.hidden)
        .toList();

    return Container(
      clipBehavior: Clip.hardEdge,
      decoration: const BoxDecoration(
        border: Border(right: BorderSide(color: Pal.line)),
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF0E1114), Pal.bg]),
      ),
      child: collapsed
          ? _collapsedBody(counts, pinnedCollections)
          : _expandedBody(counts, pinnedCollections),
    );
  }

  /* ---------------- 展开形态 ---------------- */

  Widget _expandedBody(Map<String, int> counts, List<CollectionView> pinnedCollections) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 10, 14),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: Pal.accentLine.withValues(alpha: 0.5)),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF33291B), Color(0xFF171B21)],
                  ),
                ),
                alignment: Alignment.center,
                child: const Text('M', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Pal.accent)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Mediary', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Pal.text, letterSpacing: 0.2)),
                    Text('ONE LIBRARY · EVERY FORMAT', style: Tx.faint.copyWith(fontSize: 8, letterSpacing: 1.4)),
                  ],
                ),
              ),
              if (onToggleCollapsed != null)
                SoftIconButton(icon: Icons.chevron_left, size: 24, tooltip: '折叠侧栏', onTap: onToggleCollapsed!),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(9, 6, 9, 6),
                child: Text('媒体库', style: TextStyle(fontSize: 9.5, letterSpacing: 2, color: Pal.text4)),
              ),
              for (final page in kPages)
                _NavItem(
                  icon: page.icon,
                  label: page.label,
                  count: page.id == 'collections'
                      ? lib.buildCollections().length
                      : page.id == 'recent'
                          ? lib.recentBadgeCount
                          : counts[page.id],
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              const SizedBox(height: 14),
              const Padding(
                padding: EdgeInsets.fromLTRB(9, 6, 9, 6),
                child: Text('分类', style: TextStyle(fontSize: 9.5, letterSpacing: 2, color: Pal.text4)),
              ),
              for (final page in kCenterPages)
                _NavItem(
                  icon: page.icon,
                  label: page.label,
                  count: counts['center:${page.id.substring(7)}'],
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              const SizedBox(height: 14),
              // 「集合」是一个可钉固的品类，不是自动铺开的清单：侧栏只留
              // 用户亲手钉住的集合，剩下的都在「内容集合」页里管理。
              Padding(
                padding: const EdgeInsets.fromLTRB(9, 6, 2, 6),
                child: Row(
                  children: [
                    const Text('集合', style: TextStyle(fontSize: 9.5, letterSpacing: 2, color: Pal.text4)),
                    const Spacer(),
                    SoftIconButton(
                      icon: Icons.tune,
                      size: 22,
                      onTap: () => lib.setPage('collections'),
                      tooltip: '管理集合与钉固',
                    ),
                  ],
                ),
              ),
              if (pinnedCollections.isEmpty)
                GestureDetector(
                  onTap: () => lib.setPage('collections'),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(4, 2, 4, 2),
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 9),
                    decoration: BoxDecoration(
                      color: const Color(0x06FFFFFF),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: Pal.line),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.push_pin_outlined, size: 12, color: Pal.text4),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text('还没有钉固的集合\n在内容集合卡片的「⋯」里钉固',
                              style: Tx.faint.copyWith(fontSize: 10, height: 1.55)),
                        ),
                      ],
                    ),
                  ),
                )
              else
                for (final view in pinnedCollections)
                  _NavItem(
                    icon: view.collection.tag
                        ? Icons.tag
                        : view.collection.smart
                            ? Icons.auto_awesome
                            : Icons.folder_special,
                    label: view.collection.name,
                    count: view.count,
                    active: lib.page == 'col:${view.collection.id}',
                    onTap: () {
                      lib.recordCollectionOpen(view.collection.id);
                      lib.setPage('col:${view.collection.id}');
                    },
                  ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.fromLTRB(9, 6, 2, 6),
                child: Row(
                  children: [
                    const Text('文件夹', style: TextStyle(fontSize: 9.5, letterSpacing: 2, color: Pal.text4)),
                    const Spacer(),
                    SoftIconButton(icon: Icons.add, size: 22, onTap: onAddFolder, tooltip: '添加文件夹'),
                  ],
                ),
              ),
              if (lib.sources.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(9, 2, 9, 8),
                  child: Text('还没有目录\n添加一个文件夹开始索引', style: TextStyle(fontSize: 10.5, color: Pal.text4, height: 1.7)),
                )
              else
                for (final source in lib.sources)
                  _SourceItem(
                    lib: lib,
                    id: source.id,
                    name: source.name,
                    count: lib.items.where((i) => i.sourceId == source.id).length,
                    active: lib.page == 'source:${source.id}',
                    isDemo: source.isDemo,
                  ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: Pal.line)),
            color: Color(0x05FFFFFF),
          ),
          child: Column(
            children: [
              GestureDetector(
                onTap: lib.scanning ? null : onAddFolder,
                child: Container(
                  height: 34,
                  decoration: BoxDecoration(
                    color: const Color(0x1FE8B473),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: Pal.accentLine),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (lib.scanning)
                        const SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 1.6, color: Pal.accent2))
                      else
                        const Icon(Icons.folder_open, size: 14, color: Pal.accent2),
                      const SizedBox(width: 7),
                      Text(lib.scanning ? '正在更新…' : '添加文件夹', style: const TextStyle(fontSize: 12, color: Pal.accent2)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  // 媒体库口径：先看能欣赏多少内容，而不是文件总数。
                  Text(
                    '视觉 ${lib.centerCount(MediaCenter.visual)} · 听觉 ${lib.centerCount(MediaCenter.audio)}',
                    style: Tx.faint.copyWith(fontSize: 10),
                  ),
                  Text('其它可预览 ${lib.centerCount(MediaCenter.other)}',
                      style: Tx.faint.copyWith(fontSize: 10)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /* ---------------- 折叠形态（只剩图标，靠 tooltip 认名） ---------------- */

  Widget _collapsedBody(Map<String, int> counts, List<CollectionView> pinnedCollections) {
    return Column(
      children: [
        SizedBox(
          height: 68,
          child: Center(
            child: Tooltip(
              message: '展开侧栏',
              waitDuration: const Duration(milliseconds: 300),
              child: GestureDetector(
                onTap: onToggleCollapsed,
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: Pal.accentLine.withValues(alpha: 0.5)),
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF33291B), Color(0xFF171B21)],
                    ),
                  ),
                  alignment: Alignment.center,
                  child: const Text('M', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Pal.accent)),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
            children: [
              for (final page in kPages)
                _NavIcon(
                  icon: page.icon,
                  label: page.label,
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              _GapRule(),
              for (final page in kCenterPages)
                _NavIcon(
                  icon: page.icon,
                  label: page.label,
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              _GapRule(),
              _NavIcon(
                icon: Icons.tune,
                label: '集合',
                active: lib.page == 'collections',
                onTap: () => lib.setPage('collections'),
              ),
              for (final view in pinnedCollections)
                _NavIcon(
                  icon: view.collection.tag
                      ? Icons.tag
                      : view.collection.smart
                          ? Icons.auto_awesome
                          : Icons.folder_special,
                  label: view.collection.name,
                  active: lib.page == 'col:${view.collection.id}',
                  onTap: () {
                    lib.recordCollectionOpen(view.collection.id);
                    lib.setPage('col:${view.collection.id}');
                  },
                ),
              if (lib.sources.isNotEmpty) _GapRule(),
              for (final source in lib.sources)
                _NavIcon(
                  icon: source.isDemo ? Icons.science_outlined : Icons.folder_outlined,
                  label: source.name,
                  active: lib.page == 'source:${source.id}',
                  onTap: () => lib.setPage('source:${source.id}'),
                ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: Pal.line)),
            color: Color(0x05FFFFFF),
          ),
          child: Center(
            child: _NavIcon(
              icon: lib.scanning ? Icons.hourglass_top : Icons.create_new_folder_outlined,
              label: lib.scanning ? '正在更新…' : '添加文件夹',
              active: false,
              onTap: lib.scanning ? null : onAddFolder,
            ),
          ),
        ),
      ],
    );
  }
}

class _GapRule extends StatelessWidget {
  const _GapRule();

  @override
  Widget build(BuildContext context) => Container(
        height: 1,
        margin: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
        color: Pal.line,
      );
}

/// 折叠侧栏里的一格：40×40 图标，hover/active 有底，名字靠 tooltip。
class _NavIcon extends StatefulWidget {
  const _NavIcon({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;

  @override
  State<_NavIcon> createState() => _NavIconState();
}

class _NavIconState extends State<_NavIcon> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    return Tooltip(
      message: widget.label,
      waitDuration: const Duration(milliseconds: 300),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            height: 34,
            margin: const EdgeInsets.only(bottom: 2),
            decoration: BoxDecoration(
              color: active ? Pal.accentSoft : (_hover ? const Color(0x08FFFFFF) : Colors.transparent),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: active ? Pal.accentLine : Colors.transparent),
            ),
            child: Icon(widget.icon, size: 16, color: active ? Pal.accent : Pal.text3),
          ),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------
   「最近」的两条时间线：查看详情 / 打开预览
------------------------------------------------------------ */
class _RecentModes extends StatelessWidget {
  const _RecentModes({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    Widget chip(String id, String label, int n) {
      final active = lib.recentMode == id;
      return GestureDetector(
        onTap: () => lib.setRecentMode(id),
        child: Container(
          margin: const EdgeInsets.only(right: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active ? Pal.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: active ? Pal.accentLine : Pal.line),
          ),
          child: Text('$label $n', style: Tx.dim.copyWith(color: active ? Pal.accent2 : Pal.text3)),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
      child: Row(
        children: [
          chip('viewed', '最近查看', lib.recentViewedCount),
          chip('previewed', '最近预览', lib.recentPreviewedCount),
          const Spacer(),
          Text('查看 = 打开过详情（信息面板）· 预览 = 打开过大图',
              style: Tx.faint.copyWith(fontSize: 9.5)),
        ],
      ),
    );
  }
}

/* ------------------------------------------------------------
   关注度：默认只降权，阈值由用户在每个视图里自己抬起来
------------------------------------------------------------ */
class _AttentionMenu extends StatelessWidget {
  const _AttentionMenu({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final cut = lib.attentionCutHere;
    return MenuAnchor(
      style: menuStyle(),
      menuChildren: [_AttentionPanel(lib: lib)],
      builder: (context, controller, child) {
        return ToolButton(
          icon: Icons.auto_awesome,
          label: '关注度',
          active: cut > 0 || lib.attentionShowHidden,
          tooltip: cut > 0 ? '本视图隐藏关注度低于 $cut 的文件' : '本视图只降权，不隐藏',
          onTap: () => controller.isOpen ? controller.close() : controller.open(),
        );
      },
    );
  }
}

class _AttentionPanel extends StatefulWidget {
  const _AttentionPanel({required this.lib});
  final Library lib;

  @override
  State<_AttentionPanel> createState() => _AttentionPanelState();
}

class _AttentionPanelState extends State<_AttentionPanel> {
  late double _cut;

  @override
  void initState() {
    super.initState();
    _cut = widget.lib.attentionCutHere.toDouble();
  }

  Widget _check(bool on) => Icon(
        on ? Icons.check_box : Icons.check_box_outline_blank,
        size: 14,
        color: on ? Pal.accent : Pal.text4,
      );

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final cutValue = _cut.round();
    final hidden = lib.attentionHiddenCount;
    return SizedBox(
      width: 312,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('「${lib.view.label}」的关注度', style: Tx.body2.copyWith(color: Pal.text)),
            const SizedBox(height: 3),
            Text('分数由路径、体积、尺寸、同目录文件数和你的查看行为算出，只影响展示。',
                style: Tx.faint.copyWith(fontSize: 9.5, height: 1.5)),
            const SizedBox(height: 10),
            Row(
              children: [
                Text('隐藏阈值', style: Tx.faint.copyWith(fontSize: 10)),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                    ),
                    child: Slider(
                      value: _cut,
                      min: 0,
                      max: 60,
                      divisions: 12,
                      activeColor: Pal.accent,
                      inactiveColor: Pal.line,
                      onChanged: (v) => setState(() => _cut = v),
                      onChangeEnd: (v) => lib.setAttentionCut(v.round()),
                    ),
                  ),
                ),
                SizedBox(
                  width: 34,
                  child: Text('$cutValue', textAlign: TextAlign.right, style: Tx.faint.copyWith(fontSize: 10.5)),
                ),
              ],
            ),
            Text(
              cutValue == 0
                  ? '不隐藏：低关注度只排到每组末尾'
                  : '关注度低于 $cutValue 的文件在本视图里看不见（等于隐藏）',
              style: Tx.faint.copyWith(fontSize: 9.5, height: 1.5, color: cutValue > 0 ? Pal.accent2 : Pal.text4),
            ),
            const SizedBox(height: 8),
            GestureDetector(
              onTap: lib.toggleAttentionShown,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    _check(lib.attentionShowHidden),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('显示隐藏的文件（本视图藏了 $hidden 个）',
                          style: Tx.body2.copyWith(color: lib.attentionShowHidden ? Pal.text2 : Pal.text3)),
                    ),
                  ],
                ),
              ),
            ),
            GestureDetector(
              onTap: lib.toggleAttentionSink,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    _check(lib.attentionSink && lib.sortId != 'attention'),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                          lib.sortId == 'attention'
                              ? '低关注度排到末尾（已按关注度排序）'
                              : '低关注度排到每组末尾',
                          style: Tx.body2.copyWith(color: lib.attentionSink ? Pal.text2 : Pal.text3)),
                    ),
                  ],
                ),
              ),
            ),
            // 排序统一走工具栏的「排序」菜单：关注度面板只负责阈值与降权规则。
            // 这里原来还有一条「按关注度排序 · 高→低」，与排序菜单重复，已去掉。
            const Divider(height: 12, color: Pal.line),
            Row(
              children: [
                GestureDetector(
                  onTap: () {
                    setState(() => _cut = 0);
                    lib.setAttentionCut(0);
                  },
                  child: Text('本视图恢复只降权', style: Tx.faint.copyWith(color: Pal.accent2, fontSize: 10.5)),
                ),
                const SizedBox(width: 12),
                GestureDetector(
                  onTap: lib.applyAttentionCutToAllViews,
                  child: Text('应用到所有视图', style: Tx.faint.copyWith(fontSize: 10.5)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 首次进入一个视图时的询问：默认只降权，要不要改成隐藏。
class AttentionOfferCard extends StatelessWidget {
  const AttentionOfferCard({super.key, required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final view = LibraryView.values.firstWhere(
      (v) => v.name == lib.attnOfferView,
      orElse: () => lib.view,
    );
    final n = lib.lowAttentionInView;
    return Container(
      width: 520,
      padding: const EdgeInsets.fromLTRB(16, 13, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xF214181E),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: Pal.accentLine),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome, size: 14, color: Pal.accent),
              const SizedBox(width: 7),
              Text('「${view.label}」里有 $n 个文件关注度很低', style: Tx.body2.copyWith(color: Pal.text)),
            ],
          ),
          const SizedBox(height: 5),
          Text('多半是应用缓存、图标素材、构建产物。默认只把它们排到末尾，不隐藏。',
              style: Tx.faint.copyWith(fontSize: 9.5, height: 1.5)),
          const SizedBox(height: 11),
          Row(
            children: [
              _OfferButton(
                label: '在本视图隐藏它们',
                filled: true,
                onTap: () => lib.answerAttentionOffer(true),
              ),
              const SizedBox(width: 8),
              _OfferButton(label: '只降权', onTap: () => lib.answerAttentionOffer(false)),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: lib.dismissAttentionOffer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                  child: Text('以后再说', style: Tx.faint.copyWith(fontSize: 10.5)),
                ),
              ),
              const Spacer(),
              Text('可在「关注度」里随时改', style: Tx.faint.copyWith(fontSize: 9)),
            ],
          ),
        ],
      ),
    );
  }
}

class _OfferButton extends StatelessWidget {
  const _OfferButton({required this.label, required this.onTap, this.filled = false});
  final String label;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: filled ? Pal.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: filled ? Pal.accentLine : Pal.line),
        ),
        child: Text(label, style: Tx.dim.copyWith(color: filled ? Pal.accent2 : Pal.text3, fontSize: 10.5)),
      ),
    );
  }
}

/* ------------------------------------------------------------
   当前视图的文件类型过滤（kind 级，只影响这一个视图）
------------------------------------------------------------ */
class _TypeMenu extends StatelessWidget {
  const _TypeMenu({required this.lib, required this.view});
  final Library lib;
  final LibraryView view;

  @override
  Widget build(BuildContext context) {
    final hidden = lib.viewHiddenKindCount;
    return MenuAnchor(
      style: menuStyle(),
      menuChildren: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: SizedBox(
            width: 246,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('「${view.label}」只看这些类型', style: Tx.body2.copyWith(color: Pal.text)),
                const SizedBox(height: 3),
                Text('只作用于当前视图，不动全局设置；文件仍在索引里。',
                    style: Tx.faint.copyWith(fontSize: 9.5, height: 1.5)),
              ],
            ),
          ),
        ),
        for (final g in kCollectedKindGroups)
          GestureDetector(
            onTap: () {
              if (!lib.isKindGloballyShown(g.kind)) {
                lib.toast('「${g.kind.label}」在全局设置里被隐藏，先去设置里打开');
                return;
              }
              lib.toggleKindInView(g.kind);
            },
            child: Container(
              width: 286,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  Icon(g.kind.icon, size: 13, color: lib.isKindShownHere(g.kind) ? Pal.accent2 : Pal.text4),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(g.kind.label,
                        style: Tx.body2.copyWith(color: lib.isKindShownHere(g.kind) ? Pal.text2 : Pal.text4)),
                  ),
                  Text('${g.exts.length} 种', style: Tx.faint.copyWith(fontSize: 9.5)),
                  const SizedBox(width: 6),
                  Icon(
                    lib.isKindShownHere(g.kind) ? Icons.check_box : Icons.check_box_outline_blank,
                    size: 14,
                    color: lib.isKindShownHere(g.kind) ? Pal.accent : Pal.text4,
                  ),
                ],
              ),
            ),
          ),
        const Divider(height: 12, color: Pal.line),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
          child: Row(
            children: [
              GestureDetector(
                onTap: lib.showAllKindsInView,
                child: Text('本视图全部显示', style: Tx.faint.copyWith(color: Pal.accent2, fontSize: 10.5)),
              ),
              const SizedBox(width: 12),
              GestureDetector(
                onTap: lib.clearViewKindOverride,
                child: Text('跟随全局', style: Tx.faint.copyWith(fontSize: 10.5)),
              ),
            ],
          ),
        ),
      ],
      builder: (context, controller, child) {
        return ToolButton(
          icon: Icons.filter_alt_outlined,
          label: '类型',
          active: hidden > 0,
          tooltip: hidden > 0 ? '本视图隐藏了 $hidden 个类型' : '配置本视图显示的文件类型',
          onTap: () => controller.isOpen ? controller.close() : controller.open(),
        );
      },
    );
  }
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.count,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final int? count;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          margin: const EdgeInsets.only(bottom: 1),
          height: 31,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: active ? Pal.accentSoft : (_hover ? const Color(0x08FFFFFF) : Colors.transparent),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(widget.icon, size: 15, color: active ? Pal.accent : Pal.text3),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: active ? Colors.white : Pal.text2),
                ),
              ),
              if (widget.count != null && widget.count! > 0)
                Text('${widget.count}', style: Tx.faint.copyWith(fontSize: 10.5, color: active ? Pal.accent : Pal.text4)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceItem extends StatefulWidget {
  const _SourceItem({
    required this.lib,
    required this.id,
    required this.name,
    required this.count,
    required this.active,
    this.isDemo = false,
  });
  final Library lib;
  final String id;
  final String name;
  final int count;
  final bool active;
  final bool isDemo;

  @override
  State<_SourceItem> createState() => _SourceItemState();
}

class _SourceItemState extends State<_SourceItem> {
  bool _hover = false;

  Future<void> _confirmRemove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: const Text('移出这个文件夹？', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: Text('只会从媒体库移除索引，不会删除或修改「${widget.name}」中的任何文件。', style: Tx.dim),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('移除', style: TextStyle(color: Pal.accent))),
        ],
      ),
    );
    if (confirmed == true) widget.lib.removeSource(widget.id);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: () => widget.lib.setPage('source:${widget.id}'),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          margin: const EdgeInsets.only(bottom: 1),
          height: 31,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: widget.active ? Pal.accentSoft : (_hover ? const Color(0x08FFFFFF) : Colors.transparent),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: widget.isDemo ? const Color(0xFF8EC7FF) : Pal.green,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: widget.active ? Colors.white : Pal.text2),
                ),
              ),
              if (_hover)
                GestureDetector(
                  onTap: _confirmRemove,
                  child: const Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Icon(Icons.close, size: 11, color: Pal.text3),
                  ),
                )
              else
                Text('${widget.count}', style: Tx.faint.copyWith(fontSize: 10.5)),
            ],
          ),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------
   toolbar
------------------------------------------------------------ */
class Toolbar extends StatelessWidget {
  const Toolbar({
    super.key,
    required this.lib,
    required this.searchCtrl,
    required this.searchFocus,
    required this.showInspector,
    required this.onToggleInspector,
    required this.onSearchChanged,
  });

  final Library lib;
  final TextEditingController searchCtrl;
  final FocusNode searchFocus;
  final bool showInspector;
  final VoidCallback onToggleInspector;
  final void Function(String) onSearchChanged;

  @override
  Widget build(BuildContext context) {
    final isLibrary = lib.page != 'recap' && lib.page != 'collections' && lib.page != 'settings';
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 16, 20, 10),
      child: Row(
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(child: Text(lib.pageTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.h1)),
                const SizedBox(width: 10),
                Text(
                  lib.viewLoading
                      ? '已扫描 ${lib.viewScanned}/${lib.viewSourceTotal} · 已匹配 ${lib.viewMatched}'
                      : '${lib.filteredTotal} 个文件',
                  style: Tx.faint,
                ),
              ],
            ),
          ),
          // 集合页头部直接给钉固开关：钉固=出现在左侧栏，这个因果关系
          // 必须在用户看得见的地方成立，而不是藏在菜单里。
          if (lib.page.startsWith('col:')) ...[
            ToolButton(
              icon: lib.isPinned(lib.page.substring(4)) ? Icons.push_pin : Icons.push_pin_outlined,
              iconOnly: true,
              active: lib.isPinned(lib.page.substring(4)),
              tooltip: lib.isPinned(lib.page.substring(4)) ? '取消钉固（从侧栏移除）' : '钉固到左侧栏',
              onTap: () {
                final id = lib.page.substring(4);
                final nowPinned = !lib.isPinned(id);
                lib.toggleCollectionPin(id);
                lib.toast(nowPinned ? '已钉固到左侧栏' : '已取消钉固，侧栏不再显示');
              },
            ),
            const SizedBox(width: 8),
          ],
          // search
          Container(
            width: 226,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: Pal.bg2,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: searchFocus.hasFocus ? Pal.accentLine : Pal.line),
            ),
            child: Row(
              children: [
                const Icon(Icons.search, size: 14, color: Pal.text4),
                const SizedBox(width: 7),
                Expanded(
                  child: TextField(
                    controller: searchCtrl,
                    focusNode: searchFocus,
                    onChanged: onSearchChanged,
                    cursorColor: Pal.accent,
                    style: Tx.dim.copyWith(color: Pal.text),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '搜索文件名、路径、标签…',
                      hintStyle: TextStyle(fontSize: 11.5, color: Pal.text4),
                    ),
                  ),
                ),
                if (lib.query.isNotEmpty)
                  GestureDetector(
                    onTap: () {
                      searchCtrl.clear();
                      lib.setQuery('');
                    },
                    child: const Icon(Icons.close, size: 13, color: Pal.text4),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isLibrary) ...[
          _TypeMenu(lib: lib, view: lib.view),
          const SizedBox(width: 8),
          _AttentionMenu(lib: lib),
          const SizedBox(width: 8),
          MenuAnchor(
            style: menuStyle(),
            menuChildren: [
              _FilterPanel(lib: lib),
            ],
            builder: (context, controller, child) {
              return ToolButton(
                icon: Icons.filter_list,
                label: '筛选',
                active: lib.activeFilterCount > 0,
                onTap: () => controller.isOpen ? controller.close() : controller.open(),
              );
            },
          ),
          const SizedBox(width: 8),
          MenuAnchor(
            style: menuStyle(),
            menuChildren: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text('排序方式', style: Tx.faint.copyWith(letterSpacing: 1.4)),
              ),
              for (final sort in kSorts)
                MenuItemButton(
                  onPressed: () => lib.setSort(sort.id),
                  child: SizedBox(
                    width: 210,
                    child: Row(
                      children: [
                        Expanded(child: Text(sort.label, style: Tx.body2.copyWith(color: lib.sortId == sort.id ? Pal.accent2 : Pal.text2))),
                        if (lib.sortId == sort.id) const Icon(Icons.check, size: 13, color: Pal.accent),
                      ],
                    ),
                  ),
                ),
            ],
            builder: (context, controller, child) {
              final current = kSorts.firstWhere((s) => s.id == lib.sortId, orElse: () => kSorts.first);
              return ToolButton(
                icon: Icons.swap_vert,
                label: current.label.split(' · ').first,
                onTap: () => controller.open(),
              );
            },
          ),
          const SizedBox(width: 8),
          // 中心页的结构由中心自己决定（按类型），不给一个用不上的分组开关。
          if (!lib.page.startsWith('center:')) ...[
          MenuAnchor(
            style: menuStyle(),
            menuChildren: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text('分组方式', style: Tx.faint.copyWith(letterSpacing: 1.4)),
              ),
              for (final g in kGroupModes)
                MenuItemButton(
                  onPressed: () => lib.setGroupMode(g.id),
                  child: SizedBox(
                    width: 240,
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(g.label, style: Tx.body2.copyWith(color: lib.groupId == g.id ? Pal.accent2 : Pal.text2)),
                              const SizedBox(height: 2),
                              Text(g.hint, style: Tx.faint.copyWith(fontSize: 9.5)),
                            ],
                          ),
                        ),
                        if (lib.groupId == g.id) const Icon(Icons.check, size: 13, color: Pal.accent),
                      ],
                    ),
                  ),
                ),
            ],
            builder: (context, controller, child) {
              final current = kGroupModes.firstWhere((g) => g.id == lib.groupId, orElse: () => kGroupModes.first);
              return ToolButton(
                icon: Icons.segment,
                label: current.label,
                active: lib.groupId != 'none',
                onTap: () => controller.isOpen ? controller.close() : controller.open(),
              );
            },
          ),
          const SizedBox(width: 8),
          ],
          Container(
            height: 32,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: Pal.bg2,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: Pal.line),
            ),
            child: Row(
              children: [
                _ViewButton(icon: _ViewGlyph(ViewGlyph.waterfallCol, active: lib.view == LibraryView.waterfall), active: lib.view == LibraryView.waterfall, onTap: () => lib.setView(LibraryView.waterfall), tooltip: '列宽瀑布流 · 竖图友好'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.waterfallRow, active: lib.view == LibraryView.masonry), active: lib.view == LibraryView.masonry, onTap: () => lib.setView(LibraryView.masonry), tooltip: '行式瀑布流 · 高度一致'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.grid, active: lib.view == LibraryView.grid), active: lib.view == LibraryView.grid, onTap: () => lib.setView(LibraryView.grid), tooltip: '整齐网格'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.timeline, active: lib.view == LibraryView.timeline), active: lib.view == LibraryView.timeline, onTap: () => lib.setView(LibraryView.timeline), tooltip: '时间轴'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.folder, active: lib.view == LibraryView.folder), active: lib.view == LibraryView.folder, onTap: () => lib.setView(LibraryView.folder), tooltip: '文件夹'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.list, active: lib.view == LibraryView.list), active: lib.view == LibraryView.list, onTap: () => lib.setView(LibraryView.list), tooltip: '列表'),
              ],
            ),
          ),
          ],
          const SizedBox(width: 8),
          ToolButton(
            icon: Icons.vertical_split,
            iconOnly: true,
            // 视图图标缩到 13px 后，Material 字形（~80% 名义尺寸）要用 16
            // 才能和它们视觉等大。
            iconSize: 16,
            active: showInspector,
            tooltip: '信息面板',
            onTap: onToggleInspector,
          ),
        ],
      ),
    );
  }
}

MenuStyle menuStyle() {
  return const MenuStyle(
    backgroundColor: WidgetStatePropertyAll(Color(0xFF14181E)),
    elevation: WidgetStatePropertyAll(24),
    shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(11)))),
    padding: WidgetStatePropertyAll(EdgeInsets.all(6)),
  );
}

class _ViewButton extends StatelessWidget {
  const _ViewButton({required this.icon, required this.active, required this.onTap, required this.tooltip});
  final Widget icon;
  final bool active;
  final VoidCallback onTap;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 28,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? Pal.bg4 : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: icon,
        ),
      ),
    );
  }
}

/// 视图图标的几何种类。六个图标全部手绘，不再混用 Material 图标。
class ViewGlyph {
  const ViewGlyph._();
  static const waterfallCol = 0;
  static const waterfallRow = 1;
  static const grid = 2;
  static const timeline = 3;
  static const folder = 4;
  static const list = 5;
}

/// 视图图标：六个形态用同一套几何规格手绘。
///
/// 之前是「两个手绘 + 四个 Material」，两个毛病：Material 图标在 14px 下的
/// 实际笔画只有 11–12px，和 15px 的手绘块并排明显小一号；而日历、网格、列表、
/// 文件夹在 14px 下都退化成「一排小方块」，互相糊。现在统一到同一画布与间距：
/// 15×15、圆角 1.1、块间距 1.5–2.4，六个图标的墨迹面积与笔画粗细一致。
class _ViewGlyph extends StatelessWidget {
  const _ViewGlyph(this.kind, {required this.active});
  final int kind;
  final bool active;

  static const double _side = 15;
  static const double _draw = 13;
  static const double _r = 1.1;

  @override
  Widget build(BuildContext context) {
    final c = active ? Pal.text : Pal.text4;
    Widget b(double w, double h) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(_r)),
        );
    // 几何仍按 15×15 设计稿画，整体等比缩到 13×13 呈现：
    // 六个图标一次性同步变小，比例关系不动。
    Widget canvas({required Widget child}) => SizedBox(
          width: _draw,
          height: _draw,
          child: FittedBox(
            child: SizedBox(width: _side, height: _side, child: child),
          ),
        );

    switch (kind) {
      // 列宽瀑布流：三列等宽、列高参差（竖图友好）。
      case ViewGlyph.waterfallCol:
        return canvas(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              b(3.6, 8.5),
              const SizedBox(width: 2.1),
              b(3.6, 15),
              const SizedBox(width: 2.1),
              b(3.6, 6.0),
            ],
          ),
        );

      // 行式瀑布流：三行等高、行内块宽不一。
      case ViewGlyph.waterfallRow:
        return canvas(
          child: Column(
            children: [
              Row(children: [b(9, 3.6), const SizedBox(width: 2.1), b(3.9, 3.6)]),
              const SizedBox(height: 2.1),
              Row(children: [b(3.9, 3.6), const SizedBox(width: 2.1), b(9, 3.6)]),
              const SizedBox(height: 2.1),
              Row(children: [b(6.2, 3.6), const SizedBox(width: 2.1), b(6.7, 3.6)]),
            ],
          ),
        );

      // 整齐网格：2×2 等大方块，边长与间距等比，和瀑布流的参差形成对照。
      case ViewGlyph.grid:
        return canvas(
          child: Column(
            children: [
              Row(children: [b(6.4, 6.4), const SizedBox(width: 2.2), b(6.4, 6.4)]),
              const SizedBox(height: 2.2),
              Row(children: [b(6.4, 6.4), const SizedBox(width: 2.2), b(6.4, 6.4)]),
            ],
          ),
        );

      // 时间轴：月历本——顶部两个装订钉 + 装订条 + 两排日期格（3×2）。
      // 有了钉子才不会读成「表格」；和网格的区别在宽横幅，和列表的区别在方格。
      case ViewGlyph.timeline:
        return canvas(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                const SizedBox(width: 3.4),
                b(1.4, 1.4),
                const SizedBox(width: 5.3),
                b(1.4, 1.4),
              ]),
              b(15, 3.2),
              const SizedBox(height: 1.7),
              Row(children: [
                b(4.0, 3.5),
                const SizedBox(width: 1.5),
                b(4.0, 3.5),
                const SizedBox(width: 1.5),
                b(4.0, 3.5),
              ]),
              const SizedBox(height: 1.7),
              Row(children: [
                b(4.0, 3.5),
                const SizedBox(width: 1.5),
                b(4.0, 3.5),
                const SizedBox(width: 1.5),
                b(4.0, 3.5),
              ]),
            ],
          ),
        );

      // 文件夹：标签页 + 主体，两个圆角块叠出轮廓。宽度顶满、比别的矮一点点，
      // 这是文件夹本身的形状，视觉面积与其余图标对齐。
      case ViewGlyph.folder:
        return canvas(
          child: Stack(
            children: [
              Positioned(left: 0, top: 1.4, child: b(7.2, 3.0)),
              Positioned(left: 0, top: 3.2, child: b(15, 10.2)),
            ],
          ),
        );

      // 列表：三行「小图标 + 文本条」。
      default:
        return canvas(
          child: Column(
            children: [
              Row(children: [b(3.4, 3.4), const SizedBox(width: 1.9), b(9.7, 3.4)]),
              const SizedBox(height: 2.4),
              Row(children: [b(3.4, 3.4), const SizedBox(width: 1.9), b(9.7, 3.4)]),
              const SizedBox(height: 2.4),
              Row(children: [b(3.4, 3.4), const SizedBox(width: 1.9), b(9.7, 3.4)]),
            ],
          ),
        );
    }
  }
}

class _FilterPanel extends StatelessWidget {
  const _FilterPanel({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 292,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Group(label: '文件类型', children: [
              _FilterChip(label: '照片', active: lib.filterCategory == 'photo', onTap: () => lib.toggleFilter('category', 'photo')),
              _FilterChip(label: '视频', active: lib.filterCategory == 'video', onTap: () => lib.toggleFilter('category', 'video')),
              _FilterChip(label: '音频', active: lib.filterCategory == 'audio', onTap: () => lib.toggleFilter('category', 'audio')),
              _FilterChip(label: '文档', active: lib.filterCategory == 'document', onTap: () => lib.toggleFilter('category', 'document')),
              _FilterChip(label: '代码', active: lib.filterCategory == 'code', onTap: () => lib.toggleFilter('category', 'code')),
              _FilterChip(label: '其他', active: lib.filterCategory == 'other', onTap: () => lib.toggleFilter('category', 'other')),
            ]),
            _Group(label: '大小', children: [
              _FilterChip(label: '< 1 MB', active: lib.filterSize == 'small', onTap: () => lib.toggleFilter('size', 'small')),
              _FilterChip(label: '1–20 MB', active: lib.filterSize == 'mid', onTap: () => lib.toggleFilter('size', 'mid')),
              _FilterChip(label: '20–100 MB', active: lib.filterSize == 'big', onTap: () => lib.toggleFilter('size', 'big')),
              _FilterChip(label: '> 100 MB', active: lib.filterSize == 'huge', onTap: () => lib.toggleFilter('size', 'huge')),
            ]),
            _Group(label: '修改时间', children: [
              _FilterChip(label: '今天', active: lib.filterTime == 'today', onTap: () => lib.toggleFilter('time', 'today')),
              _FilterChip(label: '近 7 天', active: lib.filterTime == 'week', onTap: () => lib.toggleFilter('time', 'week')),
              _FilterChip(label: '近 30 天', active: lib.filterTime == 'month', onTap: () => lib.toggleFilter('time', 'month')),
              _FilterChip(label: '近一年', active: lib.filterTime == 'year', onTap: () => lib.toggleFilter('time', 'year')),
            ]),
            _Group(label: '其它', children: [
              _FilterChip(label: '只看收藏', active: lib.filterFav, onTap: () => lib.toggleFilter('fav')),
            ]),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: lib.clearFilters,
                    child: Container(
                      height: 30,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Pal.bg3,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Pal.line),
                      ),
                      child: Text('清除筛选', style: Tx.faint.copyWith(color: Pal.text2)),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.label, required this.children});
  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 4, 2, 6),
            child: Text(label, style: Tx.faint.copyWith(letterSpacing: 1.2)),
          ),
          Wrap(spacing: 5, runSpacing: 5, children: children),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: active ? Pal.accentSoft : const Color(0x08FFFFFF),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: active ? Pal.accentLine : Pal.line),
        ),
        child: Text(label, style: Tx.faint.copyWith(color: active ? Pal.accent2 : Pal.text2)),
      ),
    );
  }
}

/* ------------------------------------------------------------
   chips + status
------------------------------------------------------------ */
class FilterChips extends StatelessWidget {
  const FilterChips({super.key, required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final chips = <String, VoidCallback>{};
    if (lib.query.isNotEmpty) chips['搜索：${lib.query}'] = () => lib.setQuery('');
    if (lib.filterCategory != null) chips['类型：${_catLabel(lib.filterCategory!)}'] = () => lib.toggleFilter('category', lib.filterCategory);
    if (lib.filterFav) chips['只看收藏'] = () => lib.toggleFilter('fav');
    if (lib.filterSize != null) chips['大小：${_sizeLabel(lib.filterSize!)}'] = () => lib.toggleFilter('size', lib.filterSize);
    if (lib.filterTime != null) chips['时间：${_timeLabel(lib.filterTime!)}'] = () => lib.toggleFilter('time', lib.filterTime);
    if (lib.filterTag != null) chips['标签：#${lib.filterTag}'] = () => lib.toggleFilter('tag', lib.filterTag);
    // 文件类型显隐也是“过滤”的一种：点 × = 恢复展示全部类型。
    if (lib.hiddenTypes.isNotEmpty) {
      chips['已隐藏类型：.${lib.hiddenTypes.join(' .')}'] = lib.showAllTypes;
    }

    if (chips.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final entry in chips.entries)
            Container(
              height: 23,
              padding: const EdgeInsets.fromLTRB(9, 0, 5, 0),
              decoration: BoxDecoration(
                color: Pal.bg3,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Pal.line),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(entry.key, style: Tx.faint.copyWith(color: Pal.text2)),
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: entry.value,
                    child: const Icon(Icons.close, size: 11, color: Pal.text4),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _catLabel(String v) => switch (v) {
        'photo' => '照片',
        'video' => '视频',
        'audio' => '音频',
        'document' => '文档',
        'code' => '代码',
        _ => '其他',
      };
  String _sizeLabel(String v) => switch (v) {
        'small' => '< 1 MB',
        'mid' => '1–20 MB',
        'big' => '20–100 MB',
        _ => '> 100 MB',
      };
  String _timeLabel(String v) => switch (v) {
        'today' => '今天',
        'week' => '近 7 天',
        'month' => '近 30 天',
        _ => '近一年',
      };
}

class StatusBar extends StatelessWidget {
  const StatusBar({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.count,
    required this.loaded,
    required this.loading,
  });
  final Library lib;
  final ThumbEngine thumbs;
  final int count;
  final int loaded;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Pal.line)),
        color: Color(0x04FFFFFF),
      ),
      child: Row(
        children: [
          if (lib.scanning) ...[
            Container(
              width: 5,
              height: 5,
              decoration: const BoxDecoration(color: Pal.accent, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(lib.scanNote.isEmpty ? '正在索引…' : lib.scanNote, style: Tx.faint.copyWith(color: Pal.accent2)),
            const SizedBox(width: 14),
          ],
          Text(
            // 始终写清「显示」只是已展开的那部分，别把匹配总数当已渲染数。
            '${loading ? '整理中 · ' : ''}显示 $loaded / 已匹配 $count',
            style: Tx.faint.copyWith(fontSize: 10),
          ),
          const SizedBox(width: 14),
          if (lib.localOnline) ...[
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                color: lib.localScanning ? Pal.accent : const Color(0xFF6FD08C),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Text('本机 ${lib.localTotal}', style: Tx.faint.copyWith(fontSize: 10)),
            const SizedBox(width: 14),
          ],
          Text('预览就绪 ${lib.thumbnailReadyCount} · 暂不可用 ${lib.unavailableCount}', style: Tx.faint.copyWith(fontSize: 10)),
          const Spacer(),
          Text('空格预览 · ←→ 切换 · / 搜索 · F 收藏', style: Tx.faint.copyWith(fontSize: 10, color: Pal.text4)),
        ],
      ),
    );
  }
}
