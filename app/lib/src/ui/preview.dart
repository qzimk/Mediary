// MED-IARY CONTRACT
// 职责：承载预览浮层、媒体解码与播放器生命周期。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：Player/Controller/Codec/Image 必须成对释放；预览切换不得让后台解码失去取消。
// 回归：flutter test --no-pub test/preview_loading_test.dart test/embedded_preview_test.dart。
// END CONTRACT

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart'
    show
        FilteringTextInputFormatter,
        HardwareKeyboard,
        KeyDownEvent,
        LogicalKeyboardKey;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../classify.dart';
import '../design/placeholder.dart';
import '../design/tokens.dart';

import '../audio_quality.dart';
import '../library.dart';
import '../playback_engine.dart';
import '../play_queue.dart';
import '../core/errors/mediary_error.dart';
import '../core/playback_rate.dart';
import '../models.dart';
import '../perf/frames.dart';
import '../perf/tasks.dart';
import '../plat/dom.dart';
import '../plat/files.dart';
import '../plat/office_convert.dart';
import '../plat/pdf.dart';
import '../plat/thumbs.dart' show gunzipIfNeeded;
import '../plat/trace.dart';
import '../theme.dart';
import '../thumbs.dart';
import '../video_guard.dart';
import '../video_kernel.dart';
import '../imps/video_trial.dart';
import '../imps/exif.dart';
import '../imps/local_service.dart';
import '../imps/pptx_deck.dart';
import '../imps/zip.dart';
import 'common.dart';
import 'busy.dart';
import 'content_thumb.dart';
import 'feature_preview.dart';
import 'file_panel.dart';
import 'meta_editor.dart';
import 'preview_3d.dart';
import 'resizable_pane.dart';
import 'scroll_memory.dart';
import 'thumb_pace.dart';
import 'page_zoom.dart';
import 'viewer_surface.dart';

/// ------------------------------------------------------------
/// full-screen preview: one entry, provider per format
/// ------------------------------------------------------------
class PreviewOverlay extends StatefulWidget {
  const PreviewOverlay({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.list,
    required this.index,
    required this.onClose,
    required this.onIndex,
    required this.onSwitchItem,
    this.partial = false,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> list;
  final int index;
  final VoidCallback onClose;
  final void Function(int index) onIndex;

  /// 右栏「关联内容」点击：就地切换灯箱当前文件，不关闭灯箱。
  /// 目标不在当前胶片条里时，由调用方重新组织会话。
  final void Function(MediaItem item) onSwitchItem;

  /// 打开这一刻构视图还没跑完：`list` 只是用户看到的那一段，不是全集。
  /// 会一直跟到这个预览关掉——中途构视图跑完也不改口，因为 `list` 是快照。
  final bool partial;

  /// 取证通道：切灯箱页签（`preview` / `info`）。页签的位置随窗口宽度浮动，
  /// 注入鼠标点不准；这条通道只在预览开着时指向真实实现。
  static void Function(String tab)? debugTab;

  /// 取图证据用：把右栏设成某个宽度（220 / 268 / 520）。
  ///
  /// 宽度是跨会话偏好，靠注入鼠标拖把手来改，坐标会随 DPI 漂移；这条通道
  /// 只改内存与偏好，用来拍「不同宽度下按钮不截断、摘要可读」的图。
  static void Function(double w)? debugSetRailWidth;

  /// Esc 优先退出应用内全屏：全屏中返回 true（已处理），否则 false，
  /// 由 shell 继续走关闭影幕。影幕关着时为 null。
  static bool Function()? onEscapeKey;

  /// 文档放映翻页键优先于影幕切文件：放映中的方向键/空格/PageUp/
  /// PageDown/Home/End 先给当前文档翻页（PowerPoint 放映口径），
  /// 返回 true 表示已处理；无文档放映时为 null，方向键照常切文件。
  static bool Function(LogicalKeyboardKey key)? onPageKey;

  /// Alt+← 回退影幕内同目录/相似跳转：有来路栈返回 true 并退一层，
  /// 无栈返回 false，shell 照常切上一文件。影幕关着时为 null。
  static bool Function()? onBackKey;

  @override
  State<PreviewOverlay> createState() => _PreviewOverlayState();
}

/// 灯箱版式（贴面式版式）：
///
///   ┌───────────────────────────┬──────────┐
///   │                           │ 文件名   │
///   │        ‹    图    ›       │ 格式/大小 │
///   │                           │ 分辨率…  │
///   ├───────────────────────────┤          │
///   │ 胶片缩略条 · 序号 · 提示  │ 收藏/关闭 │
///   └───────────────────────────┴──────────┘
///
/// 和旧版的区别不是「换了几个按钮」，是把信息从「顶部一条横栏」搬到右侧竖栏：
/// 图本身占满左侧，底部只留能被眼睛扫到的胶片条，元数据竖着排，扫读比横排快。
class _PreviewOverlayState extends State<PreviewOverlay> {
  static const double _stripH = 96;
  static const double _cellW = 66;

  /// 右栏的宽度区间。下限 288：左右内边距 40 + 标签列 70 + 值列 178，
  /// 再窄信息行与动作行排版塌陷（2026-12-27 实测 220 塌）。
  static const double _railDefaultW = 288;
  static const double _railMinW = 288;
  static const double _railMaxW = 520;

  final ScrollController _strip = ScrollController();

  /// 打开预览分几拍挂载：0 = 壳 + 当前这一张，1 = 再加胶片条，2 = 再加右栏。
  ///
  /// 以前打开预览的那一帧要把整棵树一次建完——舞台、胶片条里一格格的缩略图、
  /// 右栏那二十来行元数据全在同一帧，实测单帧 build 236ms（S7 的红项）。
  /// 现在第一帧只出「壳 + 当前这一张」，随后隔帧补上胶片条与右栏：观感只差
  /// 两三帧（淡入本来就有 120ms），但每一帧的建树量都回到预算以内。
  ///
  /// 两处占位**不改布局**：右栏的 `Positioned` 宽度与胶片条那 96px 高度在
  /// 第 0 拍就已经占住，晚挂的只是内容，图不会先大后小跳一下。
  int _stage = 0;

  /// 右栏的开合与宽度都是跨会话偏好，和图库那侧的信息面板一样。
  bool _railOpen = true;

  /// 应用内全屏（2026-12-27 业主定）：影幕在应用窗口内占满，隐藏右栏、
  /// 页签与底部切换胶片条；不改变应用窗口大小（不用系统窗口全屏）。
  bool _fullscreen = false;
  double _railW = _railDefaultW;
  final ValueNotifier<double?> _railGhost = ValueNotifier<double?>(null);

  MediaItem get _item => widget.list[widget.index];

  /// 影幕内同目录/相似跳转的来路栈（与图库信息栏 inspectorBack 同口径）：
  /// 跳转压栈、跳回栈内文件截断防环、上限 40、已删文件跳过。
  final List<MediaItem> _relatedBack = [];

  void _relatedTap(MediaItem target) {
    final cur = _item;
    if (cur.id == target.id) return;
    final at = _relatedBack.indexWhere((e) => e.id == target.id);
    if (at >= 0) {
      _relatedBack.removeRange(at, _relatedBack.length);
    } else {
      _relatedBack.add(cur);
      if (_relatedBack.length > 40) _relatedBack.removeAt(0);
    }
    setState(() {});
    widget.onSwitchItem(target);
  }

  bool _relatedBackPop() {
    while (_relatedBack.isNotEmpty) {
      final prev = _relatedBack.removeLast();
      if (!widget.lib.items.any((e) => e.id == prev.id)) continue;
      setState(() {});
      widget.onSwitchItem(prev);
      return true;
    }
    return false;
  }

  static bool _isMd(MediaItem item) =>
      item.kind == MediaKind.markdown ||
      item.ext == 'md' ||
      item.ext == 'markdown';

  /// 分页文档（PDF + 演示稿/分页文档转换链）：顶层 Tab 用
  /// 「放映/阅读」替换「呈现」，共四 Tab，不再双层 Tab。
  static bool _isPagedDoc(MediaItem item) =>
      item.kind == MediaKind.office && kShowcaseExts.contains(item.ext);

  /// 文档模式由顶层 Tab 决定（放映=true），全局记住。
  bool _docSlideshow = lsGet('mediary.doc.mode.v1') != 'reading';

  @override
  void initState() {
    super.initState();
    PreviewOverlay.debugTab = _debugTab;
    PreviewOverlay.onBackKey = _relatedBackPop;
    PreviewOverlay.onEscapeKey = () {
      if (!_fullscreen) return false;
      setState(() => _fullscreen = false);
      return true;
    };
    PreviewOverlay.debugSetRailWidth = (double w) {
      if (!mounted) return;
      _commitRailW(w.clamp(_railMinW, _railMaxW));
    };
    _railOpen = lsGet('mediary.ui.preview.rail') != 'closed';
    final savedW = double.tryParse(lsGet('mediary.ui.preview.rail.w') ?? '');
    if (savedW != null && savedW.isFinite) {
      _railW = savedW.clamp(_railMinW, _railMaxW);
    }
    if (_isPagedDoc(_item) && !_docSlideshow) _tab = 4;
    _scheduleCenter();
    _stageNext();
    _checkMissing(_item);
  }

  /// 打开即查原文件还在不在：不在就置丢失态，舞台显示异常+清出队列，
  /// 不让各渲染器对着不存在的路径转圈/空白。
  Future<void> _checkMissing(MediaItem item) async {
    final path = item.absPath;
    if (path == null) return;
    final ok = await localFileExists(path);
    if (!mounted || _item.id != item.id) return;
    if (item.missing == !ok) return;
    item.missing = !ok;
    setState(() {});
  }

  /// 一拍一拍补挂：每帧只加一棵子树，加完再排下一拍。
  void _stageNext() {
    if (!mounted || _stage >= 2) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _stage++);
      // 胶片条刚挂上：这一刻才有滚动体，居中要重新排一次。
      if (_stage == 1) _scheduleCenter();
      _stageNext();
    });
  }

  @override
  void didUpdateWidget(PreviewOverlay old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) {
      _checkMissing(_item);
      _scheduleCenter();
      if (_tab == 3 && !_isMd(_item)) _tab = 0;
      if (_tab == 4 && !_isPagedDoc(_item)) _tab = 0;
    }
  }

  /// 灯箱里的两个页签：0 = 预览（图），1 = 信息（可编辑的元数据）。
  ///
  /// 元数据原来是弹窗：点右栏「元数据」，整个灯箱被压暗，弹层盖在图上。
  /// 弹层和灯箱是两套版式，同一个文件在「看」和「改」之间来回切要开关一次
  /// 弹窗；现在它是灯箱自己的第二个页签，用同一块区域、同一套底色。
  ///
  /// 两页用 [IndexedStack] 叠着，**不是**按页签重建：切到信息再切回预览，
  /// 预览那棵树一直挂着，`PreviewStage` 的 State 和已经解出来的图都还在，
  /// 不会重新解码一遍。
  int _tab = 0;

  /// 信息页在被点开之前不建：`MetaEditorPanel` 一建就要读一次文件
  /// （起一个 exiftool 进程），只是看一眼图的预览不该付这笔钱。
  bool _infoBuilt = false;

  void _selectTab(int tab) {
    setState(() {
      _tab = tab;
      if (tab == 1) _infoBuilt = true;
      if (tab == 0 || tab == 4) {
        _docSlideshow = tab == 0;
        lsSet('mediary.doc.mode.v1', _docSlideshow ? 'slideshow' : 'reading');
      }
    });
  }

  void _debugTab(String tab) => _selectTab(tab == 'info' ? 1 : 0);

  void _scheduleCenter() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_strip.hasClients) return;
      final viewport = _strip.position.viewportDimension;
      final target = widget.index * _cellW - viewport / 2 + _cellW / 2;
      _strip.animateTo(
        target.clamp(0.0, _strip.position.maxScrollExtent),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    PreviewOverlay.debugTab = null;
    PreviewOverlay.debugSetRailWidth = null;
    PreviewOverlay.onEscapeKey = null;
    PreviewOverlay.onBackKey = null;
    _strip.dispose();
    _railGhost.dispose();
    super.dispose();
  }

  /// 右栏最多能拖到多宽：窗口宽度的一半，且不超过 [_railMaxW]。
  ///
  /// 和图库那侧同一个口径：窗口一窄，任何硬算出来的剩余宽度都会把图挤成
  /// 一条，那已经不是「调宽」而是「换布局」。
  double _railLimit(BuildContext context) {
    final half = MediaQuery.sizeOf(context).width * 0.5;
    return half < _railMinW ? _railMinW : (half > _railMaxW ? _railMaxW : half);
  }

  /// 松手落位 / 双击复位，一次改完。
  void _commitRailW(double w) {
    setState(() => _railW = w);
    lsSet('mediary.ui.preview.rail.w', w.round().toString());
  }

  void _toggleRail() {
    setState(() => _railOpen = !_railOpen);
    lsSet('mediary.ui.preview.rail', _railOpen ? 'open' : 'closed');
  }

  /// 右栏头部右上角：收起、关闭。和文件板块那三颗动作不是同一排，
  /// 也不会重复出现。尺寸跟设计稿的图标按钮走：容器 32×32、圆角 7、图标 17。
  Widget _railTopActions() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_relatedBack.isNotEmpty) ...[
          _RailIconButton(
              icon: Icons.arrow_back,
              tooltip: '返回 ${_relatedBack.last.name}（Alt+←）',
              onTap: _relatedBackPop),
          const SizedBox(width: 4),
        ],
        _RailIconButton(
            icon: Icons.vertical_split, tooltip: '收起信息栏', onTap: _toggleRail),
        const SizedBox(width: 4),
        _RailIconButton(
            icon: _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
            tooltip: _fullscreen ? '退出全屏' : '全屏',
            onTap: () => setState(() => _fullscreen = !_fullscreen)),
        const SizedBox(width: 4),
        _RailIconButton(
            icon: Icons.close, tooltip: '关闭影幕', onTap: widget.onClose),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return buildSpan('preview', () => _build(context));
  }

  Widget _build(BuildContext context) {
    final item = _item;
    // 右栏展开时占「把手 + 面板」两份宽度；收起时整块不建，图立刻长回来。
    // 应用内全屏时右栏与底部切换胶片条都不建，舞台在窗口内占满。
    final showRail = _railOpen && !_fullscreen;
    final railW = showRail ? _railW.clamp(_railMinW, _railLimit(context)) : 0.0;
    final inset = showRail ? railW + ResizablePane.kHandleW : 0.0;
    final stripH = _fullscreen ? 0.0 : _stripH;
    return Stack(
      fit: StackFit.expand,
      children: [
        _Backdrop(item: item, thumbs: widget.thumbs),
        // 压暗到底：灯箱里除了图和元数据，别的都该退下去。
        ColoredBox(color: Pal.bg),
        if (showRail)
          Positioned(
            key: const ValueKey('rail'),
            top: 0,
            right: 0,
            bottom: 0,
            width: railW + ResizablePane.kHandleW,
            // 第 0 拍只铺一块和右栏同色的底色：宽度已经占住，图不会因此变宽，
            // 随后一帧再把真正的内容挂上来。
            child: _stage >= 2
                ? ResizablePane(
                    width: railW,
                    minW: _railMinW,
                    maxW: _railLimit(context),
                    onGhost: (w) => _railGhost.value = w,
                    onCommit: _commitRailW,
                    onRestore: () => _commitRailW(_railDefaultW),
                    child: FileInfoPanel(
                      lib: widget.lib,
                      thumbs: widget.thumbs,
                      item: item,
                      perfTag: 'rail',
                      topActions: _railTopActions(),
                      onRelatedTap: _relatedTap,
                    ),
                  )
                : ColoredBox(color: Pal.bg1),
          ),
        Positioned(
          key: const ValueKey('stageWrap'),
          left: 0,
          top: 0,
          right: inset,
          bottom: stripH,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 页签挂在图的左上角：切页签换的只是下面这一块的内容，页签本身
              // 不能跟着动，否则每切一次都要重新找一次位置。
              Visibility(
                visible: !_fullscreen,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 分页文档：放映/阅读替换呈现，共四 Tab（不双层）。
                      // .md：渲染/源码挂最上面标签页，与关联同级。
                      // 其余文件：呈现/关联/推荐。
                      if (_isPagedDoc(item)) ...[
                        _tabButton('放映', 0),
                        const SizedBox(width: 2),
                        _tabButton('阅读', 4),
                      ] else ...[
                        _tabButton(_isMd(item) ? '渲染' : '呈现', 0),
                        if (_isMd(item)) ...[
                          const SizedBox(width: 2),
                          _tabButton('源码', 3),
                        ],
                      ],
                      const SizedBox(width: 2),
                      _tabButton('关联', 1),
                      const SizedBox(width: 2),
                      // 推荐 Tab 前瞻：Tab 不带徽标（撑宽破坏统一性，
                      // 见设计系统版本前瞻），徽标在页内标题旁。
                      _tabButton('推荐', 2),
                    ],
                  ),
                ),
              ),
              Expanded(
                key: const ValueKey('stageExpanded'),
                child: IndexedStack(
                  // 放映(0)/阅读(4) 共用同一舞台实例，只换模式。
                  index: _tab == 4 ? 0 : _tab,
                  sizing: StackFit.expand,
                  children: [
                    Stack(
                      children: [
                        Padding(
                          padding: _fullscreen
                              ? const EdgeInsets.all(12)
                              : const EdgeInsets.fromLTRB(56, 14, 56, 18),
                          child: PreviewStage(
                            key: ValueKey(item.id),
                            docSlideshow: _docSlideshow,
                            lib: widget.lib,
                            item: item,
                            thumbs: widget.thumbs,
                            list: widget.list,
                            onIndex: widget.onIndex,
                            onOpenExternal: () {},
                          ),
                        ),
                        Positioned(
                          left: 12,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: _NavButton(
                              icon: Icons.chevron_left,
                              enabled: widget.index > 0,
                              onTap: () => widget.onIndex(widget.index - 1),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 12,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: _NavButton(
                              icon: Icons.chevron_right,
                              enabled: widget.index < widget.list.length - 1,
                              onTap: () => widget.onIndex(widget.index + 1),
                            ),
                          ),
                        ),
                      ],
                    ),
                    _infoPane(item),
                    _recommendPane(item),
                    if (_isMd(item))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(56, 14, 56, 18),
                        child: PreviewStage(
                          key: ValueKey('${item.id}-source'),
                          lib: widget.lib,
                          item: item,
                          thumbs: widget.thumbs,
                          list: widget.list,
                          onIndex: widget.onIndex,
                          onOpenExternal: () {},
                          docSource: true,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (!_fullscreen)
          Positioned(
            key: const ValueKey('strip'),
            left: 0,
            right: inset,
            bottom: 0,
            height: _stripH,
            // 胶片条第 1 拍才挂：96px 的高度这里一直占着，底部提示行不会跳动。
            child: Column(
              children: _stage >= 1
                  ? <Widget>[
                      Expanded(
                        child: ListView.builder(
                          controller: _strip,
                          scrollDirection: Axis.horizontal,
                          // 每格宽度是写死的 66（58 的方块 + 8 的间距），必须告诉列表。
                          //
                          // 不给 `itemExtent` 时，SliverList 不知道后面每格多宽，只能靠
                          // 「已布局那几格的平均宽度」去估总长度。胶片条一开就 animateTo
                          // 到第 1697 格（约 11 万像素），估算结果又很大，于是列表在动画
                          // 的头几帧里从第 0 格开始**一格一格往前铺**去够那个位置——
                          // 实测单帧新建 500–740 个缩略图组件，整段时间里铺掉了上千格。
                          // 这些格子全部会去请求缩略图、注册滚动信号，在预览打开那几帧
                          // 制造出「UI 线程帧外被占住 100ms+」（`wait=171ms`）和
                          // `build=131ms` 的峰值，正是 S12 打开段超标的来源。
                          // 给了固定宽度之后跳转是精确的，只建视口里那十几格。
                          itemExtent: _cellW,
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                          itemCount: widget.list.length,
                          itemBuilder: (context, i) {
                            final it = widget.list[i];
                            final active = i == widget.index;
                            return GestureDetector(
                              onTap: () => widget.onIndex(i),
                              child: Container(
                                width: _cellW - 8,
                                margin: const EdgeInsets.only(right: 8),
                                decoration: BoxDecoration(
                                  borderRadius:
                                      BorderRadius.circular(Radii.chip),
                                  border: Border.all(
                                    color: active ? Pal.text : Pal.veilPress,
                                    width: active ? 1.4 : 1,
                                  ),
                                ),
                                child: ClipRRect(
                                  borderRadius:
                                      BorderRadius.circular(Radii.chip),
                                  // 未选中格用「盖一层半透明黑」代替 `Opacity(0.5)`：
                                  // 一屏十几到几十个格，每格一次 `Opacity` 就是十几张
                                  // 离屏合成层，滚动胶片条时这些图层每帧都要重新混合。
                                  // 盖一层纯色只有一次普通绘制，观感一致。
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      _StripThumb(
                                        item: it,
                                        thumbs: widget.thumbs,
                                      ),
                                      if (!active)
                                        ColoredBox(color: Pal.shadowStrong),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 9),
                        child: Row(
                          children: [
                            Text(
                              '${widget.index + 1} / ${widget.list.length}',
                              style: TextStyle(
                                  fontSize: 10,
                                  color: Pal.text3,
                                  letterSpacing: 1.2),
                            ),
                            const SizedBox(width: 10),
                            // 用户连按 ←/→ 的时候，「这一张还在取」这件事必须被说出来。
                            // 不说的话用户看到的就是「图没了」——同一块黑，两种含义。
                            BusyWatch(
                              builder: (BuildContext c, bool busy) => busy
                                  ? Padding(
                                      padding: EdgeInsets.only(right: 10),
                                      child: Text(
                                        '· 载入中',
                                        style: TextStyle(
                                            fontSize: 10, color: Pal.text2),
                                      ),
                                    )
                                  : const SizedBox.shrink(),
                            ),
                            // 构视图还没整理完时，这个会话只有用户看到的那一段。
                            // 写清楚，比让用户滑到尽头以为「后面没有了」好。
                            Hidden(
                              hidden: !widget.partial,
                              child: Padding(
                                padding: EdgeInsets.only(right: 10),
                                child: Text(
                                  '· 列表仍在整理',
                                  style:
                                      TextStyle(fontSize: 10, color: Pal.text3),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ]
                  : const <Widget>[],
            ),
          ),
        // 拖右栏时的虚拟边：只画线，不改宽度、不重排任何东西。
        // 落点算在把手那条线的中心上，松手后面板左缘正好接上这根条。
        // 浮动按钮必须排在舞台之后（Stack 顶层）：此前排在舞台前面，
        // 舞台 Positioned 盖住右上角，图片全屏按钮点不动（视频控制条在舞台内故正常）。
        if (_fullscreen)
          // 全屏时右栏不建，退出入口单独浮在右上角（Esc 也可退出）。
          Positioned(
            key: const ValueKey('fsExit'),
            top: 12,
            right: 12,
            child: _RailIconButton(
                icon: Icons.fullscreen_exit,
                tooltip: '退出全屏',
                onTap: () => setState(() => _fullscreen = false)),
          ),
        if (!showRail && !_fullscreen)
          Positioned(
            key: const ValueKey('railReopen'),
            top: 12,
            right: 12,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _RailIconButton(
                    icon: Icons.fullscreen,
                    tooltip: '全屏',
                    onTap: () => setState(() => _fullscreen = true)),
                const SizedBox(width: 4),
                _RailReopen(onTap: _toggleRail),
              ],
            ),
          ),
        Positioned.fill(
          key: const ValueKey('ghost'),
          child: PaneGhostOverlay(ghost: _railGhost),
        ),
      ],
    );
  }

  /// 一个页签：字 + 下面那根 2px 的指示条。
  ///
  /// 不用 TabBar：那是 Material 的页签，自带 48 的分割与一整套主题色，
  /// 放进灯箱这块黑底上会多出一条谁也没要的横线。这里只要两颗字。
  Widget _tabButton(String label, int index) {
    final active = _tab == index;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _selectTab(index),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.2,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? Pal.text : Pal.text3,
                ),
              ),
              const SizedBox(height: 6),
              AnimatedContainer(
                duration: Motion.tap,
                curve: Motion.standard,
                width: 18,
                height: 2,
                decoration: BoxDecoration(
                  color: active ? Pal.accent : Colors.transparent,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 信息页：可编辑的元数据。字段与编辑能力和弹窗时代完全一样
  /// （同一个 [MetaEditorPanel]），只是从「盖在图上的一层」变成「灯箱里的一块」。
  /// 推荐 Tab 前瞻页：讲清联网推荐、首版源、署名与赞踩，
  /// 入口可点详情+提醒，不做死控件、不假装已有推荐结果。
  Widget _recommendPane(MediaItem item) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(56, 10, 56, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('与「${item.name}」强相关的公开资源',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Pal.text)),
                  const SizedBox(width: 8),
                  const PreviewBadge(label: '0.5 即将接入'),
                ],
              ),
              const SizedBox(height: 10),
              Text(recommendPreview.benefit, style: Tx.body2),
              const SizedBox(height: 10),
              Text(recommendPreview.progress, style: Tx.body2),
              const SizedBox(height: 10),
              Text(recommendPreview.dataNote, style: Tx.body2),
              const SizedBox(height: 16),
              const FeaturePreviewRow(
                spec: recommendPreview,
                icon: Icons.thumb_up_outlined,
                label: '点赞/点踩学喜好、筛低质（上线后）',
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _infoPane(MediaItem item) {
    if (!_infoBuilt) return const SizedBox.shrink();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(56, 10, 56, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  fontWeight: FontWeight.w600,
                  color: Pal.text,
                ),
              ),
              const SizedBox(height: 12),
              // AI 快捷输入前瞻（0.4→0.5）：关联内相关位置，可点详情、
              // 可关闭记住，复用统一前瞻组件。
              const FeaturePreviewRow(
                spec: aiLinkPreview,
                icon: Icons.auto_awesome_outlined,
                label: 'AI 快捷输入：一句话整理这个文件',
              ),
              const SizedBox(height: 12),
              // 换文件才换 State：面板里存着「改了哪几项」的编辑器实例，
              // key 变了才该重读。
              MetaEditorPanel(
                key: ValueKey(item.id),
                lib: widget.lib,
                item: item,
              ),
              const SizedBox(height: 20),
              _AnalysisPane(lib: widget.lib, item: item),
            ],
          ),
        ),
      ),
    );
  }
}

/// 信息页分析任务（MVP）：相似依据 / 推荐标签 / 用户贡献。
/// 无数据的区块诚实标注，不编造。
class _AnalysisPane extends StatefulWidget {
  const _AnalysisPane({required this.lib, required this.item});
  final Library lib;
  final MediaItem item;
  @override
  State<_AnalysisPane> createState() => _AnalysisPaneState();
}

class _AnalysisPaneState extends State<_AnalysisPane> {
  Set<String> _added = {};
  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    try {
      final raw = jsonDecode(lsGet('mediary.tags.v1') ?? '{}');
      if (raw is Map && raw[widget.item.id] is List) {
        _added = (raw[widget.item.id] as List).cast<String>().toSet();
      }
    } catch (_) {}
  }

  void _addTag(String tag) {
    setState(() => _added.add(tag));
    try {
      final raw = jsonDecode(lsGet('mediary.tags.v1') ?? '{}');
      final map =
          raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
      map[widget.item.id] = _added.toList();
      lsSet('mediary.tags.v1', jsonEncode(map));
    } catch (_) {}
  }

  int _ham(String a, String b) {
    var d = 0;
    for (var i = 0; i < a.length && i < b.length; i++) {
      var x = int.parse(a[i], radix: 16) ^ int.parse(b[i], radix: 16);
      while (x != 0) {
        d += x & 1;
        x >>= 1;
      }
    }
    return d;
  }

  Widget _section(String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: Pal.text)),
          const SizedBox(height: 8),
          ...children,
        ]),
      );
  Widget _line(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text(t,
            style: TextStyle(fontSize: 12, height: 1.5, color: Pal.text2)),
      );
  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final items = widget.lib.items;
    // 相似：dhash 距离 / 同目录 / 同专辑，依据逐条写明。
    final similar = <String>[];
    if (item.dhash != null) {
      final scored = <(int, MediaItem)>[];
      for (final o in items) {
        if (o.id == item.id || o.dhash == null) continue;
        final d = _ham(item.dhash!, o.dhash!);
        if (d <= 12) scored.add((d, o));
      }
      scored.sort((a, b) => a.$1.compareTo(b.$1));
      for (final e in scored.take(5)) {
        similar.add('${e.$2.name} — 画面指纹距离 ${e.$1}（越小越像）');
      }
    }
    final sameDir =
        items.where((o) => o.id != item.id && o.dir == item.dir).length;
    if (sameDir > 0) similar.add('同目录还有 $sameDir 个文件');
    final album = item.audio?.album;
    if (album != null && album.isNotEmpty) {
      final n =
          items.where((o) => o.id != item.id && o.audio?.album == album).length;
      if (n > 0) similar.add('同专辑「$album」还有 $n 首');
    }
    // 推荐标签 + 依据。
    final tags = <(String, String)>[];
    final dirName = item.dir.split('/').where((e) => e.isNotEmpty).lastOrNull;
    if (dirName != null) tags.add((dirName, '来自所在目录名'));
    if (item.camera != null) tags.add((item.camera!, '来自拍摄设备'));
    if (item.orientation != null) {
      tags.add((
        {
          'landscape': '横图',
          'portrait': '竖图',
          'square': '方图'
        }[item.orientation]!,
        '来自画面比例'
      ));
    }
    if (item.temperature == 'warm') tags.add(('暖色调', '来自平均色'));
    if (item.temperature == 'cool') tags.add(('冷色调', '来自平均色'));
    if (album != null && album.isNotEmpty) tags.add((album, '来自专辑名'));
    final artist = item.audio?.artist;
    if (artist != null && artist.isNotEmpty) tags.add((artist, '来自艺人'));
    // 用户贡献。
    final fav = widget.lib.favorites.contains(item.id);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _section(
          '如何推出相似文件',
          similar.isEmpty
              ? [_line('暂无依据：没有画面指纹，也没有同目录/同专辑文件。')]
              : similar.map(_line).toList()),
      _section(
          '可能会添加的标签',
          tags.isEmpty
              ? [_line('暂无推荐：目录、设备、画面与音频信息都不足。')]
              : [
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final t in tags)
                      ActionChip(
                        avatar: Icon(
                            _added.contains(t.$1) ? Icons.check : Icons.add,
                            size: 14),
                        label: Text('${t.$1} · ${t.$2}'),
                        onPressed:
                            _added.contains(t.$1) ? null : () => _addTag(t.$1),
                      ),
                  ]),
                  if (_added.isNotEmpty)
                    _line('已添加：${_added.join('、')}（存本机偏好，尚未写回文件）'),
                ]),
      _section('你的操作贡献了什么', [
        _line('打开次数：${item.viewCount}'),
        _line(fav ? '已收藏（心形）' : '未收藏'),
        _line('编辑记录：暂无数据（元数据编辑未记流水）'),
      ]),
    ]);
  }
}

/// 胶片条里的一格。与文件板块同一源头（[MediaVisualThumb]，2026-12-28
/// 业主定）：档位只在那一处分，胶片栏不各自实现。此前这里直走
/// [MiniThumb]，音频无封面、文本、设计稿、工程文件全落软件图标，
/// 与文件板块的粗波形/文本框/内容图不一致。胶片格只多传 dense
/// （紧凑版式）与 strip 面（帧缩略图成品宽度），不改档位。
class _StripThumb extends StatelessWidget {
  const _StripThumb({required this.item, required this.thumbs});

  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  Widget build(BuildContext context) {
    return MediaSmallCard(
      item: item,
      thumbs: thumbs,
      radius: Radii.chip,
      surface: ThumbEngine.thumbSurfaceStrip,
    );
  }
}

/// 右栏头部的图标按钮：容器 32×32、圆角 7、图标 17（照设计稿的 IconButton）。
///
/// 常态没有底色——头部这一块的信息密度已经够了，再给每颗钮一个方框会读成
/// 工具栏；悬停才浮一层。
class _RailIconButton extends StatelessWidget {
  const _RailIconButton(
      {required this.icon, required this.tooltip, required this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: HoverBuilder(builder: (context, hover) {
        return GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: Motion.hoverOut,
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: hover ? Pal.veilStrong : Colors.transparent,
              borderRadius: BorderRadius.circular(Radii.control),
            ),
            child: Icon(icon, size: 17, color: Pal.text2),
          ),
        );
      }),
    );
  }
}

/// 右栏收起后留在右上角的展开键。
///
/// 收起后画面里就再也没有右栏的痕迹了，所以必须留一个回来的入口；用的是和
/// 图库工具栏、栏内收起键同一个 `vertical_split` 图标。
class _RailReopen extends StatelessWidget {
  const _RailReopen({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: hover ? Pal.veilFirm : Pal.veilStrong,
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: Pal.veilPress),
          ),
          child: Icon(Icons.vertical_split, size: 15, color: Pal.text),
        ),
      );
    });
  }
}

/// 灯箱底图：一层「很暗的低清底」。
///
/// 这里以前是 `ImageFiltered(blur sigma 60)` 包一张 320px 的图，上面再压
/// 96% 不透明的黑。也就是说：每帧一次全屏高斯（dpr 1.25 的窗口约
/// 1580×1225），产出的模糊结果被黑盖掉九成六，肉眼几乎看不见——纯烧 GPU，
/// 打开时第一帧、关闭时拆层各卡一下就是它。
///
/// 现在换成「160px 底图 + 42% 不透明度 + 径向暗角」：观感是同一片暗背景，
/// 代价只有一张极小的纹理。顺手把它改成 StatefulWidget 缓存 Future——
/// 原来的 FutureBuilder 每次 build 都拿一个新的 `Future.value(hit)`，
/// 于是每次 build 都会先闪一下"等待中"的渐变分支。
class _Backdrop extends StatefulWidget {
  const _Backdrop({required this.item, required this.thumbs});
  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  State<_Backdrop> createState() => _BackdropState();
}

class _BackdropState extends State<_Backdrop> {
  late Future<ThumbResult> _future = widget.thumbs
      .request(widget.item, surface: ThumbEngine.thumbSurfacePreview);

  @override
  void didUpdateWidget(covariant _Backdrop old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      _future = widget.thumbs
          .request(widget.item, surface: ThumbEngine.thumbSurfacePreview);
    }
  }

  static final _fallback = DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Pal.bg1, Pal.bg],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ThumbResult>(
      future: _future,
      builder: (context, snapshot) {
        final bytes = snapshot.data?.bytes;
        if (bytes == null) return _fallback;
        // 压暗方式从 `Opacity(0.42)` 换成「图像自带黑色染色」：
        // `Opacity` 会给整屏开一张离屏合成层（saveLayer），每帧都要把
        // 1582×853 的像素重新走一遍图层混合；而这里的等效效果只是「图乘
        // 58% 黑」，用 `Image.color + srcOver` 在同一个绘制批次里就能算完，
        // 零额外图层。视觉完全一致。
        return RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(
                bytes,
                fit: BoxFit.cover,
                width: double.infinity,
                height: double.infinity,
                // 底图被 96% 黑压着，48px 拉满屏也看不出像素格。
                cacheWidth: 48,
                filterQuality: FilterQuality.low,
                gaplessPlayback: true,
                color: Pal.shadowStrong,
                colorBlendMode: BlendMode.srcOver,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _OvButton extends StatelessWidget {
  const _OvButton(
      {required this.icon, this.label, this.onTap, this.active = false});
  final IconData icon;
  final String? label;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          // 高度跟着字走：1× 字号下是 30，字号放大后按行盒长高。
          height:
              math.max(30.0, MediaQuery.textScalerOf(context).scale(12) * 1.4),
          padding: EdgeInsets.symmetric(horizontal: label == null ? 0 : 10),
          constraints: BoxConstraints(minWidth: label == null ? 30 : 0),
          decoration: BoxDecoration(
            // 灯箱里的控件压在任意画面上，本来就靠一层半透明填充立住；
            // 原来还叠了一条常态描边 + active 时的琥珀底——
            // 一个按钮三种信号。状态只用填充深浅表达。
            color:
                active ? Pal.outline : (hover ? Pal.veilFirm : Pal.veilStrong),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: active ? Pal.accent2 : Pal.text),
              if (label != null) ...[
                const SizedBox(width: 5),
                Text(label!, style: TextStyle(fontSize: 12, color: Pal.text)),
              ],
            ],
          ),
        ),
      );
    });
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton(
      {required this.icon, required this.enabled, required this.onTap});
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      builder: (context, hover) {
        return Opacity(
          opacity: enabled ? 1 : 0.25,
          child: GestureDetector(
            onTap: enabled ? onTap : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: hover && enabled ? Pal.veilFirm : Pal.veilStrong,
                shape: BoxShape.circle,
                border: Border.all(color: Pal.veilPress),
              ),
              child: Icon(icon, size: 18, color: Pal.text),
            ),
          ),
        );
      },
    );
  }
}

/// ------------------------------------------------------------
/// stage dispatch
/// ------------------------------------------------------------
class PreviewStage extends StatelessWidget {
  /// 取证/测试通道：注入假 PdfDoc 验放映 UI（云端无 pdfium 时
  /// 真文档进不了影幕）。只在测试里赋值，正式路径为 null。
  static PdfDoc? debugPdfDoc;
  const PreviewStage({
    super.key,
    required this.lib,
    required this.item,
    required this.thumbs,
    required this.list,
    required this.onIndex,
    required this.onOpenExternal,
    this.docSource = false,
    this.docSlideshow = true,
  });
  final Library lib;

  /// .md 源码标签页：文稿舞台直接显源码（顶层标签控制，无内部切换）。
  final bool docSource;

  /// 分页文档模式（顶层放映/阅读 Tab 决定）：true 一页一页，false 连续滚动。
  final bool docSlideshow;
  final MediaItem item;
  final ThumbEngine thumbs;

  /// 灯箱这次会话的完整列表：音频页要靠它算播放队列。
  final List<MediaItem> list;

  /// 灯箱的翻页通道：播放队列点一行、上一首 / 下一首都走它。
  final void Function(int index) onIndex;
  final VoidCallback onOpenExternal;

  @override
  Widget build(BuildContext context) {
    return buildSpan('stage', () => _stage(context));
  }

  /// 列表里当前演示稿之后的下一份演示稿：打开当前这份后后台预转，
  /// 翻过去缓存命中秒开。没有就 null。
  MediaItem? _nextDeckAfter(MediaItem cur) {
    final i = list.indexWhere((e) => e.id == cur.id);
    if (i < 0) return null;
    for (var j = i + 1; j < list.length; j++) {
      final e = list[j];
      if (const {'pptx', 'ppsx', 'ppt', 'pps', 'odp', 'key'}.contains(e.ext) &&
          e.absPath != null &&
          !e.missing) {
        return e;
      }
    }
    return null;
  }

  Widget _stage(BuildContext context) {
    if (item.missing) return _MissingStage(item: item);
    switch (item.kind) {
      case MediaKind.image:
        return _ImageStage(item: item, thumbs: thumbs);
      case MediaKind.svg:
        // svg/svgz 真渲染；代码文本类读源码；其余矢量（emf/vsd/
        // xmind 等）识别收纳+骨架回退，影幕给降级卡不硬造呈现。
        if (item.ext == 'svg' || item.ext == 'svgz') {
          return _SvgStage(item: item);
        }
        if (kTextVectorExts.contains(item.ext)) {
          return _DocStage(item: item);
        }
        return _MessageStage(item: item);
      case MediaKind.video:
        return _VideoStage(
          item: item,
          onQueueNext: () {
            // 播完接队列下一条：音频走常驻引擎后台播并关灯箱语义由外层决定，
            // 这里只翻到队列下一条在列表中的位置。
            final q = PlayQueue.i;
            if (q.length == 0) return;
            final next = q.items[(q.index + 1) % q.length];
            q.follow(next);
            final idx = list.indexWhere((e) => e.id == next.id);
            if (idx >= 0) onIndex(idx);
          },
        );
      case MediaKind.audio:
        return _AudioStage(
          lib: lib,
          item: item,
          thumbs: thumbs,
          list: list,
          onIndex: onIndex,
        );
      case MediaKind.html:
        return _HtmlStage(item: item);
      case MediaKind.model:
        // 只有 stl / obj / glb 有内置网格解析器；其余模型格式仍走占位卡。
        return kMeshExts.contains(item.ext)
            ? ModelStage(item: item, onOpenExternal: onOpenExternal)
            : _MessageStage(item: item);
      case MediaKind.markdown:
      case MediaKind.text:
      case MediaKind.code:
      case MediaKind.json:
      case MediaKind.csv:
        return _DocStage(item: item, source: docSource);
      case MediaKind.office:
        // PDF 收入文档后仍走 PDF 阅读器（按 isPdf，不按旧 kind）。
        if (item.isPdf) {
          return _PdfStage(item: item, slideshow: docSlideshow);
        }
        // 演示稿统一借 LibreOffice 转 PDF 复用 PDF 影幕（2026-12-31
        // 业主定）：完整呈现器只在影幕窗口里运作，翻页/缩放走影幕
        // 统一控件，不把 pptx 内部 UI 嵌进来；自研 OOXML 渲染版式
        // 还原有天花板，只作没装 LibreOffice 时的兜底。等待靠转换
        // 缓存 + 预转下一份 + 真实阶段文案缓解。
        if (const {
          'pptx', 'ppsx', 'ppt', 'pps', 'odp', 'key',
          // 分页文档同走转换链逐页阅读（2026-12-31 业主定归视觉展示文档）
          'doc', 'docx', 'odt', 'rtf',
        }.contains(item.ext)) {
          return _ConvertedDeckStage(
            item: item,
            slideshow: docSlideshow,
            selfRenderFallback: const {'pptx', 'ppsx'}.contains(item.ext),
            prewarmNext: _nextDeckAfter(item),
          );
        }
        return _MessageStage(item: item);
      default:
        return _MessageStage(item: item);
    }
  }
}

/* ---------------- loading receipt ---------------- */

/// 预览里所有「正在来」的时刻，都必须落在这块东西上。
///
/// 用户的原话是「不要再出现加载中但用户无法看到反馈」。要做到这句，光有
/// 一个转圈不够：转圈只证明「有个东西在转」，不回答「正在等什么、等了多久」。
/// 一块空舞台加一个 2px 的半透明圆环，在一张本该占满左半屏的图上，跟静止
/// 没有区别——那正是「加载中但看不见反馈」。所以这里同时给三件事：
///
/// 1. **形状** —— 占位块按这条目的真实宽高比撑开（文本类画成一页行），
///    用户看到的是「这张图马上落在这个框里」，不是一块无意义的灰。
/// 2. **阶段** —— 文案来自调用方此刻正在做的真实动作（读取 / 解码 / 起解码器），
///    不写「请稍候」：那句什么都说，也什么都没说。
/// 3. **时间** —— 过了 1 秒开始报秒数；过了 12 秒明确说「还没有回来」。
///    秒是真秒，不是编出来的百分比——这台机器上没有字节进度可读，
///    任何「64%」都是假动作。**唯一诚实的不确定态就是一句不断变化的等时**。
///
/// 动效复用 [Placeholder]（卡片占位同一套单色中性面）：占位不带任何按帧推进的
/// 装饰，静止时不产生 Ticker；深浅只跟索引里的平均明度走，不按文件名取色。
///
/// 进场 / 结束各写一行 trace（`PREVLOAD start` / `PREVLOAD end ms=`），
/// 于是「这段等了多久」是能取证的，而不是只能凭眼睛说「感觉很慢」。
class _LoadStage extends StatefulWidget {
  const _LoadStage({
    required this.item,
    required this.phase,
    this.lines = false,
    this.compact = false,
  });

  final MediaItem item;

  /// 此刻真实在做的事（「读取文件」「解码图片」…），不是「请稍候」。
  final String phase;

  /// 文本类：占位画成「一页行」，不画成一张图。
  final bool lines;

  /// 窄条形态：已经有一块画面（视频首帧、音频面板）时用来补回执。
  final bool compact;

  /// 超过这个时间还没回来，就把「还没回来」说出来。
  static const Duration stuckAfter = Duration(seconds: 12);

  @override
  State<_LoadStage> createState() => _LoadStageState();
}

class _LoadStageState extends State<_LoadStage> {
  final Stopwatch _clock = Stopwatch()..start();
  Timer? _tick;
  int _secs = 0;
  bool _stuck = false;

  @override
  void initState() {
    super.initState();
    traceLog(
        'PREVLOAD start kind=${widget.item.kind.name} ext=${widget.item.ext} size=${widget.item.size}');
    // 500ms 一跳，只在「秒数变了」或「刚判定卡住」时重建。
    // 不做进度推算：宁可只给时间，也不给一个和真实字节数无关的百分比。
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      final s = _clock.elapsedMilliseconds ~/ 1000;
      final stuck = !_stuck && _clock.elapsed >= _LoadStage.stuckAfter;
      if (s == _secs && !stuck) return;
      setState(() {
        _secs = s;
        _stuck = stuck;
      });
      if (stuck)
        traceLog('PREVLOAD stuck kind=${widget.item.kind.name} secs=$s');
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    // 这块东西被换掉（或预览被关掉）的那一刻，就是「这次等待结束」。
    traceLog(
        'PREVLOAD end kind=${widget.item.kind.name} ms=${_clock.elapsedMilliseconds}');
    super.dispose();
  }

  static double _aspectOf(MediaItem item) {
    final w = item.width, h = item.height;
    if (w != null && h != null && w > 0 && h > 0)
      return (w / h).clamp(0.4, 2.6);
    if (item.kind == MediaKind.video) return 16 / 9;
    if (item.kind == MediaKind.audio) return 1.0;
    return 4 / 3;
  }

  static String _detailOf(MediaItem item) {
    final parts = <String>[];
    if (item.formatExt.isNotEmpty) parts.add(item.formatLabel);
    if (item.size > 0) parts.add(humanSize(item.size));
    return parts.isEmpty ? '正在处理' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detailOf(widget.item);
    final sub = _secs <= 0 ? detail : '$detail · 已等 $_secs 秒';

    if (widget.compact) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.phase,
                style: TextStyle(fontSize: 12, color: Pal.text2)),
            const SizedBox(height: 9),
            const _Bar(width: 132),
            const SizedBox(height: 7),
            Text(sub, style: TextStyle(fontSize: 10, color: Pal.text3)),
          ],
        ),
      );
    }

    return Center(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          final availH = box.maxHeight.isFinite ? box.maxHeight : 420;
          final maxW = (box.maxWidth.isFinite ? box.maxWidth : 640) * 0.34;
          final aspect = _aspectOf(widget.item);
          // 回执那两行（阶段 + 细节）与间距先占坑，占位块只能用剩下的高度。
          // 舞台被压矮的时候（预览面板只剩 165 高就是这样）旧写法按「至少一页
          // 行 120」画，120 + 58 > 164，直接溢出 15px，回执被挤出画面——那正好
          // 违反这块东西存在的理由。
          final reserve = 18.0 + 19.0 + 7.0 + 14.0 + (_stuck ? 24.0 : 0.0);
          final room = math.max<double>(40.0, availH - reserve);
          var w = maxW.clamp(150.0, 360.0);
          var h = w / aspect;
          // 高度三道上限：占位自身宽高比、舞台的 44%、扣掉回执之后剩下的。
          final capH = math.min<double>(availH * 0.44, room);
          if (h > capH) {
            h = capH;
            w = (h * aspect).clamp(120.0, 360.0);
          }
          // 文本占位至少画一页行，但同样不能越过剩下那块高度。
          final skelH = widget.lines
              ? math.min<double>(math.max<double>(h, 120.0), room)
              : h;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              widget.lines
                  ? _SkeletonLines(
                      width: math.min(w * 1.3,
                          box.maxWidth.isFinite ? box.maxWidth : w * 1.3),
                      height: skelH,
                      item: widget.item)
                  : _PulseBox(width: w, height: h, item: widget.item),
              const SizedBox(height: 18),
              Text(
                widget.phase,
                style: TextStyle(
                    fontSize: 13, color: Pal.text, letterSpacing: 0.2),
              ),
              const SizedBox(height: 7),
              Text(
                sub,
                style: TextStyle(
                    fontSize: 10, color: Pal.text4, letterSpacing: 0.4),
              ),
              if (_stuck) ...[
                const SizedBox(height: 10),
                Text(
                  '还没有回来 · Esc 关掉重开，或用系统程序打开',
                  style: TextStyle(fontSize: 10, color: Pal.text),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// 一块静态占位。尺寸必须由调用方给死——「占位」和「塌陷」的区别就在这里；
/// 深浅取自条目明度（见 [Placeholder]），不扫光、不呼吸、不起任何 Ticker。
class _PulseBox extends StatelessWidget {
  const _PulseBox({required this.width, required this.height, this.item});

  final double width;
  final double height;
  final MediaItem? item;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      // 单色中性面，不再套一层渐变 + 一条 1px 描边。
      child: MediaPlaceholder(item: item),
    );
  }
}

/// 文本类占位：按「一页行」画。行宽是一组固定的不等宽值，
/// 顺序一致，所以同一份文件每次打开看到的是同一个形状，不会闪。
class _SkeletonLines extends StatelessWidget {
  const _SkeletonLines({required this.width, required this.height, this.item});

  final double width;
  final double height;
  final MediaItem? item;

  static const List<double> _w = <double>[
    0.94,
    0.72,
    0.88,
    0.61,
    0.9,
    0.78,
    0.84,
    0.5,
    0.92,
    0.66,
    0.8,
    0.42
  ];

  @override
  Widget build(BuildContext context) {
    // 行数按可用高度算，保证不溢出：溢出的占位比没有占位更难看。
    // 上下各 Insets.md 的内边距也要扣掉，否则「height / 18」算出来的行数
    // 再加上 24 的内边距会正好顶破这个 SizedBox。
    final usable = height - Insets.md * 2;
    final n = (usable / 18).floor().clamp(1, _w.length);
    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 底：单色中性面。以前这里把占位色块盖在字线上（Positioned.fill
          // 放在 Column 之后），整块渐变压在最后，字线一条都看不见——
          // 「文本占位」实际渲染出来只是一个渐变块。
          MediaPlaceholder(item: item),
          Padding(
            padding: const EdgeInsets.all(Insets.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < n; i++)
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: _w[i],
                    child: Container(
                      height: 8,
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: Pal.veilPress,
                        borderRadius: BorderRadius.circular(Radii.dot),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 一条不定的细条：只有底色，没有百分比，也不动。
class _Bar extends StatelessWidget {
  const _Bar({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: 3,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: ColoredBox(color: Pal.veilPress),
      ),
    );
  }
}

/* ---------------- image ---------------- */

/// 在原始像素范围内等比缩小，宽和高都不能超过屏幕所需。EXIF 转置照片按
/// 摆正后的宽高计算，再把目标尺寸换回归档像素坐标。
ui.TargetImageSize previewDecodeSize(
  int intrinsicWidth,
  int intrinsicHeight,
  int maxWidth,
  int maxHeight, {
  int orientation = 1,
}) {
  final rotated = orientation >= 5 && orientation <= 8;
  final sourceW = rotated ? intrinsicHeight : intrinsicWidth;
  final sourceH = rotated ? intrinsicWidth : intrinsicHeight;
  final scale =
      math.min(1.0, math.min(maxWidth / sourceW, maxHeight / sourceH));
  final displayW = math.max(1, (sourceW * scale).floor());
  final displayH = math.max(1, (sourceH * scale).floor());
  return rotated
      ? ui.TargetImageSize(width: displayH, height: displayW)
      : ui.TargetImageSize(width: displayW, height: displayH);
}

class _ImageStage extends StatefulWidget {
  const _ImageStage({required this.item, required this.thumbs});
  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  State<_ImageStage> createState() => _ImageStageState();
}

class _ImageStageState extends State<_ImageStage> {
  /// 解出来的位图。**不走 `Image.memory`**：那张表（ImageCache）是全局的，
  /// 100MB 额度会被预览的大图吃光，缩略图于是被挤掉、再重解，来回踩。
  /// 预览自己管自己的位图：同时最多三张（本张 + 调度器 3 并发），旧的立刻
  /// 释放。这是「切下一张闪退」最直接的止血点——以前每切一张就往全局缓存
  /// 里塞一张 2400px 的位图（约 15MB），几张就把额度顶满，内存跟着涨。
  ui.Image? _img;

  /// 动图（gif/webp/apng）仍走原来的 `Image.memory`，否则动画会变静帧。
  Uint8List? _bytes;

  /// 打开预览时先铺上去的缩略图（内存或磁盘缓存里**已有的那张**）。
  ///
  /// 只在 `_loading` 期间用，全图解码完成后连同 `_bytes` 一起换掉，
  /// 最终画质仍是原图那一档。
  Uint8List? _thumb;

  bool _loading = true;
  bool _started = false;
  int _token = 0;

  /// 延迟解全图的定时器与它的等待闩：关闭预览时要能一并收掉。
  Timer? _deferredTimer;
  Completer<void>? _deferredGate;

  /// 打开动画（`app/shell.dart` 里的 180ms 淡入）跑完再解全图：多留一点余量。
  static const Duration _fullDelay = Duration(milliseconds: 200);

  /// 分级清晰度：先解的「够看」宽度，以及停手后升清的等待。
  ///
  /// 为什么要分级：RSS 实测里 S3（预览反复开关）单场景峰值 +107.9MB、收尾仍留下
  /// +69.2MB，而同一时刻 `imgCache` 只有 4MB——这些内存是**解码分配的页**，不是
  /// 缓存的。每张全清图 1600×1067×4 ≈ 6.8MB，连开二十次就是 136MB 的分配量，
  /// 释放了 VM 也不把页还给 OS。所以只能从「少分配」下手：
  /// 打开时先按 [_stageW] 解一张（≈2.6MB）立刻上屏，用户停手 [_hiDelay] 之后
  /// 再解一张全清的替换掉——同一时刻只有一张大图，分配量砍到四成左右。
  static const int _stageW = 1100;
  static const Duration _hiDelay = Duration(milliseconds: 500);
  Timer? _hiTimer;

  /// 现在卡在哪一步。文案是真实阶段，不是「请稍候」。
  String _phase = '读取文件';

  /// 解码目标按窗口实际像素计算，宽、高都受限且都不放大原图。
  int _targetW = 1600;
  int _targetH = 1200;

  final TransformationController _controller = TransformationController();

  static const Set<String> _animated = {'gif', 'webp', 'apng'};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mq = MediaQuery.maybeOf(context);
    if (mq != null) {
      _targetW =
          (mq.size.width * mq.devicePixelRatio * 0.9).round().clamp(900, 2560);
      _targetH =
          (mq.size.height * mq.devicePixelRatio * 0.9).round().clamp(600, 2560);
    }
    if (!_started) {
      _started = true;
      _open();
    }
  }

  /// 打开预览：这一帧只铺「已经有的缩略图」，全图解码推迟到淡入结束之后。
  ///
  /// 以前在 `didChangeDependencies` 里就直接发起「取原图字节 → 解整张全图」，
  /// 于是**打开的那一帧**要等一次原图解码（实测 `pvLoad` 每轮 27 次 ≥20ms、
  /// p50 32ms、max 68ms），淡入的第一帧就卡在那儿了。现在拆成两步：
  ///
  /// 1. 立刻上手：内存里已有的预览面缩略图（同步命中，直接赋值、不 setState，
  ///    紧接着就是 build）；内存没有再查磁盘缓存（一跳异步读，比解原图便宜
  ///    一个数量级）。
  /// 2. 淡入跑完（[_fullDelay]）之后才走原来的 `pvLoad` 路径解全图，出来后
  ///    照旧替换掉缩略图——最终画质一点没降。
  ///
  /// 两个延迟回调都带着「打开时那一条」的 id，用户连开/连关时对不上就直接
  /// 放弃，不会留下悬空的解码任务。
  void _open() {
    final id = widget.item.id;
    _thumb = widget.thumbs
            .peekBytes(widget.item, surface: ThumbEngine.thumbSurfacePreview) ??
        widget.thumbs.peekBytes(widget.item);
    unawaited(_thumbFromDisk(id));
    unawaited(_deferredLoad(id));
  }

  Future<void> _thumbFromDisk(String id) async {
    if (_thumb != null) return;
    final bytes = await widget.thumbs
        .peekOrCached(widget.item, surface: ThumbEngine.thumbSurfacePreview);
    if (!mounted || id != widget.item.id || _thumb != null || bytes == null) {
      return;
    }
    await ThumbPace.awaitGap();
    if (!mounted || id != widget.item.id || _thumb != null) return;
    setState(() => _thumb = bytes);
  }

  Future<void> _deferredLoad(String id) async {
    // 延迟解码的等待必须能取消：预览在淡入还没结束就被关掉（或换到下一张）
    // 时，这个 200ms 的定时器会留在事件循环上——生产里只是白醒一次，但在
    // `flutter_test` 里会直接报「A Timer is still pending」。
    final gate = Completer<void>();
    final previous = _deferredGate;
    if (previous != null && !previous.isCompleted) previous.complete();
    _deferredTimer?.cancel();
    _deferredGate = gate;
    _deferredTimer = Timer(_fullDelay, () {
      if (!gate.isCompleted) gate.complete();
    });
    await gate.future;
    _deferredTimer = null;
    if (!mounted || id != widget.item.id) return;
    await _load();
  }

  @override
  void dispose() {
    _token++; // 让还在飞的解码结果作废
    _hiTimer?.cancel();
    _hiTimer = null;
    _deferredTimer?.cancel();
    _deferredTimer = null;
    // 把等待中的那一跳放出来，让它走完 mounted 检查自己退出，不留悬挂 Future。
    final gate = _deferredGate;
    if (gate != null && !gate.isCompleted) gate.complete();
    _deferredGate = null;
    // 预览关掉的那一帧里，这张图可能还在被光栅引用：延后一帧再释放。
    // 就地 `dispose()` 会把句柄从"最后一帧还在画"的引擎手里抽走，实测崩在
    // `InternalFlutterGpu_Texture_InitializeFromImage`（0xC0000005）。
    disposeImageAfterFrame(_img);
    _img = null;
    _thumb = null;
    super.dispose();
  }

  /// 预览内存探针（开发期）。一次开预览实测抬约 17MB，而一张 1600px 位图只有
  /// 6.8MB，差的那 10MB 落在哪必须拆开：`start`→`decoded` 是解码临时缓冲，
  /// `decoded`→`shown` 是纹理上传/首帧绘制，`shown`→下一次 `start` 之间的回落
  /// 差额就是「没还回去」的部分（含灯箱背后网格重新取图）。
  /// trace 关闭时 `rssMB()` 返回 0 且不写日志，正式版零开销。
  static void _pvMem(String stage) {
    if (!traceEnabled) return;
    traceLog('PVMEM stage=$stage rss=${rssMB().toStringAsFixed(1)}');
  }

  Future<void> _load({bool hi = false}) =>
      traceSpanAsync(hi ? 'pvLoadHi' : 'pvLoad', () => _loadBody(hi: hi));

  /// 停手升清：这半秒里用户换图/关预览，token 就对不上，直接放弃。
  void _scheduleHighRes(int token) {
    _hiTimer?.cancel();
    _hiTimer = Timer(_hiDelay, () {
      _hiTimer = null;
      if (!mounted || token != _token) return;
      unawaited(_load(hi: true));
    });
  }

  Future<void> _loadBody({bool hi = false}) async {
    final token = ++_token;
    final item = widget.item;
    var needsHighRes = false;
    _pvMem(hi ? 'start-hi' : 'start');
    try {
      // 取字节 + 解码都算「用户正在等的活」，走焦点档：
      // 它是所有任务里唯一不排队的 —— 用户在预览里按「下一张」，等的是这一张，
      // 不该排在刚滚过去那一屏的卡片解码后面，更不该等构视图把 18.9 万条扫完。
      final (Uint8List bytes, ui.Image? image) =
          await TaskScheduler.instance.focus(() async {
        final bytes = await traceSpanAsync('pvBytes', () => _itemBytes(item));
        // 字节到手、开始解码：阶段真的变了，就把文案也换掉。
        // 一个「正在读取」挂到图出来为止，用户没法判断是读盘慢还是解码慢。
        if (mounted && token == _token) {
          setState(() => _phase = '解码图片');
        }
        // 动图判定只看内容：`.png` 里装 GIF 时，按扩展名判断会把它当静图打开，
        // 而网格里的缩略图早就在动——同一个文件两套口径，这就是「僭越」。
        // 现在字节说了算，扩展名只负责兜底（还没抓到签名的条目）。
        final animated = sniffAnimated(bytes) ||
            item.isAnimatedImage ||
            _animated.contains(item.ext);
        if (animated) {
          item.signature ??= sniffSignature(bytes);
          return (bytes, null);
        }
        // 只降不升，并按真实宽高同时限制两条边；窄长图不能再拿短边当目标宽度。
        // 第一跳只要「够看」：全清留到停手之后（见 [_stageW] 的说明）。
        final maxW = hi ? _targetW : math.min(_targetW, _stageW);
        final maxH = hi ? _targetH : math.min(_targetH, _stageW);
        final orientation = jpegOrientation(bytes);
        // 解码这一段单独记账：它是预览打开路径上唯一按「原图像素」走的活，
        // `getNextFrame` 回来的位图还要在光栅线程上传一次（1600px 宽 ≈ 10MB），
        // 帧外的 55–85ms 到底是它还是别的东西，看这行的名字就知道。
        ui.FrameInfo frame;
        try {
          frame = await traceSpanAsync('pvDecode', () async {
          final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
          final codec = await ui.instantiateImageCodecWithSize(
            buffer,
            getTargetSize: (width, height) {
              final target = previewDecodeSize(width, height, maxW, maxH,
                  orientation: orientation);
              if (!hi) {
                final full = previewDecodeSize(
                    width, height, _targetW, _targetH,
                    orientation: orientation);
                needsHighRes =
                    target.width != full.width || target.height != full.height;
              }
              return target;
            },
          );
            try {
              return await codec.getNextFrame();
            } finally {
              codec.dispose();
            }
          });
        } catch (_) {
          // Flutter codec 不认的位图（tga/pnm/exr 等）image 包
          // isolate 兜底出图；再解不了抛错落错误态+外部打开，
          // 不硬造解码链（2027-01-01）。
          final pkg = await compute(decodeImagePackageThumb, (bytes, maxW));
          if (pkg == null) rethrow;
          return (pkg.$1, null);
        }
        // 方向交给引擎：解码链本身已经按 EXIF 0x0112 摆正了
        // （实测 400×300 存像素 + orientation=6 的样张，解出来就是竖的
        // 300×400）。这里以前又手动转了一次，结果多转 90°，样张上 "TOP"
        // 跑到右下角倒着。所以只取原样，不再套 orientImage。
        _pvMem(hi ? 'decoded-hi' : 'decoded');
        return (bytes, frame.image);
      });
      if (!mounted || token != _token) {
        // 换图/关预览时正在飞的那一张：同样延后一帧，别抽走还在画的句柄。
        disposeImageAfterFrame(image);
        return;
      }
      final old = _img;
      // 全图落地也是一次纹理上传（实测 1600px 宽 ≈ 10MB）：和卡片入场共用
      // 同一条时间闸（ui/thumb_pace.dart），撞在一起时让预览晚一点上屏。
      await ThumbPace.awaitGap();
      if (!mounted || token != _token) {
        disposeImageAfterFrame(image);
        return;
      }
      setState(() {
        _img = image;
        _bytes = image == null ? bytes : null;
        _loading = false;
        _thumb = null; // 全图到了：先顶上来的缩略图退休
      });
      _pvMem('shown');
      if (old != null) {
        // 旧图刚被 `RawImage` 画过，光栅线程可能还在按行拷它的像素——这时
        // 就地 `dispose()` 就是把源内存还给系统、再让驱动去读它。只等一个 UI
        // post-frame 不够：光栅是独立队列，能落后 UI 一两秒（见 ui/common.dart
        // 的 `RasterFence`），所以统一过栅栏，等两帧光栅完成再放。
        // 2026-12-19 记过一笔：改成 FrameTiming 栅栏后 S13 仍在 +0x7b86da 崩，
        // 当时整批回退；那个偏移是另一条路径，和这里释放旧全图无关。
        disposeImageAfterFrame(old);
      }
      // 这一跳是「够看」版：排一次停手升清。全清那一跳落地后就不再排，
      // 所以同一时刻最多只有一张大图在内存里。
      if (!hi && image != null && needsHighRes) _scheduleHighRes(token);
    } catch (_) {
      if (mounted && token == _token) {
        setState(() {
          _loading = false;
          _thumb = null;
        });
      }
    }
  }

  /// 动图仍由 Image.memory 逐帧解码，目标尺寸与静图使用同一套计算。
  int _animatedWidth(Uint8List bytes) {
    final item = widget.item;
    final w = item.pixelWidth ?? item.width;
    final h = item.pixelHeight ?? item.height;
    if (w != null && h != null && w > 0 && h > 0) {
      return previewDecodeSize(w, h, _targetW, _targetH,
                  orientation: jpegOrientation(bytes))
              .width ??
          w;
    }
    return _targetW;
  }

  /// 缩略图先顶上：观感是「这张图已经落在这儿了」，只是暂时糊一点。
  ///
  /// 480px 的成品按 `contain` 铺满，和后面全图的位置/比例一致（同一张图、
  /// 同一个宽高比），替换时不会跳一下。
  Widget _thumbStage(Uint8List bytes) {
    return Center(
      child: Image.memory(
        bytes,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.low,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      final thumb = _thumb;
      if (thumb != null) return _thumbStage(thumb);
      return _LoadStage(item: widget.item, phase: _phase);
    }
    final img = _img;
    if (img == null && _bytes == null) {
      return const _ErrorStage(message: '图片解码失败');
    }
    final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1;
    if (img == null) {
      // 动图：InteractiveViewer 会打断原始尺寸动画的插值，这里保留原有行为。
      return InteractiveViewer(
        transformationController: _controller,
        minScale: 0.5,
        maxScale: 8,
        boundaryMargin: const EdgeInsets.all(80),
        child: Center(
          child: Image.memory(
            _bytes!,
            fit: BoxFit.contain,
            cacheWidth: _animatedWidth(_bytes!),
            filterQuality: FilterQuality.medium,
          ),
        ),
      );
    }
    // 1:1 档的坐标系：解码位图按 dpr 折成逻辑尺寸，于是 scale=1
    // 就是一个图像像素对一个物理像素，不是「看起来差不多」。
    //
    // `RepaintBoundary` 在这里是关键：拖动平移只改合成层的位移矩阵，图层
    // 本身不用重画；没有它，每一次拖动都会把整屏位图按当前缩放重栅格一遍
    // （2560px 宽的原图在 193% 下实测 9ms/帧，正好卡在 16.7ms 预算的边
    // 上，再叠一层胶片条就掉帧）。
    return ViewerSurface(
      contentSize: Size(img.width / dpr, img.height / dpr),
      content: RepaintBoundary(
        child: RawImage(
          image: img,
          fit: BoxFit.fill,
          width: double.infinity,
          height: double.infinity,
          filterQuality: FilterQuality.high,
        ),
      ),
    );
  }
}

/// EXIF 方向烘正已抽到 `imps/orient.dart`（缩略图侧也要用同一份，避免两边漂移）。
class _ErrorStage extends StatelessWidget {
  const _ErrorStage({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(message, style: TextStyle(fontSize: 12, color: Pal.text3)),
    );
  }
}

/// 桌面端没有内嵌视图时的统一降级卡片：说明 + 可选的「用系统程序打开」出口。
/// 视觉沿用现有面板 token，不新造配色。
class _DegradeStage extends StatelessWidget {
  const _DegradeStage({
    required this.icon,
    required this.title,
    required this.note,
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  final IconData icon;
  final String title;
  final String note;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  Widget _degradeButton(String label, VoidCallback onTap) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: hover ? Pal.veilFirm : Pal.veilStrong,
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: Pal.veilPress),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.open_in_new, size: 13, color: Pal.text),
              const SizedBox(width: 6),
              Text(label, style: TextStyle(fontSize: 12, color: Pal.text)),
            ],
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 46, color: Pal.text4),
            const SizedBox(height: 18),
            Text(title, style: TextStyle(fontSize: 15, color: Pal.text)),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Text(
                note,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, height: 1.9, color: Pal.text2),
              ),
            ),
            if ((actionLabel != null && onAction != null) ||
                (secondaryLabel != null && onSecondary != null)) ...[
              const SizedBox(height: 18),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (actionLabel != null && onAction != null)
                    _degradeButton(actionLabel!, onAction!),
                  if (actionLabel != null &&
                      onAction != null &&
                      secondaryLabel != null &&
                      onSecondary != null)
                    const SizedBox(width: 10),
                  if (secondaryLabel != null && onSecondary != null)
                    _degradeButton(secondaryLabel!, onSecondary!),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/* ---------------- platform view helpers ---------------- */
class _PlatformStage extends StatelessWidget {
  const _PlatformStage(
      {required this.viewType, this.padding = EdgeInsets.zero, this.maxWidth});
  final String viewType;
  final EdgeInsets padding;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    Widget child = HtmlElementView(viewType: viewType);
    if (maxWidth != null) {
      child = Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth!),
          child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.card), child: child),
        ),
      );
    }
    return Padding(padding: padding, child: child);
  }
}

/* ---------------- svg ---------------- */
/// 原生矢量渲染（flutter_svg → vector_graphics），不再靠浏览器内嵌视图。
///
/// 桌面版以前没有 `hostImage`，SVG 一律落到「暂不内嵌预览 + 用系统程序打开」，
/// 这在一个看图应用里是硬伤：图标、logo、工程图全是 SVG。这里改成纯 Dart
/// 解析并栅格化，缩放走的是同一套 `InteractiveViewer`，矢量放大不糊。
class _SvgStage extends StatefulWidget {
  const _SvgStage({required this.item});
  final MediaItem item;
  @override
  State<_SvgStage> createState() => _SvgStageState();
}

class _SvgStageState extends State<_SvgStage> {
  Uint8List? _data;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final bytes =
          await TaskScheduler.instance.focus(() => _itemBytes(widget.item));
      if (!mounted) return;
      setState(() => _data = gunzipIfNeeded(bytes));
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return _DegradeStage(
        icon: Icons.polyline,
        title: 'SVG 解析失败',
        note: '这个文件可能不是标准 SVG（内嵌位图、外部引用或语法错误）。可以用系统程序打开查看。',
        actionLabel: '用系统程序打开',
        onAction: widget.item.absPath != null
            ? () => openItemExternally(widget.item.absPath!)
            : null,
      );
    }
    final data = _data;
    if (data == null) {
      return _LoadStage(item: widget.item, phase: '读取 SVG');
    }
    return InteractiveViewer(
      minScale: 0.3,
      maxScale: 24,
      boundaryMargin: const EdgeInsets.all(160),
      child: Center(
        child: SvgPicture.memory(
          data,
          fit: BoxFit.contain,
          placeholderBuilder: (_) => Center(
              child:
                  CircularProgressIndicator(strokeWidth: 2, color: Pal.text4)),
        ),
      ),
    );
  }
}

/* ---------------- video ---------------- */
// 共享内核在 video_kernel.dart：影幕与卡片试放共用一路解码。

/// 预热：在「正在看别的东西」的空档里，把第一次「建视频输出纹理」那笔付掉。
///
/// 打开视频那一帧的光栅代价（264–330ms）跟着「建一份输出纹理」走，不跟像素量
/// 走：把输出压到 460×818 反而涨到 378ms（换尺寸等于重建）。改成进程级复用
/// 播放器后，只有第一次打开还付这笔；这一小块就是替第一次付账用的——2×2、
/// 静音、暂停，在用户看图片 / PDF / 音频、光栅线程闲着的时候画出去。
///
/// 为什么不在启动时付：启动本身已经有首屏和解码高峰，没必要再叠一笔。
/// 现在等非视频灯箱稳定 1.2 秒后再做，并用 `VWARM begin/end` 明确报出窗口；
/// 行为回归等 end 再按快门，压测的帧预算也只扣除这一段，不把预热算成回退。
class VideoWarmup extends StatefulWidget {
  const VideoWarmup({super.key, required this.path, required this.onDone});

  final String path;
  final VoidCallback onDone;

  @override
  State<VideoWarmup> createState() => _VideoWarmupState();
}

class _VideoWarmupState extends State<VideoWarmup> {
  int? _gen;
  StreamSubscription<VideoParams>? _sub;
  Timer? _guard;
  bool _finishing = false;
  bool _ended = false;

  void _markEnd(String reason) {
    if (_ended) return;
    _ended = true;
    traceLog('VWARM end reason=$reason');
  }

  @override
  void initState() {
    super.initState();
    // 成对标记是压测的唯一豁免依据：runner 等 end 再截图，帧预算也只扣
    // begin～end 这一小段。没有 end 就属于异常，不能靠超时把它洗白。
    traceLog('VWARM begin');
    _run();
  }

  Future<void> _run() async {
    try {
      // 预热是后台行为：隔离名单里的文件绝不碰（上次打开它时进程异常
      // 退出过），mov 也不拿来赌——选择侧已过滤，这里再守一道。
      final ext = widget.path.contains('.')
          ? widget.path.split('.').last.toLowerCase()
          : '';
      if (ext == 'mov' || ext == 'qt' || videoQuarantined(widget.path)) {
        _finish();
        return;
      }
      // 预热是后台行为：内核有人在用（试放/影幕）就不抢；认领后
      // open 走串行队列，用户中途点开视频时本代次过期、open 跳过，
      // 不与影幕的 open 在同一 mpv 句柄上竞态（2027-01-01 掉连接）。
      final gen = VideoKernel.claimIfIdle(widget.path);
      if (gen == null) {
        _finish();
        return;
      }
      _gen = gen;
      final player = VideoKernel.player;
      _sub = player.stream.videoParams.listen((v) {
        if ((v.dw ?? 0) > 0 && (v.dh ?? 0) > 0) {
          clearVideoOpening(widget.path);
          _finish();
        }
      });
      final opened = await VideoKernel.openOwned(
        gen,
        widget.path,
        play: false,
        prepare: () async {
          await player.setVolume(0);
          markVideoOpening(widget.path);
        },
      );
      if (!opened) {
        _finish();
        return;
      }
      _guard ??= Timer(const Duration(milliseconds: 2500), _finish);
    } catch (_) {
      _finish();
    }
  }

  void _finish() {
    if (_finishing) return;
    _finishing = true;
    _guard?.cancel();
    // 活着走到 finish（出帧/超时/报错）就不是崩溃，哨兵清掉。
    clearVideoOpening(widget.path);
    // 尺寸报出来和这一帧真的上屏之间差一帧：等它画出去再撤。
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      // 这半秒里用户自己点开了视频，代次已过期，release 自行 no-op，
      // 不停他那一份；仍是自己则 stop 排队在下一个 open 前。
      final gen = _gen;
      if (gen != null) VideoKernel.release(gen, widget.path);
      _markEnd('done');
      widget.onDone();
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _guard?.cancel();
    // 被取消（用户点开视频）也要释放：排队中的预热 open 随代次
    // 过期跳过，已打开的 stop 排在影幕 open 前，不竞态。
    final gen = _gen;
    if (gen != null) VideoKernel.release(gen, widget.path);
    clearVideoOpening(widget.path);
    _markEnd('cancelled');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = VideoKernel.controller;
    // 必须真的画：完全不画（Opacity 0 / Offstage）就不会去合成纹理，那条
    // 一次性成本也就没被付掉。0.004 在屏幕上等于看不见。
    return IgnorePointer(
      child: Opacity(
        opacity: 0.004,
        child: SizedBox(
          width: 2,
          height: 2,
          child: Video(
            controller: controller,
            fit: BoxFit.contain,
            fill: Colors.black,
            filterQuality: FilterQuality.low,
            controls: NoVideoControls,
            wakelock: false,
          ),
        ),
      ),
    );
  }
}

/// 原生视频播放：media_kit（底层 libmpv）+ 自绘控制条。
///
/// 之前这里走的是 `hostVideo`，它在桌面端返回 null，于是视频永远落到
/// 「暂不内嵌播放，用系统播放器打开」——一个号称媒体库的应用，点开视频只
/// 看到一句道歉，这是硬伤。现在直接在本机解：libmpv 装在进程里，软解硬解
/// 都走它，格式覆盖面比系统自带解码器还宽，也不依赖系统装了什么。
///
/// 控制条不用 media_kit 自带的 Material 控件（那是给手机和全屏用的，配色、
/// 圆角、按钮密度都跟这套界面不是一路），自己拼一条：播放/暂停、时间码、
/// 可拖进度、倍速、静音、外部打开。
class _VideoStage extends StatefulWidget {
  const _VideoStage({required this.item, this.onQueueNext});
  final MediaItem item;

  /// 播完时接播放队列下一条（与音频引擎自动下一首同一口径）。
  final VoidCallback? onQueueNext;
  @override
  State<_VideoStage> createState() => _VideoStageState();
}

class _VideoStageState extends State<_VideoStage> {
  Player? _player;
  VideoController? _controller;

  /// 内核所有权代次（VideoKernel.claim）：翻页后旧代次的排队
  /// open/改档自动跳过，不与新条目在同一 mpv 句柄上竞态。
  int? _gen;
  StreamSubscription<String>? _errSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<VideoParams>? _frameSub;
  Timer? _frameGuard;
  String? _error;
  bool _opening = true;

  /// 上次打开这条时应用异常退出（崩溃哨兵回收进隔离名单）：不自动重演，
  /// 落降级卡，用户可系统播放器打开或显式软解重试。
  bool _quarantined = false;

  /// 用户点了「软解重试」：这次强制软解，不看探针结果。
  bool _forceSoftware = false;

  /// 播放意图：打开影幕时继承引擎状态，之后只被用户点击改变。
  /// 打开影幕本身不改变它；关影幕停播，不转后台。
  bool _playIntent = false;

  /// 「解码器已经开好了」不等于「有画面」。`player.open` 在拿到第一帧之前
  /// 就会返回，这段时间窗口里是纯黑 + 一个播放键——用户看到的是「坏了」。
  /// 这里盯的是解码器真正报出画面尺寸的那一刻，不是定时器猜的。
  bool _hasFrame = false;
  bool _stageLogged = false;
  bool _muted = false;
  bool _exclusiveFellBack = false;
  double _speed = 1.0;

  /// 视频音量独立于音频引擎（按主流播放器口径）：0–150，
  /// 100 以上是增益。持久化，下次打开视频沿用。
  double _volume = 85;

  /// 画面参数（mpv 属性，-100–100）：亮度/对比度/饱和度/伽马/色调。
  final Map<String, double> _picture = {
    'brightness': 0,
    'contrast': 0,
    'saturation': 0,
    'gamma': 0,
    'hue': 0,
  };
  static const _pictureLabels = {
    'brightness': '亮度',
    'contrast': '对比度',
    'saturation': '饱和度',
    'gamma': '伽马',
    'hue': '色调',
  };

  /// 字幕：延迟（秒）与字号缩放。
  double _subDelay = 0;
  double _subScale = 1.0;

  Future<void> _mpvProp(String name, String value) async {
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty(name, value);
      } catch (_) {}
    }
  }

  void _applyPicture() {
    for (final e in _picture.entries) {
      unawaited(_mpvProp(e.key, e.value.round().toString()));
    }
    lsSet('mediary.video.picture.v1', jsonEncode(_picture));
  }

  void _loadVideoPrefs() {
    try {
      final v = double.tryParse(lsGet('mediary.video.volume.v1') ?? '');
      if (v != null) _volume = v.clamp(0, 150);
      final raw = jsonDecode(lsGet('mediary.video.picture.v1') ?? '');
      if (raw is Map) {
        for (final k in _picture.keys) {
          final n = raw[k];
          if (n is num) _picture[k] = n.toDouble().clamp(-100, 100);
        }
      }
    } catch (_) {}
  }

  /// 拖动进度时用这个值占位，避免松手前被 position 流拉回去。
  bool _seeking = false;
  double _seekFrac = 0;

  @override
  StreamSubscription<bool>? _completedSub;

  void initState() {
    super.initState();
    // 与播放队列呼应：队列当前项跟随到这条视频；音频引擎先暂停，
    // 一台机器只出一个声音。
    // 影幕接管共享内核：卡片试放先停且不恢复队列（影幕自己决定播不播）。
    VideoTrial.instance.stop(restore: false);
    PlayQueue.i.follow(widget.item);
    PlaybackEngine.i.claimStage(widget.item);
    _loadVideoPrefs();
    _init();
  }

  Future<void> _init() async {
    final path = widget.item.absPath;
    if (path == null || path.isEmpty) {
      if (mounted) {
        setState(() {
          _opening = false;
          _error = '这条记录没有本地路径';
        });
      }
      return;
    }
    // 隔离名单：上次打开它时进程没活到首帧。这次不自动再试原生解码，
    // 落降级卡（系统播放器 / 软解重试），闪退不许循环。
    if (!_forceSoftware && videoQuarantined(path)) {
      if (mounted) {
        setState(() {
          _opening = false;
          _quarantined = true;
        });
      }
      return;
    }
    try {
      // 先认领内核：预热/试放/上一条影幕的排队操作随代次过期跳过，
      // 本条的 stop→改档→open 在串行队列里一气完成。
      final gen = VideoKernel.claim(path);
      _gen = gen;
      final player = traceCalc('video-open', () => VideoKernel.player);
      _errSub = player.stream.error.listen((e) {
        if (!VideoKernel.isCurrent(gen)) return;
        // 独占失败回退共享重开一次：独占是用户显式选择，但失败不能无声到底。
        if (!_exclusiveFellBack &&
            AudioQuality.load().mode == AudioOutputMode.exclusive) {
          _exclusiveFellBack = true;
          final at = player.state.position;
          unawaited(VideoKernel.openOwned(
            gen,
            path,
            play: _playIntent,
            prepare: () async {
              await _mpvProp('audio-exclusive', 'no');
              markVideoOpening(path);
            },
            afterOpen: (p) async {
              if (at > Duration.zero) await p.seek(at);
              await p.setVolume(_muted ? 0 : _volume);
            },
          ));
          return;
        }
        // 报错说明进程还活着、解码器给了结论，不是崩溃：清哨兵。
        clearVideoOpening(path);
        if (mounted) setState(() => _error = e);
      });
      final controller = VideoKernel.controller;
      final platform = player.platform;
      _player = player;
      _controller = controller;
      // 时长是异步到的：不重建的话底部时间码会一直停在 00:00 / 00:00。
      _durSub = player.stream.duration.listen((_) {
        if (mounted) setState(() {});
      });
      _completedSub = player.stream.completed.listen((done) {
        if (done && mounted) widget.onQueueNext?.call();
      });
      // 第一帧到了没有：解码器报出有效画面尺寸就是到了。
      // 之前这里没有这道门，窗口里是黑的、播放键在中间，看着像打不开。
      _frameSub = player.stream.videoParams.listen((VideoParams v) {
        if (!mounted || !VideoKernel.isCurrent(gen)) return;
        final dw = v.dw, dh = v.dh;
        // 尺寸或旋转信息变化也要重建，不能只认第一次出帧。
        if ((dw ?? 0) > 0 && (dh ?? 0) > 0) {
          // 首帧到了 = 解析活过原生层，崩溃哨兵清除。
          clearVideoOpening(path);
          setState(() => _hasFrame = true);
        }
      });
      // 打开影幕不改变播放状态：继承引擎的进度与播放/暂停意图
      // （后台在播继续播，暂停保持暂停，翻页同理）。
      final resume = PlaybackEngine.i.handoffToStage(widget.item);
      _playIntent = resume?.playing ?? false;
      PlaybackEngine.i.attachStage(
        widget.item,
        seek: (s) {
          if (VideoKernel.isCurrent(gen)) {
            player.seek(Duration(milliseconds: (s * 1000).round()));
          }
        },
        toggle: () {
          if (!VideoKernel.isCurrent(gen)) return;
          _playIntent = !player.state.playing;
          _playIntent ? player.play() : player.pause();
        },
      );
      _posSub = player.stream.position.listen((p) {
        if (!VideoKernel.isCurrent(gen)) return;
        PlaybackEngine.i.syncFromStage(
            widget.item,
            p.inMilliseconds / 1000,
            player.state.duration.inMilliseconds / 1000,
            _opening ? _playIntent : player.state.playing);
      });
      // stop 旧一路 → 改解码档/装音质属性/落哨兵 → open，全在内核
      // 串行队列内：改 hwdec 档绝不在旧视频还播着时做（逼 mpv 在
      // 活纹理上重建 VO 是掉连接嫌疑，2027-01-01）。代次过期
      // （已翻走）则整段跳过。
      final opened = await VideoKernel.openOwned(
        gen,
        path,
        play: _playIntent,
        prepare: () async {
          // 防护决策与解码档在 VideoKernel，与卡片试放同一口径。
          await VideoKernel.applyGuard(path, widget.item.ext,
              forceSoftware: _forceSoftware);
          // 视频声音同走音质口径（独占/重采样/归一化），open 前装。
          if (platform is NativePlayer) {
            for (final e in currentMpvAudioProperties().entries) {
              try {
                await platform.setProperty(e.key, e.value);
              } catch (_) {}
            }
          }
          // 崩溃哨兵同步落盘后再进原生 open：原生层崩了 Dart catch
          // 不住，靠它在下次启动把这条隔离，不循环闪退。首帧清除。
          markVideoOpening(path);
        },
        afterOpen: (p) async {
          if (resume != null && resume.at > 0) {
            await p.seek(
                Duration(milliseconds: (resume.at * 1000).round()));
          }
        },
      );
      if (!opened || !mounted) return;
      // 打开就带着尺寸的情况（mpv 已经解出首帧）直接就位。
      final vp = player.state.videoParams;
      final hasNow = (vp.dw ?? 0) > 0 && (vp.dh ?? 0) > 0;
      if (hasNow) clearVideoOpening(path);
      setState(() {
        _opening = false;
        _hasFrame = _hasFrame || hasNow;
      });
      // 兜底：4 秒还没报出画面尺寸，就把这层撤掉。
      // 宁可露出一块黑，也不能让「正在解码首帧」变成永久的一道帘子。
      _frameGuard?.cancel();
      _frameGuard = Timer(const Duration(seconds: 4), () {
        if (!mounted || _hasFrame) return;
        traceLog('PREVFRAME fallback kind=video ext=${widget.item.ext}');
        setState(() => _hasFrame = true);
      });
      // 视频音量独立调节并持久化；volume-max 放到 150 允许增益。
      unawaited(_mpvProp('volume-max', '150'));
      unawaited(player.setVolume(_muted ? 0 : _volume));
      _applyPicture();
      // 字幕：同目录字幕文件自动挂载（mpv sub-auto），内嵌轨自动选。
      unawaited(_mpvProp('sub-auto', 'fuzzy'));
    } catch (e) {
      // Dart 侧能 catch 到的失败不是原生崩溃，清哨兵不隔离。
      clearVideoOpening(path);
      if (mounted) {
        setState(() {
          _opening = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    // 正常关闭影幕（哪怕还没出首帧）不是崩溃，清自己的哨兵。
    final p = widget.item.absPath;
    if (p != null) clearVideoOpening(p);
    _errSub?.cancel();
    _completedSub?.cancel();
    _durSub?.cancel();
    _posSub?.cancel();
    final wasStage = PlaybackEngine.i.detachStage(widget.item);
    _frameSub?.cancel();
    _frameGuard?.cancel();
    // 播放器是应用级的，这里只把它停住：关掉灯箱、视频不该接着在后台解码，
    // 但渲染上下文和输出纹理要留着给下一次打开用（那一步的代价在光栅线程上
    // 叫「每开一次付一次」，见 VideoKernel 的注释）。
    // 只释放自己的代次：翻页时新条目已认领，release 自行 no-op，
    // 旧条目不许把新条目的播放停掉；关影幕时 stop 排进串行队列，
    // 排在下一次 open 前，不竞态。
    final gen = _gen;
    final path = widget.item.absPath;
    if (gen != null && path != null && VideoKernel.isCurrent(gen)) {
      final at =
          _player?.state.position.inMilliseconds.toDouble() ?? 0;
      VideoKernel.release(gen, path);
      // 关影幕停播（2026-12-29 业主定）：点右上角关闭就是停，不转
      // 后台续播。已被新条目认领（影幕内翻页）时 wasStage 为 false。
      if (wasStage) {
        PlaybackEngine.i.stopStageVideo(widget.item, at / 1000);
      }
    }
    super.dispose();
  }

  double get _aspect {
    // 解码器的显示尺寸包含旋转和像素宽高比，优先于索引里的存储尺寸。
    final v = _player?.state.videoParams;
    final aspect = v?.aspect;
    if (aspect != null && aspect.isFinite && aspect > 0) return aspect;
    final dw = v?.dw, dh = v?.dh;
    if (dw != null && dh != null && dw > 0 && dh > 0) return dw / dh;
    final w = widget.item.width, h = widget.item.height;
    if (w != null && h != null && w > 0 && h > 0) return w / h;
    return 16 / 9;
  }

  static String _tc(Duration d) {
    final total = d.inSeconds;
    final m = (total ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    if (total >= 3600) {
      final h = (total ~/ 3600).toString().padLeft(2, '0');
      return '$h:${m.padLeft(2, '0')}:$s';
    }
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    // 一行诊断：视频这条路上「打开中 / 有画面 / 出错」的判断对不对，
    // 只能从日志里看出来——屏幕上的黑底既可能是没出帧，也可能是解不开。
    if (!_stageLogged) {
      _stageLogged = true;
      traceLog('PREVSTAGE video opening=${_opening ? 1 : 0} '
          'hasFrame=${_hasFrame ? 1 : 0} err=${_error == null ? 0 : 1}');
    }
    if (_quarantined) {
      return _DegradeStage(
        icon: Icons.movie,
        title: '这段视频上次打开时应用异常退出',
        note: '为避免反复闪退，这次没有自动用内置解码器打开它。'
            '可以用系统播放器打开，或显式软解重试（软解避开硬解驱动链）。',
        actionLabel: '用系统播放器打开',
        onAction: widget.item.absPath != null
            ? () => openItemExternally(widget.item.absPath)
            : null,
        secondaryLabel: '软解重试',
        onSecondary: () {
          final p = widget.item.absPath;
          if (p != null) unquarantineVideo(p);
          setState(() {
            _quarantined = false;
            _forceSoftware = true;
            _opening = true;
            _error = null;
          });
          _init();
        },
      );
    }
    if (_error != null) {
      return _DegradeStage(
        icon: Icons.movie,
        title: '这段视频没解出来',
        note: '本机解码器读不了它（$_error）。文件本身可能是残缺的分片，或者编码太冷门。',
        actionLabel: '用系统播放器打开',
        onAction: widget.item.absPath != null
            ? () => openItemExternally(widget.item.absPath)
            : null,
      );
    }
    if (_opening || player == null || _controller == null) {
      return _LoadStage(item: widget.item, phase: '叫起解码器');
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 6),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        children: [
          // 不要按面板尺寸去改播放器输出（`VideoController.setSize`）：
          // 换一次尺寸就等于重建一份输出纹理，实测那一帧从 293ms 涨到 378ms，
          // 而视频看的是原始分辨率，改小并不会更好看。
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: _aspect,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.card),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Video(
                        controller: _controller!,
                        fit: BoxFit.contain,
                        fill: Colors.black,
                        // 不要 high：视频是每帧变化的纹理，bicubic 采样在首帧要
                        // 现编一条 GPU 管线，实测首帧 raster 从 34ms 涨到 380ms
                        // （S12-video-play-enter），帧预算直接被它顶红。
                        filterQuality: FilterQuality.low,
                        controls: NoVideoControls,
                        wakelock: false,
                      ),
                      // 还没出第一帧：整块黑底盖住，说清楚在解首帧、等了多久。
                      // 以前这块是纯黑 + 播放键，和「解码失败」长得一模一样。
                      if (!_hasFrame)
                        Positioned.fill(
                          child: ColoredBox(
                            color: Pal.shadowHeavy,
                            child: _LoadStage(
                              item: widget.item,
                              compact: true,
                              phase: '解码首帧',
                            ),
                          ),
                        ),
                      StreamBuilder<bool>(
                        stream: player.stream.playing,
                        initialData: player.state.playing,
                        builder: (context, snap) {
                          if (snap.data ?? false)
                            return const SizedBox.shrink();
                          return Center(
                            child: GestureDetector(
                              onTap: () {
                                _playIntent = true;
                                player.play();
                              },
                              child: Container(
                                width: 68,
                                height: 68,
                                decoration: BoxDecoration(
                                  color: Pal.mediaScrim,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Pal.outline),
                                ),
                                child: Icon(Icons.play_arrow_rounded,
                                    size: 38, color: Pal.inkMax),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          _bar(player),
        ],
      ),
    );
  }

  Widget _bar(Player player) {
    final dur = player.state.duration;
    return StreamBuilder<Duration>(
      stream: player.stream.position,
      initialData: player.state.position,
      builder: (context, snap) {
        final pos = snap.data ?? Duration.zero;
        final frac = _seeking
            ? _seekFrac
            : (dur.inMilliseconds <= 0
                ? 0.0
                : (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0));
        return Row(
          children: [
            StreamBuilder<bool>(
              stream: player.stream.playing,
              initialData: player.state.playing,
              builder: (context, s) {
                final playing = s.data ?? false;
                return _VBtn(
                  icon:
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  onTap: () {
                    _playIntent = !playing;
                    playing ? player.pause() : player.play();
                  },
                  strong: true,
                );
              },
            ),
            const SizedBox(width: 10),
            Text(
              '${_tc(pos)} / ${_tc(dur)}',
              style: TextStyle(
                fontSize: 12,
                color: Pal.text2,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(child: _seek(player, dur, frac)),
            const SizedBox(width: 12),
            // 自由倍速（2027-01-02 业主 backlog）：此前点击在四档里循环，
            // 停不到中间值；现在点开自由调节面板，滑杆 0.25–3× 步进
            // 0.05，预设档保留在面板里一键到。范围/步进口径见
            // core/playback_rate.dart，音频菜单共用同一套。
            _VBtn(
              label: formatPlaybackRate(_speed),
              onTap: () => showPlaybackRateDialog(
                context,
                initial: _speed,
                onChanged: (rate) {
                  if (!mounted) return;
                  setState(() => _speed = rate);
                  player.setRate(rate);
                },
              ),
            ),
            const SizedBox(width: 6),
            _VBtn(
              icon: _muted || _volume == 0
                  ? Icons.volume_off_rounded
                  : Icons.volume_up_rounded,
              onTap: () {
                final next = !_muted;
                setState(() => _muted = next);
                player.setVolume(next ? 0 : _volume);
              },
            ),
            SizedBox(
              width: 56,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                    trackHeight: 2,
                    activeTrackColor: Pal.accent2,
                    inactiveTrackColor: Pal.veilStrong,
                    thumbColor: Pal.text,
                    overlayShape: SliderComponentShape.noOverlay,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 4)),
                child: Slider(
                  value: _muted ? 0 : _volume,
                  max: 150,
                  onChanged: (v) {
                    setState(() {
                      _volume = v;
                      _muted = v == 0;
                    });
                    player.setVolume(v);
                    lsSet('mediary.video.volume.v1', v.toString());
                  },
                ),
              ),
            ),
            Text('${_volume.round()}',
                style: TextStyle(
                    fontSize: 11,
                    color: Pal.text3,
                    fontFeatures: const [FontFeature.tabularFigures()])),
            const SizedBox(width: 6),
            _VBtn(label: '画面', onTap: () => _showPicturePanel(player)),
            const SizedBox(width: 6),
            _VBtn(label: '字幕', onTap: () => _showSubtitlePanel(player)),
          ],
        );
      },
    );
  }

  void _showPicturePanel(Player player) {
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: Pal.bg2,
          title: const Text('画面'),
          content: SizedBox(
            width: 340,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final e in _picture.entries)
                Row(children: [
                  SizedBox(
                      width: 52,
                      child: Text(_pictureLabels[e.key]!,
                          style: TextStyle(fontSize: 12, color: Pal.text2))),
                  Expanded(
                      child: Slider(
                    value: e.value,
                    min: -100,
                    max: 100,
                    onChanged: (v) {
                      setLocal(() => _picture[e.key] = v);
                      _applyPicture();
                    },
                  )),
                  SizedBox(
                      width: 36,
                      child: Text('${e.value.round()}',
                          style: TextStyle(fontSize: 11, color: Pal.text2))),
                ]),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () {
                  setLocal(() {
                    for (final k in _picture.keys) _picture[k] = 0;
                  });
                  _applyPicture();
                },
                child: const Text('重置')),
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
          ],
        ),
      ),
    );
  }

  void _showSubtitlePanel(Player player) {
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final tracks = player.state.tracks.subtitle;
          final current = player.state.track.subtitle;
          return AlertDialog(
            backgroundColor: Pal.bg2,
            title: const Text('字幕'),
            content: SizedBox(
              width: 360,
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (tracks.isEmpty)
                      Text('没有可用字幕轨。同目录放同名字幕文件（.srt / .ass / .vtt）会自动挂载。',
                          style: TextStyle(fontSize: 12, color: Pal.text2)),
                    for (final t in tracks)
                      ListTile(
                        dense: true,
                        title: Text(t.title ?? t.language ?? '字幕 ${t.id}',
                            style: TextStyle(fontSize: 12, color: Pal.text)),
                        subtitle: t.language == null
                            ? null
                            : Text(t.language!,
                                style:
                                    TextStyle(fontSize: 11, color: Pal.text3)),
                        trailing: current.id == t.id
                            ? Icon(Icons.check, size: 16, color: Pal.accent)
                            : null,
                        onTap: () {
                          player.setSubtitleTrack(t);
                          setLocal(() {});
                        },
                      ),
                    ListTile(
                      dense: true,
                      title: Text('关闭字幕',
                          style: TextStyle(fontSize: 12, color: Pal.text)),
                      trailing: current.id == 'no'
                          ? Icon(Icons.check, size: 16, color: Pal.accent)
                          : null,
                      onTap: () {
                        player.setSubtitleTrack(SubtitleTrack.no());
                        setLocal(() {});
                      },
                    ),
                    const Divider(),
                    Row(children: [
                      SizedBox(
                          width: 52,
                          child: Text('延迟',
                              style:
                                  TextStyle(fontSize: 12, color: Pal.text2))),
                      Expanded(
                          child: Slider(
                              value: _subDelay,
                              min: -5,
                              max: 5,
                              divisions: 100,
                              onChanged: (v) {
                                setLocal(() => _subDelay = v);
                                unawaited(_mpvProp(
                                    'sub-delay', v.toStringAsFixed(2)));
                              })),
                      SizedBox(
                          width: 52,
                          child: Text('${_subDelay.toStringAsFixed(1)}s',
                              style:
                                  TextStyle(fontSize: 11, color: Pal.text2))),
                    ]),
                    Row(children: [
                      SizedBox(
                          width: 52,
                          child: Text('字号',
                              style:
                                  TextStyle(fontSize: 12, color: Pal.text2))),
                      Expanded(
                          child: Slider(
                              value: _subScale,
                              min: 0.5,
                              max: 2.0,
                              divisions: 30,
                              onChanged: (v) {
                                setLocal(() => _subScale = v);
                                unawaited(_mpvProp(
                                    'sub-scale', v.toStringAsFixed(2)));
                              })),
                      SizedBox(
                          width: 52,
                          child: Text('${(_subScale * 100).round()}%',
                              style:
                                  TextStyle(fontSize: 11, color: Pal.text2))),
                    ]),
                  ]),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx), child: const Text('关闭'))
            ],
          );
        },
      ),
    );
  }

  Widget _seek(Player player, Duration dur, double frac) {
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        double at(double dx) => w <= 0 ? 0 : (dx / w).clamp(0.0, 1.0);
        void commit(double f) {
          setState(() => _seeking = false);
          player.seek(Duration(milliseconds: (dur.inMilliseconds * f).round()));
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => commit(at(d.localPosition.dx)),
          onHorizontalDragStart: (d) => setState(() {
            _seeking = true;
            _seekFrac = at(d.localPosition.dx);
          }),
          onHorizontalDragUpdate: (d) =>
              setState(() => _seekFrac = at(d.localPosition.dx)),
          onHorizontalDragEnd: (_) => commit(_seekFrac),
          child: SizedBox(
            height: 20,
            child: Center(
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  Container(
                    height: 3,
                    decoration: BoxDecoration(
                      color: Pal.veilFirm,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  FractionallySizedBox(
                    widthFactor: frac.clamp(0.0, 1.0),
                    child: Container(
                      height: 3,
                      decoration: BoxDecoration(
                        color: Pal.accent2,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment(-1 + 2 * frac.clamp(0.0, 1.0), 0),
                    child: Container(
                      width: _seeking ? 12 : 9,
                      height: _seeking ? 12 : 9,
                      decoration: BoxDecoration(
                          color: Pal.text, shape: BoxShape.circle),
                    ),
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

/// 视频控制条上的小按钮：要么图标，要么文字。
class _VBtn extends StatelessWidget {
  const _VBtn({this.icon, this.label, this.onTap, this.strong = false});
  final IconData? icon;
  final String? label;
  final VoidCallback? onTap;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 30,
        padding: EdgeInsets.symmetric(horizontal: icon != null ? 6 : 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          // "strong"（主按钮）只靠一层更亮的填充表达；琥珀色和额外描边都去掉。
          color: strong ? Pal.outline : Pal.veilStrong,
          borderRadius: BorderRadius.circular(Radii.control),
        ),
        child: icon != null
            ? Icon(icon, size: 17, color: enabled ? Pal.text : Pal.text4)
            : Text(
                label ?? '',
                style: TextStyle(
                  fontSize: 12,
                  color: enabled ? Pal.text : Pal.text4,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
      ),
    );
  }
}

/// 自由倍速面板：视频控制条与音频速率菜单共用（2027-01-02）。
///
/// 滑杆范围/步进/预设口径全在 core/playback_rate.dart，这里只呈现：
/// 拖动吸附到 0.05 网格，吸附值真正变化时才回调 [onChanged] 下发——
/// 滑杆每秒上百次 onChanged 全量下发正是均衡器冻结的教训
/// （docs/research/音频均衡器冻结诊断-20261227-1540.md），速率下发
/// 虽便宜也不重蹈。面板形态沿「画面」面板（AlertDialog + 滑杆行），
/// 不另发明一套浮层。
///
/// 函数名公开（2027-01-02 功能坡补测）：此前私有导致面板零 widget
/// 覆盖，吸附去重/预设/重置/窄窗溢出全靠手测；公开后由
/// test/playback_rate_dialog_test.dart 钉住，调用方仍只有视频
/// 控制条与音频菜单两处。
void showPlaybackRateDialog(
  BuildContext context, {
  required double initial,
  required ValueChanged<double> onChanged,
}) {
  var rate = snapPlaybackRate(initial);
  void apply(double value, StateSetter setLocal) {
    final next = snapPlaybackRate(value);
    if (next == rate) return;
    setLocal(() => rate = next);
    onChanged(next);
  }

  showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: const Text('播放速率'),
        content: SizedBox(
          width: 340,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              SizedBox(
                  width: 52,
                  child: Text(formatPlaybackRate(rate),
                      style: TextStyle(
                          fontSize: 12,
                          color: Pal.text2,
                          fontFeatures: const [
                            FontFeature.tabularFigures()
                          ]))),
              Expanded(
                  child: Slider(
                value: rate,
                min: kPlaybackRateMin,
                max: kPlaybackRateMax,
                divisions: kPlaybackRateDivisions,
                onChanged: (v) => apply(v, setLocal),
              )),
            ]),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final preset in kPlaybackRatePresets)
                  _VBtn(
                    label: formatPlaybackRate(preset),
                    strong: rate == preset,
                    onTap: () => apply(preset, setLocal),
                  ),
              ],
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => apply(1.0, setLocal),
              child: const Text('重置')),
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
        ],
      ),
    ),
  );
}

/* ---------------- pdf ---------------- */

/// PDF 滚轮锚点缩放的滚动偏移换算（纯函数，回归测试钉住）。
///
/// 锚点是视口坐标 [anchor]，缩放前后锚点下的页面点不动——和图片
/// 影幕 ViewerSurface 同一口径。横向：页面在内容宽里居中，锚点
/// 相对页面左缘的距离按倍率 [k] 缩放。纵向：页高按倍率缩放但
/// 页间距/顶距不缩放，所以先定位锚点落在哪一页的哪一处，再按
/// 新页高拼回，不能整段乘 k（深处页间距误差会累积漂移）。
({double h, double v}) pdfZoomAnchorOffsets({
  required List<double> ratios,
  required double pageW,
  required double k,
  required Offset anchor,
  required double hOffset,
  required double vOffset,
  required double contentW,
  required double newContentW,
  double padH = 32,
  double topPad = 10,
  double gap = 12,
}) {
  final pageLeft = (contentW - pageW) / 2;
  final newPageW = pageW * k;
  final newPageLeft = (newContentW - newPageW) / 2;
  final cx = hOffset + anchor.dx;
  final newCx = newPageLeft + (cx - pageLeft) * k;

  final cy = vOffset + anchor.dy;
  var acc = topPad;
  var newAcc = topPad;
  var newCy = cy;
  for (final ratio in ratios) {
    final pageH = pageW * ratio;
    if (cy < acc + pageH + gap) {
      final within = cy - acc;
      newCy = newAcc +
          (within <= pageH ? within * k : pageH * k + (within - pageH));
      break;
    }
    acc += pageH + gap;
    newAcc += pageH * k + gap;
    newCy = newAcc + (cy - acc);
  }
  return (h: newCx - anchor.dx, v: newCy - anchor.dy);
}

/// 第 [index] 页（0 基）顶边在滚动内容里的偏移（纯函数，页码跳转用）。
/// 顶距与页间距不随缩放，只有页高按当前页宽算——与锚点缩放同一口径。
double pdfPageOffset({
  required List<double> ratios,
  required double pageW,
  required int index,
  double topPad = 10,
  double gap = 12,
}) {
  var acc = topPad;
  for (var i = 0; i < index && i < ratios.length; i++) {
    acc += pageW * ratios[i] + gap;
  }
  return acc;
}

/// 桌面：pdfium（本机 dll，常驻 worker isolate 渲染）→ 一页一张位图。
/// 浏览器：内嵌视图交给系统自带阅读器。
///
/// 这里不做「整份文档一次画完」：页面按需渲染、可见的几张优先，其余保持
/// 与真实页面同形的占位——占位上写第几页、等了多久，不写「请稍候」。
class _PdfStage extends StatefulWidget {
  const _PdfStage({required this.item, this.slideshow = true});
  final MediaItem item;

  /// 顶层放映/阅读 Tab 决定，不再有文档区内部双 Tab。
  final bool slideshow;
  @override
  State<_PdfStage> createState() => _PdfStageState();
}

class _PdfStageState extends State<_PdfStage> {
  // 浏览器内嵌视图
  String? _viewType;
  String? _url;

  PdfDoc? _doc;
  bool _degraded = false;
  String _degradeNote = '';
  bool _failed = false;
  String _failNote = '';
  String _phase = '读取文件';

  final Map<int, ui.Image> _pages = <int, ui.Image>{};
  // 分辨率已过期但还在屏上的页：缩放停手重渲时旧位图继续顶着，
  // 新图落地才替换。清掉再渲会在占位与图之间闪一下（2026-12-30 实测）。
  final Set<int> _stalePages = <int>{};
  double _dpr = 1;
  final List<int> _lru = <int>[];
  final List<int> _queue = <int>[];
  final Set<int> _pending = <int>{};
  bool _pumping = false;
  bool _gone = false;
  int _renderW = 0;
  double _lastBoxW = 0;
  final Set<int> _builtLogged = <int>{};

  double _zoom = 1;

  /// 文档模式由顶层影幕 Tab（放映/阅读）决定，切换保留当前页与缩放。
  late bool _slideshow = widget.slideshow;

  /// 放映页内缩放（相对整页适配，1 = 适配）与页左上角视口坐标。
  double _slideZoom = 1;
  Offset _slideOffset = Offset.zero;
  Offset? _doubleTapAt;
  double _pageW = 480;
  double _fitW = 480;
  Size _boxSize = Size.zero;
  Timer? _rerenderTimer;
  int _current = 0;
  ScrollController? _scroll;
  final ScrollController _hScroll = ScrollController();
  // 滑轨悬停/拖动广播：位置线跟着变粗，与文稿影幕同一套。
  final _barHot = ValueNotifier<bool>(false);
  final _barDrag = ValueNotifier<bool>(false);
  // 左下页码输入：滚动时跟随当前页，聚焦编辑时不被滚动改写。
  final _pageCtl = TextEditingController(text: '1');
  final _pageFocus = FocusNode();

  static const double _gap = 12;
  static const int _keepImages = 6;

  /// PDF 页位图内存探针（开发期）。一页 1425×2015 是 11.5MB，渲染要经过
  /// pdfium 的 RGBA 缓冲 → worker 拷贝 → 主 isolate 的 ImmutableBuffer →
  /// `ui.Image` 四处，想知道这四处到底压出多少 RSS，只能在这两处各记一条。
  /// trace 关闭时 `rssMB()` 返回 0 且不写日志，正式版零开销。
  void _pvPdf(String stage, {int? i, int? px}) {
    if (!traceEnabled) return;
    final tail = StringBuffer(' pages=${_pages.length}');
    if (i != null) tail.write(' i=$i');
    if (px != null) tail.write(' px=$px');
    traceLog('PVMEM stage=$stage rss=${rssMB().toStringAsFixed(1)}$tail');
  }

  @override
  void initState() {
    super.initState();
    PreviewOverlay.onPageKey = _onPageKey;
    _init();
  }

  @override
  void didUpdateWidget(covariant _PdfStage old) {
    super.didUpdateWidget(old);
    if (old.slideshow != widget.slideshow) _setMode(widget.slideshow, _doc);
  }

  /// 顶层 Tab 切换模式：保当前页与缩放（落盘在外层 Tab 处）。
  void _setMode(bool slideshow, PdfDoc? doc) {
    if (_slideshow == slideshow) return;
    setState(() {
      _slideshow = slideshow;
      if (slideshow) {
        _slideZoom = _zoom.clamp(0.5, 4.0);
        _zoom = _slideZoom;
        _slideOffset = Offset.zero;
      } else {
        _zoom = _slideZoom.clamp(0.6, 3.0);
      }
    });
    if (!slideshow && doc != null) {
      // 阅读布局落地后滚到当前页顶（_pageW 已按新缩放重算）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final v = _scroll;
        if (!mounted || v == null || !v.hasClients) return;
        v.jumpTo(pdfPageOffset(ratios: [
          for (var i = 0; i < doc.info.pageCount; i++) doc.info.sizeOf(i).ratio
        ], pageW: _pageW, index: _current, gap: _gap)
            .clamp(0.0, v.position.maxScrollExtent));
      });
    }
    _requestPage(_current);
    _pump();
  }

  /// 键盘：放映翻页、阅读滚动（不抢翻页）。页码聚焦时不抢键。
  bool _onPageKey(LogicalKeyboardKey key) {
    if (_doc == null || _pageFocus.hasFocus) return false;
    if (!_slideshow) {
      final v = _scroll;
      if (v == null || !v.hasClients) return false;
      final page = _boxSize.height > 0 ? _boxSize.height * 0.9 : 600.0;
      final delta = switch (key) {
        LogicalKeyboardKey.arrowDown => 120.0,
        LogicalKeyboardKey.arrowUp => -120.0,
        LogicalKeyboardKey.pageDown || LogicalKeyboardKey.space => page,
        LogicalKeyboardKey.pageUp => -page,
        LogicalKeyboardKey.home => -double.infinity,
        LogicalKeyboardKey.end => double.infinity,
        _ => null,
      };
      if (delta == null) return false;
      v.jumpTo((v.offset + delta).clamp(0.0, v.position.maxScrollExtent));
      return true;
    }
    final count = _doc!.info.pageCount;
    switch (key) {
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.pageDown:
      case LogicalKeyboardKey.space:
        _goPage(_current + 1);
        return true;
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.pageUp:
        _goPage(_current - 1);
        return true;
      case LogicalKeyboardKey.home:
        _goPage(0);
        return true;
      case LogicalKeyboardKey.end:
        _goPage(count - 1);
        return true;
      default:
        return false;
    }
  }

  /// 放映翻页：钳制、回整页适配、排当前页渲染。
  void _goPage(int index) {
    final doc = _doc;
    if (doc == null) return;
    final next = index.clamp(0, doc.info.pageCount - 1);
    setState(() {
      _current = next;
      _slideZoom = 1;
      _zoom = 1;
    });
    if (!_pageFocus.hasFocus) _pageCtl.text = '${next + 1}';
    if (!_slideshow) {
      final v = _scroll;
      if (v != null && v.hasClients) {
        v.jumpTo(pdfPageOffset(ratios: [
          for (var i = 0; i < doc.info.pageCount; i++) doc.info.sizeOf(i).ratio
        ], pageW: _pageW, index: next, gap: _gap)
            .clamp(0.0, v.position.maxScrollExtent));
      }
    }
    _requestPage(next);
    _pump();
  }

  /// 放映页内缩放：锚点下内容点不动（page_zoom 公式），
  /// 平移严格夹取不飞出；缩回适配档自动居中。
  void _slideZoomTo(double z,
      {Offset? anchor, required Size viewport, required Size fit}) {
    final next = z.clamp(0.5, 4.0);
    if ((next - _slideZoom).abs() < 0.001) return;
    final point = anchor ?? Offset(viewport.width / 2, viewport.height / 2);
    final k = next / _slideZoom;
    final scaled = Size(fit.width * next, fit.height * next);
    setState(() {
      _slideOffset = clampPageOffset(
        offset: zoomAnchorOffset(offset: _slideOffset, anchor: point, k: k),
        viewport: viewport,
        scaled: scaled,
      );
      _slideZoom = next;
      _zoom = next;
    });
    _scheduleRerender();
  }

  Future<void> _init() async {
    final debugDoc = PreviewStage.debugPdfDoc;
    if (debugDoc != null) {
      _doc = debugDoc;
      _scroll = ScrollController()..addListener(_onScroll);
      return;
    }
    // 浏览器：系统自带阅读器最省事，也不需要往包里塞渲染引擎。
    if (!pdfAvailable) {
      if (supportsEmbeddedViews) {
        await _initEmbedded();
        return;
      }
      if (mounted) {
        setState(() {
          _degraded = true;
          _degradeNote = '本机没有 PDF 渲染组件（pdfium 不在程序目录）。';
        });
      }
      return;
    }
    final item = widget.item;
    try {
      // 本地文件走路径：一份 200MB 的 PDF 不必先整个读进内存。
      final path = item.absPath;
      if (path == null || path.isEmpty) {
        setState(() => _phase = '读取文件');
      }
      final bytes =
          (path == null || path.isEmpty) ? await _itemBytes(item) : null;
      if (!mounted) return;
      setState(() => _phase = '解析文档');
      final doc = await openPdf(path: path, bytes: bytes);
      if (!mounted) {
        doc?.dispose();
        return;
      }
      if (doc == null) {
        setState(() {
          _failed = true;
          _failNote = describePdfError(pdfLastError);
        });
        return;
      }
      setState(() {
        _doc = doc;
        _scroll = ScrollController()..addListener(_onScroll);
      });
      // 首屏尺寸由 build 里的 LayoutBuilder 给出，渲染在那一帧之后启动，
      // 免得先按 0 宽渲一张再丢掉。
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _failNote = '$e';
      });
    }
  }

  Future<void> _initEmbedded() async {
    try {
      final item = widget.item;
      final bytes = await _itemBytes(item);
      final url = await _urlFor(item);
      _url = url;
      _viewType = hostPdf(url: url ?? '', bytes: bytes);
      if (!mounted) return;
      setState(() {
        if (_viewType == null) {
          _degraded = true;
          _degradeNote = '这个浏览器没有内嵌 PDF 视图。';
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _degraded = true;
          _degradeNote = '内嵌视图没建起来。';
        });
      }
    }
  }

  @override
  void dispose() {
    _gone = true;
    if (PreviewOverlay.onPageKey == _onPageKey) {
      PreviewOverlay.onPageKey = null;
    }
    _rerenderTimer?.cancel();
    _scroll?.dispose();
    _hScroll.dispose();
    _barHot.dispose();
    _barDrag.dispose();
    _pageCtl.dispose();
    _pageFocus.dispose();
    _pvPdf('pdf-dispose-in');
    for (final img in _pages.values) {
      // 关闭预览时这些页图可能还在这一帧的绘制里：延后一帧再释放。
      disposeImageAfterFrame(img);
    }
    _pages.clear();
    _pvPdf('pdf-dispose-out');
    _doc?.dispose();
    if (_url != null) revokeObjectUrl(_url!);
    super.dispose();
  }

  /* ------------ 渲染队列 ------------ */

  /// 只排当前页。
  ///
  /// 以前这里排「当前页前后各一两页」：打开一份 3 页 PDF 会在同一秒里渲三张
  /// 1425×2015 的位图（约 34MB），UI 侧光是接收与解码就吃掉 S12 打开段
  /// 553ms 超标量的大半。可见区其实只有第一页，后面两页是白准备的。
  /// 现在谁被构建谁排自己（`_pageItem` 里也调这里），滚动到下一页时会照常
  /// 渲染，用户看到的是「下一页先占位再出图」，和常见阅读器一致。
  void _requestPage(int center) {
    final doc = _doc;
    if (doc == null) return;
    final i = center;
    if (i < 0 || i >= doc.info.pageCount) return;
    if (_pending.contains(i)) return;
    if (_pages.containsKey(i) && !_stalePages.contains(i)) return;
    _pending.add(i);
    _queue.add(i);
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (_queue.isNotEmpty && !_gone) {
        // 离当前页最近的先出：翻页时等的是「你在看的那张」。
        _queue.sort(
            (a, b) => (a - _current).abs().compareTo((b - _current).abs()));
        final i = _queue.removeAt(0);
        final doc = _doc;
        if (doc == null) break;
        if (_pages.containsKey(i) && !_stalePages.contains(i)) {
          _pending.remove(i);
          continue;
        }
        final sw = Stopwatch()..start();
        // 邻页等一帧再渲：打开 PDF 时一次要渲当前页 + 前后两页，三张
        // 1425×2015 的位图挤在同一帧里落地，实测把 S12-pdf-enter 的 build
        // 顶到 122ms（上限 120）。当前页先上屏，其余每帧补一张。
        if (i != _current &&
            _pages.containsKey(_current) &&
            !_stalePages.contains(_current)) {
          await SchedulerBinding.instance.endOfFrame;
          if (_gone) break;
        }
        final renderW = _renderW;
        final bmp = await traceSpanAsync('pdfpage-render', () {
          _pvPdf('pdf-render-in', i: i);
          return doc.renderPage(i, width: math.max(400, renderW).toDouble());
        });
        _pvPdf('pdf-render-out', i: i, px: bmp?.width);
        _pending.remove(i);
        if (_gone) break;
        if (bmp == null) {
          // 渲失败就留旧位图当最终图，不反复重试闪占位。
          _stalePages.remove(i);
          continue;
        }
        final img = await _decodePixels(bmp);
        _pvPdf('pdf-decoded', i: i, px: img?.width);
        if (_gone) {
          disposeImageAfterFrame(img);
          break;
        }
        if (img == null) {
          _stalePages.remove(i);
          continue;
        }
        // 新图落地才换旧图，同一帧替换，中间不经过占位。
        final old = _pages[i];
        _pages[i] = img;
        if (old != null && !identical(old, img)) {
          disposeImageAfterFrame(old);
        }
        _lru.remove(i);
        _lru.add(i);
        if (renderW == _renderW) {
          _stalePages.remove(i);
        } else {
          // 渲染途中又缩放了：这张分辨率已过期，排队按新宽再渲，
          // 屏上仍是这张顶着，不闪。
          _stalePages.add(i);
          _requestPage(i);
        }
        _trimPages();
        traceLog(
            'PDFPAGE i=$i px=${bmp.width}x${bmp.height} ms=${sw.elapsedMilliseconds}');
        if (mounted) setState(() {});
      }
    } finally {
      _pumping = false;
    }
  }

  Future<ui.Image?> _decodePixels(PdfBitmap bmp) {
    // 整段（收字节 → 建 ImmutableBuffer → 出帧）才是 UI 线程被占住的那段，
    // 单独计时进 `SPAN`：S12 里「w=104 build=66」这种帧到底花在哪，只能靠它。
    return traceSpanAsync('pdfpage-decode', () async {
      // 走 `ImageDescriptor` 而不是 `decodeImageFromPixels`：后者会把
      // 1425×2015（约 11.5MB RGBA）的转换压回 UI 线程。S12 打开 PDF 的实测
      // 就是这一下——单帧 `wait=177ms build=122.3ms`，刚好越过 build 上限 120ms。
      ui.ImmutableBuffer? buffer;
      ui.ImageDescriptor? descriptor;
      ui.Codec? codec;
      try {
        buffer = await ui.ImmutableBuffer.fromUint8List(bmp.rgba);
        descriptor = ui.ImageDescriptor.raw(
          buffer,
          width: bmp.width,
          height: bmp.height,
          pixelFormat: ui.PixelFormat.rgba8888,
        );
        codec = await descriptor.instantiateCodec();
        final frame = await codec.getNextFrame();
        return frame.image;
      } catch (_) {
        return null;
      } finally {
        codec?.dispose();
        descriptor?.dispose();
        buffer?.dispose();
      }
    });
  }

  void _trimPages() {
    while (_lru.length > _keepImages) {
      final key = _lru.removeAt(0);
      _stalePages.remove(key);
      // LRU 淘汰的页图很可能就是刚才那一帧画的：延后一帧再释放。
      disposeImageAfterFrame(_pages.remove(key));
    }
  }

  /// 标记现有页分辨率过期并排队重渲，旧位图留在屏上顶着。
  void _markPagesStale() {
    _pvPdf('pdf-stale-in');
    _stalePages.addAll(_pages.keys);
    for (final i in _stalePages.toList()) {
      _requestPage(i);
    }
    _requestPage(_current);
    _pump();
    _pvPdf('pdf-stale-out');
  }

  int _wantRenderPx() => (_pageW * _dpr).clamp(480.0, 1600.0).round();

  void _onScroll() {
    final doc = _doc;
    final ctl = _scroll;
    if (doc == null || ctl == null || !ctl.hasClients) return;
    final off = ctl.offset;
    var acc = 0.0;
    var idx = 0;
    for (var i = 0; i < doc.info.pageCount; i++) {
      final h = _pageW * doc.info.sizeOf(i).ratio + _gap;
      if (off < acc + h * 0.55) {
        idx = i;
        break;
      }
      acc += h;
      idx = i;
    }
    if (idx != _current) {
      setState(() => _current = idx);
      if (!_pageFocus.hasFocus) _pageCtl.text = '${idx + 1}';
    }
    _requestPage(idx);
    _pump();
  }

  /// 页码输入跳转：1 基、超限钳制、非法恢复当前页。
  void _jumpToPage(String raw) {
    final doc = _doc;
    final v = _scroll;
    if (doc == null) return;
    final n = int.tryParse(raw.trim());
    if (n == null) {
      _pageCtl.text = '${_current + 1}';
      return;
    }
    final idx = (n - 1).clamp(0, doc.info.pageCount - 1);
    _pageCtl.text = '${idx + 1}';
    if (_slideshow) {
      _goPage(idx);
      return;
    }
    if (v != null && v.hasClients) {
      final off = pdfPageOffset(
        ratios: [
          for (var i = 0; i < doc.info.pageCount; i++) doc.info.sizeOf(i).ratio
        ],
        pageW: _pageW,
        index: idx,
        gap: _gap,
      );
      v.jumpTo(off.clamp(0.0, v.position.maxScrollExtent));
    }
    setState(() => _current = idx);
    _requestPage(idx);
    _pump();
  }

  /// 缩放停手后才按新分辨率重渲：滚轮连滚时每格都重渲浪费，
  /// 旧位图先拉伸顶着（和图片影幕同一手感），停手 400ms 标记
  /// 过期排队重渲，新图落地原子替换，中间不经过占位、不闪。
  void _scheduleRerender() {
    _rerenderTimer?.cancel();
    _rerenderTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted || _gone) return;
      _renderW = _wantRenderPx();
      _markPagesStale();
    });
  }

  /// 以视口坐标 [anchor] 为不动点缩放（滚轮锚光标、按钮锚中心）。
  void _setZoom(double z, {Offset? anchor}) {
    final next = z.clamp(0.6, 3.0);
    if ((next - _zoom).abs() < 0.001) return;
    final doc = _doc;
    final point = anchor ?? Offset(_boxSize.width / 2, _boxSize.height / 2);
    ({double h, double v})? offsets;
    if (doc != null && _boxSize.width > 0) {
      offsets = pdfZoomAnchorOffsets(
        ratios: [
          for (var i = 0; i < doc.info.pageCount; i++) doc.info.sizeOf(i).ratio
        ],
        pageW: _pageW,
        k: next / _zoom,
        anchor: point,
        hOffset: _hScroll.hasClients ? _hScroll.offset : 0,
        vOffset: (_scroll?.hasClients ?? false) ? _scroll!.offset : 0,
        contentW: math.max(_boxSize.width, _pageW + 64),
        newContentW: math.max(_boxSize.width, _fitW * next + 64),
        gap: _gap,
      );
    }
    setState(() => _zoom = next);
    _scheduleRerender();
    if (offsets != null) {
      // 新布局落地后才有新滚动范围，延到帧后跳，锚点才钉得住。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_hScroll.hasClients) {
          _hScroll
              .jumpTo(offsets!.h.clamp(0.0, _hScroll.position.maxScrollExtent));
        }
        final v = _scroll;
        if (v != null && v.hasClients) {
          v.jumpTo(offsets!.v.clamp(0.0, v.position.maxScrollExtent));
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return buildSpan('pdfstage', () => _build(context));
  }

  Widget _build(BuildContext context) {
    if (_degraded) {
      return _DegradeStage(
        icon: Icons.picture_as_pdf,
        title: 'PDF 打不开内嵌阅读',
        note: _degradeNote.isEmpty ? '可以用系统程序打开。' : '$_degradeNote 可以用系统程序打开。',
        actionLabel: '用系统程序打开',
        onAction: widget.item.absPath != null
            ? () => openItemExternally(widget.item.absPath)
            : null,
      );
    }
    if (_failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ErrorStage(message: 'PDF 打不开 · $_failNote'),
            if (widget.item.absPath != null) ...[
              const SizedBox(height: 10),
              TextButton(
                onPressed: () => openItemExternally(widget.item.absPath!),
                child: const Text('用系统程序打开', style: TextStyle(fontSize: 11)),
              ),
            ],
          ],
        ),
      );
    }
    if (_viewType != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(32, 0, 32, 0),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.card),
              child: _PlatformStage(viewType: _viewType!),
            ),
          ),
        ),
      );
    }
    final doc = _doc;
    if (doc == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: _LoadStage(item: widget.item, phase: _phase),
      );
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        if (_slideshow) return _slideshowLayout(context, doc, box);
        const padH = 32.0;
        // 右侧 24 滑轨 + 2 右缘在视口外（与文稿影幕同一口径），
        // 内容视口不含轨道，页宽/锚点都按内容宽算。
        final contentW = math.max(240.0, box.maxWidth - 26);
        final availW = math.max(240.0, contentW - padH * 2);
        final fitW = math.min(availW, 900.0);
        _fitW = fitW;
        _boxSize = Size(contentW, box.maxHeight);
        _pageW = fitW * _zoom;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        _dpr = dpr;
        if ((box.maxWidth - _lastBoxW).abs() > 1) {
          _lastBoxW = box.maxWidth;
          traceLog(
              'PDFFIT box=${box.maxWidth.round()}x${box.maxHeight.round()} '
              'availW=${availW.round()} fitW=${fitW.round()} pageW=${_pageW.round()} '
              'dpr=$dpr');
        }
        final wantPx = _wantRenderPx();
        // 窗口尺寸变了，渲染分辨率跟着变；偏差超 15% 才重渲。
        // 缩放走 _scheduleRerender 停手重渲，这里只管首渲：
        // _renderW 为 0 是刚打开，立刻按新宽渲（旧图顶着，不清页）。
        final base = _renderW == 0 ? wantPx : _renderW;
        if (_renderW != wantPx && (wantPx - _renderW).abs() / base > 0.15) {
          final first = _renderW == 0;
          _renderW = wantPx;
          if (first) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              _markPagesStale();
            });
          }
        }
        return Column(
          children: [
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    // 操作口径（2026-12-30 业主定）：滚轮就是缩放、锚光标，
                    // 和图片影幕同一手感；Shift+滚轮纵向翻页，左键拖动平移。
                    // 列表禁自滚（NeverScrollable），滚轮只走这里一处，
                    // 免得缩放与翻页同时响应。
                    child: Listener(
                      onPointerSignal: (e) {
                        if (e is! PointerScrollEvent) return;
                        if (HardwareKeyboard.instance.isShiftPressed) {
                          final v = _scroll;
                          if (v != null && v.hasClients) {
                            v.jumpTo((v.offset + e.scrollDelta.dy)
                                .clamp(0.0, v.position.maxScrollExtent));
                          }
                          return;
                        }
                        final factor = wheelZoomFactor(e.scrollDelta.dy);
                        _setZoom(_zoom * factor, anchor: e.localPosition);
                      },
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanUpdate: (d) {
                          final v = _scroll;
                          if (v != null && v.hasClients) {
                            v.jumpTo((v.offset - d.delta.dy)
                                .clamp(0.0, v.position.maxScrollExtent));
                          }
                          if (_hScroll.hasClients) {
                            _hScroll.jumpTo((_hScroll.offset - d.delta.dx)
                                .clamp(0.0, _hScroll.position.maxScrollExtent));
                          }
                        },
                        // 放大到比视口还宽时得能往右挪，否则右半边字永远看不见。
                        child: SingleChildScrollView(
                          controller: _hScroll,
                          scrollDirection: Axis.horizontal,
                          physics: const NeverScrollableScrollPhysics(),
                          child: SizedBox(
                            width: math.max(contentW, _pageW + padH * 2),
                            child: ListView.builder(
                              controller: _scroll,
                              physics: const NeverScrollableScrollPhysics(),
                              padding:
                                  const EdgeInsets.fromLTRB(padH, 10, padH, 16),
                              itemCount: doc.info.pageCount,
                              itemBuilder: (BuildContext context, int i) =>
                                  _pageItem(doc, i),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: SizedBox(
                      width: 24,
                      child: Stack(children: [
                        Positioned.fill(
                          child: IgnorePointer(
                            child: ScrollLineIndicator(
                              controller: _scroll!,
                              hot: _barHot,
                              drag: _barDrag,
                            ),
                          ),
                        ),
                        Positioned.fill(
                          child: SlimScrollbar(
                            controller: _scroll!,
                            hot: _barHot,
                            drag: _barDrag,
                          ),
                        ),
                      ]),
                    ),
                  ),
                ],
              ),
            ),
            _bar(doc),
          ],
        );
      },
    );
  }

  /// 放映：一页完整适配窗口，翻页按钮/键盘/单击下一页，
  /// 滚轮锚光标缩放、双击适配↔200%、拖动平移严格夹取。
  Widget _slideshowLayout(
      BuildContext context, PdfDoc doc, BoxConstraints box) {
    const barH = 64.0;
    const tabsH = 38.0;
    final viewport =
        Size(box.maxWidth, math.max(160.0, box.maxHeight - barH - tabsH));
    final ratio = doc.info.sizeOf(_current).ratio;
    final fit = fitPageSize(viewport: viewport, ratio: ratio);
    _fitW = fit.width;
    _pageW = fit.width * _slideZoom;
    _zoom = _slideZoom;
    _boxSize = viewport;
    _dpr = MediaQuery.devicePixelRatioOf(context);
    final wantPx = _wantRenderPx();
    if (_renderW == 0) {
      _renderW = wantPx;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _markPagesStale();
      });
    }
    final scaled = Size(fit.width * _slideZoom, fit.height * _slideZoom);
    // 适配及以下居中；放大后夹回合法范围（窗口变尺寸也不飞出）。
    _slideOffset = clampPageOffset(
        offset: _slideZoom <= 1
            ? Offset((viewport.width - scaled.width) / 2,
                (viewport.height - scaled.height) / 2)
            : _slideOffset,
        viewport: viewport,
        scaled: scaled);
    _requestPage(_current);
    _pump();
    final img = _pages[_current];
    final page = img == null
        ? _PdfPageBox(
            width: fit.width,
            height: fit.height,
            index: _current + 1,
            total: doc.info.pageCount)
        : Container(
            width: fit.width,
            height: fit.height,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: Pal.paper,
              borderRadius: BorderRadius.circular(Radii.card),
              boxShadow: [
                BoxShadow(
                    color: Pal.shadow, blurRadius: 14, offset: Offset(0, 4))
              ],
            ),
            child: RawImage(
                image: img,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium),
          );
    return Column(
      children: [
        SizedBox(
          height: viewport.height,
          child: ClipRect(
            child: Listener(
              onPointerSignal: (e) {
                if (e is! PointerScrollEvent) return;
                _slideZoomTo(_slideZoom * wheelZoomFactor(e.scrollDelta.dy),
                    anchor: e.localPosition, viewport: viewport, fit: fit);
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_slideZoom <= 1) _goPage(_current + 1);
                },
                onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
                onDoubleTap: () => _slideZoomTo(_slideZoom > 1 ? 1 : 2,
                    anchor: _doubleTapAt, viewport: viewport, fit: fit),
                onPanUpdate: (d) {
                  if (_slideZoom <= 1) return;
                  setState(() {
                    _slideOffset = clampPageOffset(
                        offset: _slideOffset + d.delta,
                        viewport: viewport,
                        scaled: scaled);
                  });
                },
                child: Stack(
                  children: [
                    Positioned(
                      left: _slideOffset.dx,
                      top: _slideOffset.dy,
                      child: Transform.scale(
                        scale: _slideZoom,
                        alignment: Alignment.topLeft,
                        child: page,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        _bar(doc, viewport: viewport, fit: fit),
      ],
    );
  }

  Widget _pageItem(PdfDoc doc, int i) {
    final size = doc.info.sizeOf(i);
    final h = _pageW * size.ratio;
    final img = _pages[i];
    if (img != null && !_builtLogged.contains(i)) {
      _builtLogged.add(i);
      traceLog(
          'PDFITEM i=$i hasImg=true pageW=${_pageW.round()} h=${h.round()} '
          'img=${img.width}x${img.height}');
    }
    if (_stalePages.contains(i)) {
      _requestPage(i);
      _pump();
    }
    if (img == null) {
      _requestPage(i);
      _pump();
      return Padding(
        padding: const EdgeInsets.only(bottom: _gap),
        child: Center(
          child: _PdfPageBox(
            width: _pageW,
            height: h,
            index: i + 1,
            total: doc.info.pageCount,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: Center(
        child: Container(
          width: _pageW,
          height: h,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Pal.paper,
            borderRadius: BorderRadius.circular(Radii.card),
            boxShadow: [
              BoxShadow(color: Pal.shadow, blurRadius: 14, offset: Offset(0, 4))
            ],
          ),
          child: RawImage(
              image: img,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium),
        ),
      ),
    );
  }

  Widget _bar(PdfDoc doc, {Size? viewport, Size? fit}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(32, 6, 26, 10),
      child: Row(
        children: [
          _iconBtn(Icons.chevron_left, '上一页',
              _current > 0 ? () => _goPage(_current - 1) : null),
          const SizedBox(width: 2),
          _iconBtn(
              Icons.chevron_right,
              '下一页',
              _current < doc.info.pageCount - 1
                  ? () => _goPage(_current + 1)
                  : null),
          const SizedBox(width: 8),
          // 左下页码可直接输入跳转（回车生效、超限钳制），
          // 后面跟总页数；聚焦全选方便覆盖重打。
          SizedBox(
            width: 52,
            child: Focus(
              onFocusChange: (has) {
                if (has) {
                  _pageCtl.selection = TextSelection(
                      baseOffset: 0, extentOffset: _pageCtl.text.length);
                } else if (_pageCtl.text.trim().isEmpty) {
                  _pageCtl.text = '${_current + 1}';
                }
              },
              child: TextField(
                controller: _pageCtl,
                focusNode: _pageFocus,
                textAlign: TextAlign.center,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: TextStyle(
                    fontSize: 12,
                    color: Pal.text,
                    fontFeatures: const [FontFeature.tabularFigures()]),
                cursorColor: Pal.accent,
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: Pal.bg2,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(Radii.control),
                    borderSide: BorderSide(color: Pal.line),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(Radii.control),
                    borderSide: BorderSide(color: Pal.line),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(Radii.control),
                    borderSide: BorderSide(color: Pal.accentLine),
                  ),
                ),
                onSubmitted: _jumpToPage,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text('/ ${doc.info.pageCount}',
              style: TextStyle(
                  fontSize: 11, color: Pal.text2, letterSpacing: 0.4)),
          const SizedBox(width: 10),
          Text('${(_zoom * 100).round()}%',
              style: TextStyle(fontSize: 10, color: Pal.text4)),
          const SizedBox(width: 10),
          Text(_slideshow ? '单击/方向键下一页 · 滚轮缩放 · 双击适配' : '滚轮缩放 · Shift+滚轮滚动 · 方向键滚动',
              style: TextStyle(fontSize: 10, color: Pal.text4)),
          const Spacer(),
          const SizedBox(width: 10),
          _iconBtn(
              Icons.remove,
              '缩小',
              () => _slideshow && viewport != null && fit != null
                  ? _slideZoomTo(_slideZoom / 1.25,
                      viewport: viewport, fit: fit)
                  : _setZoom(_zoom / 1.25)),
          const SizedBox(width: 2),
          _iconBtn(
              Icons.add,
              '放大',
              () => _slideshow && viewport != null && fit != null
                  ? _slideZoomTo(_slideZoom * 1.25,
                      viewport: viewport, fit: fit)
                  : _setZoom(_zoom * 1.25)),
          if (widget.item.absPath != null) ...[
            const SizedBox(width: 10),
            TextButton(
              onPressed: () => openItemExternally(widget.item.absPath!),
              child: const Text('用系统程序打开', style: TextStyle(fontSize: 11)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _iconBtn(IconData icon, String tip, VoidCallback? onTap) {
    return Tooltip(
      message: tip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.control),
        child: SizedBox(
          width: 26,
          height: 26,
          child: Icon(icon,
              size: 15, color: onTap == null ? Pal.text4 : Pal.text2),
        ),
      ),
    );
  }

}

/// 一页的「还没来」：形状按真实页面比例给死，文案写第几页、等了多久。
/// 不给百分比——pdfium 没有可靠的进度可读，编一个就是假动作。
class _PdfPageBox extends StatefulWidget {
  const _PdfPageBox({
    required this.width,
    required this.height,
    required this.index,
    required this.total,
  });

  final double width;
  final double height;
  final int index;
  final int total;

  @override
  State<_PdfPageBox> createState() => _PdfPageBoxState();
}

class _PdfPageBoxState extends State<_PdfPageBox> {
  final Stopwatch _clock = Stopwatch()..start();
  Timer? _tick;
  int _secs = 0;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      final s = _clock.elapsedMilliseconds ~/ 1000;
      if (s == _secs) return;
      setState(() => _secs = s);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stuck = _secs >= 12;
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: Stack(
        children: [
          _PulseBox(width: widget.width, height: widget.height),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '第 ${widget.index} 页 / 共 ${widget.total} 页',
                  style: TextStyle(
                      fontSize: 12, color: Pal.text2, letterSpacing: 0.2),
                ),
                const SizedBox(height: 8),
                const _Bar(width: 118),
                const SizedBox(height: 7),
                Text(
                  _secs <= 0 ? '正在排版' : '正在排版 · 已等 $_secs 秒',
                  style: TextStyle(
                      fontSize: 10, color: Pal.text4, letterSpacing: 0.4),
                ),
                if (stuck) ...[
                  const SizedBox(height: 8),
                  Text(
                    '这页还没回来 · 换页再回来看看，或用系统程序打开',
                    style: TextStyle(fontSize: 10, color: Pal.text),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/* ---------------- audio ---------------- */
/// Real amplitude envelope decoded from the file. The audition window is
/// highlighted so the most recognisable passage is findable at a glance.
/// When no envelope is available we draw a flat baseline — never a fabricated
/// shape, because a made-up waveform would misrepresent the sound.
class _Waveform extends StatefulWidget {
  const _Waveform({
    required this.peaks,
    required this.progress,
    required this.onSeek,
    this.enabled = true,
    this.auditionFrom,
    this.auditionTo,
  });

  final List<double>? peaks;
  final double progress;
  final void Function(double fraction) onSeek;
  final bool enabled;
  final double? auditionFrom;
  final double? auditionTo;

  @override
  State<_Waveform> createState() => _WaveformState();
}

class _WaveformState extends State<_Waveform> {
  double? _dragFrac;

  @override
  Widget build(BuildContext context) {
    final peaks = widget.peaks;
    final progress = _dragFrac ?? widget.progress;
    final onSeek = widget.onSeek;
    final enabled = widget.enabled;
    final auditionFrom = widget.auditionFrom;
    final auditionTo = widget.auditionTo;
    // 细条：段数随宽度走（约 1.4px 一段，上限 720），数据源是影幕打开即
    // 解析的 4096 段高密峰值；粗包络（索引 32 段/缩略图 96 段）只在细化
    // 到达前垫着，不再拉伸充数当终态。
    final src = peaks;
    return LayoutBuilder(builder: (context, c) {
      // 条宽随采样密度走：粗包络（≤128 段）配粗条，细峰值配细条，
      // 不拿粗数据拉成一排细条假装精细。
      final fine = src != null && src.length > 128;
      final buckets = fine
          ? (c.maxWidth / 1.2).round().clamp(220, 860).toInt()
          : (c.maxWidth / 6).round().clamp(48, 140).toInt();
      final bars = (src == null || src.isEmpty)
          ? List<double>.filled(buckets, 0.14)
          : List<double>.generate(buckets, (i) {
              final a = (i * src.length / buckets).floor();
              final b =
                  math.max(a + 1, ((i + 1) * src.length / buckets).ceil());
              var m = 0.0;
              for (var j = a; j < b && j < src.length; j++) {
                if (src[j] > m) m = src[j];
              }
              return m.clamp(0.05, 1.0);
            });
      final paint = CustomPaint(
        painter: _WavePainter(
          barRatio: fine ? 0.42 : 0.62,
          bars: bars,
          progress: progress,
          dragging: _dragFrac != null,
          auditionFrom: src == null ? null : auditionFrom,
          auditionTo: src == null ? null : auditionTo,
        ),
        size: Size(c.maxWidth, c.maxHeight),
      );
      if (!enabled) return paint;
      double fracAt(double dx) => (dx / c.maxWidth).clamp(0.0, 1.0);
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => onSeek(fracAt(d.localPosition.dx)),
          onHorizontalDragStart: (d) =>
              setState(() => _dragFrac = fracAt(d.localPosition.dx)),
          onHorizontalDragUpdate: (d) =>
              setState(() => _dragFrac = fracAt(d.localPosition.dx)),
          onHorizontalDragEnd: (_) {
            final f = _dragFrac;
            setState(() => _dragFrac = null);
            if (f != null) onSeek(f);
          },
          onHorizontalDragCancel: () => setState(() => _dragFrac = null),
          child: paint,
        ),
      );
    });
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.bars,
    this.barRatio = 0.42,
    required this.progress,
    this.dragging = false,
    this.auditionFrom,
    this.auditionTo,
  });
  final List<double> bars;
  final double barRatio;
  final double progress;
  final bool dragging;
  final double? auditionFrom;
  final double? auditionTo;

  @override
  void paint(Canvas canvas, Size size) {
    final n = bars.length;
    final slot = size.width / n;
    final w = math.max(0.9, slot * barRatio);
    final paint = Paint()..style = PaintingStyle.fill;

    final from = auditionFrom, to = auditionTo;
    if (from != null && to != null && to > from) {
      paint.color = Pal.accent.withValues(alpha: 0.10);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(from * size.width, 0, to * size.width, size.height),
          Radius.circular(Radii.chip),
        ),
        paint,
      );
    }

    for (var i = 0; i < n; i++) {
      final x = i * slot + (slot - w) / 2;
      final h = size.height * bars[i];
      final y = (size.height - h) / 2;
      final f = i / n;
      final played = f <= progress;
      final inAudition = from != null && to != null && f >= from && f <= to;
      paint.color = played
          ? Pal.accent
          : inAudition
              ? Pal.text2
              : Pal.veilFirm;
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(x, y, w, h), Radius.circular(Radii.dot)),
          paint);
    }

    // 进行线：当前时间点竖线 + 顶部把手，可拖动 seek。
    final px = (progress.clamp(0.0, 1.0)) * size.width;
    paint.color = Pal.accent;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
            px - (dragging ? 1.5 : 1), 0, dragging ? 3 : 2, size.height),
        Radius.circular(Radii.dot),
      ),
      paint,
    );
    canvas.drawCircle(Offset(px, 6), dragging ? 6 : 4.5, paint);
    paint.color = Pal.bg;
    canvas.drawCircle(Offset(px, 6), dragging ? 2.5 : 1.8, paint);
  }

  @override
  bool shouldRepaint(covariant _WavePainter old) =>
      old.progress != progress ||
      old.dragging != dragging ||
      old.barRatio != barRatio ||
      old.bars != bars ||
      old.auditionFrom != auditionFrom ||
      old.auditionTo != auditionTo;
}

/// 当前播放 + 播放队列（Figma「Mediary · 听觉中心」8:91 / 8:93）。
///
/// 左边「当前播放」占满剩余宽度，右边「播放队列」固定 360；可用宽度不足 900
/// 时只留左边那块——两栏硬挤到一起，两边的字都要被截。
///
/// 队列不另存一份数据：它就是这个灯箱会话里所有音频条目，按列表顺序排。
/// 所以上一首 / 下一首 / 点队列里的一行，走的都是灯箱自己的翻页通道
/// （[onIndex]），胶片条和右栏会跟着一起换。
class _AudioStage extends StatefulWidget {
  const _AudioStage({
    required this.lib,
    required this.item,
    required this.thumbs,
    required this.list,
    required this.onIndex,
  });

  final Library lib;
  final MediaItem item;
  final ThumbEngine thumbs;

  /// 这次灯箱会话的完整列表；队列＝其中 kind 为音频的条目。
  final List<MediaItem> list;

  /// 换到列表里的第几条（灯箱的翻页通道）。
  final void Function(int index) onIndex;

  @override
  State<_AudioStage> createState() => _AudioStageState();
}

class _AudioStageState extends State<_AudioStage> {
  static const double _cardMaxW = 760;

  /// 队列按列表缓存：每换一首都会重挂一次 State，但列表还是同一份，
  /// 不能每次都把十几万条重新筛一遍。
  static List<MediaItem>? _queueCache;
  static List<MediaItem>? _queueFor;

  static List<MediaItem> _queueOf(List<MediaItem> list) {
    if (identical(_queueFor, list)) return _queueCache!;
    final out = <MediaItem>[
      for (final i in list)
        if (i.kind == MediaKind.audio) i,
    ];
    _queueFor = list;
    return _queueCache = out;
  }

  // 播放归常驻引擎（PlaybackEngine），这里只是它的镜像：预览打开正在播
  // 的歌不打断进度，关掉预览不停播，底栏与预览进度天然同步。
  PlaybackEngine get _engine => PlaybackEngine.i;
  bool _playing = false;
  double _pos = 0;
  double _dur = 0;
  double _vol = 0.85;
  double _rate = 1.0;
  bool _repeat = false;
  late List<MediaItem> _queue;

  static const String _eqPrefsKey = 'mediary.audio.equalizer.v1';

  static List<double> _readEqualizer() {
    try {
      final raw = jsonDecode(lsGet(_eqPrefsKey) ?? '');
      if (raw is List && raw.length == audioEqualizerFrequencies.length) {
        final gains = <double>[];
        for (final value in raw) {
          if (value is! num || !value.isFinite)
            return List<double>.filled(audioEqualizerFrequencies.length, 0);
          gains.add(value.toDouble().clamp(-12.0, 12.0).toDouble());
        }
        return gains;
      }
    } catch (_) {}
    return List<double>.filled(audioEqualizerFrequencies.length, 0);
  }

  int _eqSeq = 0;

  void _applyEqualizer(List<double> gains) {
    if (!mounted) return;
    final next = List<double>.from(gains);
    // 不 setState：_eq 只在打开均衡器弹窗时读一次，整页重建纯属浪费——
    // 拖动时每秒上百次整页重建正是 2026-12-27 冻结的放大器之一
    // （docs/research/音频均衡器冻结诊断-20261227-1540.md）。
    _engine.setEqualizer(next);
  }

  void _showEqualizer() {
    unawaited(showDialog<void>(
      context: context,
      builder: (_) =>
          AudioEqualizerDialog(initial: _engine.eq, onChanged: _applyEqualizer),
    ));
  }

  /// 还在准备（取 URL、开解码后端、量时长）。
  ///
  /// 之前没有这个位：`_clip == null` 在「还没开始」和「这台机器放不了」
  /// 两种情况下是同一个值，于是刚打开的那零点几秒里，播放键已经按「不可用」
  /// 画出来了，底下还挂着「用系统播放器打开」——等于在加载中说了一句错话。
  bool _boot = true;

  /// 影幕高密波形（4096 段，打开即向服务解析，异步到达后替换粗包络）。
  List<double>? _hiPeaks;
  String? _hiFor;

  /// 细波形还在生成：先画缩略图粗波形，底下提示一句人话，到了再替换。
  bool _waveRefining = false;

  /// 桌面端没有解码后端：保留封面 / 标题 / 包络波形，但不建定时器、不播放。
  bool get _offline => _engine.current?.id == widget.item.id && _engine.offline;

  @override
  void initState() {
    super.initState();
    _queue = _queueOf(widget.list);
    _engine.addListener(_syncFromEngine);
    _syncFromEngine();
    // 打开预览 = 让常驻引擎播这一条；已在播同一条则不打断进度。
    unawaited(_engine.playItem(widget.item));
    _cover();
    _loadHiWave();
  }

  /// _AudioStage 没有 key，影幕翻页时 State 被复用到下一条：
  /// 不在这里重取封面、不让引擎切条，左边封面就停在上一首（或占位），
  /// 播放也还停在旧条目——2026-12-28 用户报封面像死代码的根源之一。
  @override
  void didUpdateWidget(covariant _AudioStage old) {
    super.didUpdateWidget(old);
    if (old.item.id == widget.item.id) return;
    _queue = _queueOf(widget.list);
    _cover();
    _hiPeaks = null;
    _waveRefining = false;
    _loadHiWave();
    // didUpdate 在 build 期：切条与同步延到帧后，避免 setState during build。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_engine.playItem(widget.item));
      _syncFromEngine();
    });
  }

  void _syncFromEngine() {
    if (!mounted) return;
    final e = _engine;
    if (e.current?.id != widget.item.id) return;
    setState(() {
      _pos = e.pos;
      _dur = e.dur > 0 ? e.dur : (widget.item.duration ?? 0);
      _playing = e.playing;
      _boot = e.boot;
      _vol = e.volume;
      _rate = e.rate;
      _repeat = e.repeat;
    });
  }

  /// 打开影幕即解析高密波形：服务 isolate/ffmpeg 跑，应用主线程不等。
  /// 到达前先画索引包络；翻页后旧结果按路径丢弃，不串首。
  /// 热重载（小 r）不重跑 initState：已打开的影幕靠 reassemble 重新取
  /// 细波形，否则旧的粗包络/旧段数一直挂着，看起来像没落地。
  @override
  void reassemble() {
    super.reassemble();
    if (_hiPeaks == null || _hiPeaks!.length < 4096) _loadHiWave();
  }

  void _loadHiWave() {
    final path = widget.item.absPath;
    if (path == null || path.isEmpty) return;
    _hiFor = path;
    _waveRefining = true;
    unawaited(LocalService.waveProbe(path).then((probe) {
      if (!mounted || _hiFor != path) return;
      setState(() {
        _waveRefining = false;
        final peaks = probe.peaks;
        if (peaks != null && peaks.isNotEmpty) {
          _hiPeaks = peaks;
          // 探针成功恢复：清解码失败状态（2027-01-01）。
          widget.item.decodeError = null;
        } else if (probe.settled) {
          // 定论解析不出 + 索引无音频元数据 = 解码失败明示；
          // 有元数据时多半是 ffmpeg 缺席，不判文件死（同 ensureWave）。
          final a = widget.item.audio;
          if (a == null || (a.durationMs == null && a.sampleRate == null)) {
            widget.item.decodeError = const MediaryError(
              code: MediaryErrorCode.decodeFailed,
              message: '音频解码失败：探针解析不出这个文件',
            );
          }
        }
      });
    }).catchError((_) {
      if (mounted && _hiFor == path) {
        setState(() => _waveRefining = false);
      }
    }));
  }

  /// 专辑封面和播放链路互不依赖，分开取：封面要走服务端解一次 ID3/FLAC/MP4，
  /// 不能让它挡住「正在准备音频」。
  Future<void> _cover() async {
    try {
      await widget.thumbs.ensureCover(widget.item);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    // 关预览不停播：只摘镜像监听，引擎继续后台播放。
    _engine.removeListener(_syncFromEngine);
    super.dispose();
  }

  void _toggle() => _engine.toggle();

  void _seek(double seconds) => _engine.seek(seconds);

  void _setRate(double r) => _engine.setRate(r);

  /// 队列里的上一首 / 下一首。到头就绕回去（和「循环播放」同一个口径）。
  void _step(int delta) {
    // 切歌只走应用级队列+引擎，不再用本页列表自算一份队列。
    final q = PlayQueue.i;
    if (q.length < 2) return;
    if (!_engine.step(delta)) return;
    final next = PlayQueue.i.current;
    if (next != null) _openQueueItem(next);
  }

  void _openQueueItem(MediaItem e) {
    final idx = widget.list.indexWhere((x) => x.id == e.id);
    if (idx >= 0) widget.onIndex(idx);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      // 队列搬去应用级常驻（音频、视频共用一条），这一页只负责「当前播放」。
      // 卡片保持单栏居中、最宽 760：再宽，波形两侧的空白就比波形本身还多。
      final cardW = math.min(_cardMaxW, c.maxWidth);
      return SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Center(
          child: SizedBox(width: cardW, child: _nowPlayingCard()),
        ),
      );
    });
  }

  // ── 当前播放 ────────────────────────────────────────────────

  Widget _nowPlayingCard() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.panel),
        // 稿里这张卡是 #111113 底 + #212124 描边，落在 bg1 / bg3 两档上。
        border: Border.all(color: Pal.bg3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _titleRow(),
          // 解码失败明示（2027-01-01）：横幅直说，不装无波形正常。
          if (widget.item.decodeError != null) ...[
            const SizedBox(height: 14),
            Row(children: [
              Icon(Icons.error_outline, size: 14, color: Pal.danger),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${widget.item.decodeError!.message}（${widget.item.decodeError!.code.wire}）',
                  style: TextStyle(fontSize: 12, color: Pal.danger),
                ),
              ),
            ]),
          ],
          const SizedBox(height: 24),
          _waveBlock(),
          const SizedBox(height: 24),
          _controlRow(),
          if (_boot) ...[
            const SizedBox(height: 14),
            // 播放键此刻按不了，但「按不了」和「正在准备」不能长得一样。
            _LoadStage(item: widget.item, compact: true, phase: '准备音频'),
          ],
          if (_offline && widget.item.absPath != null) ...[
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: _externalButton(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _titleRow() {
    final item = widget.item;
    final tagTitle = item.audio?.title?.trim();
    final title = (tagTitle != null && tagTitle.isNotEmpty)
        ? tagTitle
        : baseOf(item.name);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _coverBox(item),
        const SizedBox(width: 24),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: title,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 24,
                    height: 36 / 24,
                    fontWeight: FontWeight.w500,
                    letterSpacing: -0.48,
                    color: Pal.text,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyle(fontSize: 12, height: 18 / 12, color: Pal.text2),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        _moreButton(),
      ],
    );
  }

  Widget _coverBox(MediaItem item) {
    return Container(
      width: 162,
      height: 150,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Pal.bg2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Pal.bg3),
      ),
      child: item.hasCover
          ? Image.memory(
              item.coverBytes!,
              fit: BoxFit.cover,
              cacheWidth: 400,
              gaplessPlayback: true,
            )
          // 没有封面的音频在预览里也只是「没有画面」：一档中性面 + 一个图像
          // 占位，不按文件名哈希出一紫一红的渐变。
          : Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.image_outlined, size: 20, color: Pal.text3),
                  const SizedBox(height: 6),
                  Text('封面',
                      style: TextStyle(
                          fontSize: 10, height: 15 / 10, color: Pal.text3)),
                ],
              ),
            ),
    );
  }

  /// 三点菜单围绕播放队列（2026-12-28 用户定）：下一首 / 加入队列 /
  /// 加入已有队列 / 推荐加入 / 查看队列。文件类动作不在这里。
  Widget _moreButton() {
    PlayQueueStore.i.load();
    final named = PlayQueueStore.i.queues;
    Widget item(IconData icon, String label, VoidCallback onTap,
            {String? hint}) =>
        appMenuItem(
            icon: icon, label: label, hint: hint, width: 228, onPressed: onTap);
    return MenuAnchor(
      style: _menuStyle(),
      menuChildren: [
        item(Icons.skip_next_rounded, '下一首播放', () {
          final ok = PlayQueue.i.insertNext(widget.item);
          widget.lib.toast(ok ? '已排到下一首' : '已经是当前播放');
        }),
        item(Icons.playlist_add_rounded, '加入播放队列', () {
          final ok = PlayQueue.i.add(widget.item);
          widget.lib.toast(ok ? '已加入播放队列' : '已在播放队列里');
        }),
        SubmenuButton(
          style: menuItemStyle().copyWith(
            padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 10, vertical: 5)),
            minimumSize: const WidgetStatePropertyAll(Size(228, 38)),
            textStyle: WidgetStatePropertyAll(
                TextStyle(fontSize: 13, color: Pal.text2)),
          ),
          leadingIcon: Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: Pal.bg2,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Icon(Icons.queue_music_rounded, size: 15, color: Pal.text3),
          ),
          menuChildren: [
            for (final q in named)
              item(Icons.music_note_rounded, q.name, () {
                final added = PlayQueueStore.i.addItems(q.id, [widget.item]);
                widget.lib
                    .toast(added > 0 ? '已加入「${q.name}」' : '已在「${q.name}」里');
              }),
            item(Icons.add_rounded, '新建队列并加入', _createNamedWithItem),
          ],
          child: Text('加入已有队列',
              style: TextStyle(fontSize: 13, color: Pal.text2)),
        ),
        item(Icons.auto_awesome_outlined, '推荐相关加入队列', _recommendDialog),
        appMenuDivider(),
        item(Icons.queue_music_rounded, '查看队列', _queueDialog,
            hint: '${PlayQueue.i.length} 项'),
      ],
      builder: (context, controller, child) => HoverBuilder(
        builder: (context, hover) => Tooltip(
          message: '更多播放选项',
          child: GestureDetector(
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hover ? Pal.bg3 : Pal.bg2,
                borderRadius: BorderRadius.circular(Radii.control),
                border: Border.all(color: Pal.bg3),
              ),
              child: Icon(Icons.more_horiz, size: 16, color: Pal.text2),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _createNamedWithItem() async {
    final ctrl =
        TextEditingController(text: '队列 ${PlayQueueStore.i.queues.length + 1}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: Text('新建播放队列', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: TextStyle(fontSize: 13, color: Pal.text),
          decoration: const InputDecoration(labelText: '队列名'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('创建')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final r = PlayQueueStore.i.create(ctrl.text, [widget.item]);
    widget.lib.toast('已创建队列「${r.queue.name}」并加入当前曲目');
  }

  /// 推荐相关：以当前曲目为种子，每组说明来源与参照，一键加入当前队列。
  Future<void> _recommendDialog() async {
    final lib = widget.lib;
    final recs = recommendForQueue(
      seed: [widget.item],
      library: lib.items,
      viewCounts: lib.viewCounts,
      favorites: lib.favorites,
    );
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title:
            Text('推荐相关加入队列', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (recs.isEmpty)
                  Text('暂无相关推荐（同专辑/同艺人/同目录都没有其它可播文件）。',
                      style: Tx.faint.copyWith(fontSize: 11)),
                for (final rec in recs)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${rec.title} · ${rec.items.length} 项',
                                style: Tx.body2.copyWith(fontSize: 11)),
                            Text(rec.reason,
                                style: Tx.faint.copyWith(fontSize: 10)),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          var added = 0;
                          for (final e in rec.items) {
                            if (PlayQueue.i.add(e)) added++;
                          }
                          lib.toast('已加入 $added 项到播放队列');
                        },
                        child: const Text('一键加入'),
                      ),
                    ]),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }

  /// 查看当前队列：点一行切到那条（影幕翻页通道），当前条目标记。
  Future<void> _queueDialog() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AnimatedBuilder(
        animation: PlayQueue.i,
        builder: (context, _) {
          final q = PlayQueue.i;
          return AlertDialog(
            backgroundColor: Pal.bg2,
            title: Text('播放队列 · ${q.length} 项',
                style: TextStyle(fontSize: 15, color: Pal.text)),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (q.isEmpty)
                      Text('队列是空的。', style: Tx.faint.copyWith(fontSize: 11)),
                    for (var i = 0; i < q.length; i++)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          i == q.index
                              ? Icons.graphic_eq_rounded
                              : Icons.music_note_rounded,
                          size: 14,
                          color: i == q.index ? Pal.accent : Pal.text3,
                        ),
                        title: Text(q.items[i].name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Tx.body2.copyWith(
                                color: i == q.index ? Pal.accent : Pal.text)),
                        onTap: () {
                          q.jumpTo(i);
                          Navigator.pop(context);
                          _openQueueItem(q.items[i]);
                          unawaited(_engine.playItem(q.items[i]));
                        },
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭')),
            ],
          );
        },
      ),
    );
  }

  Widget _waveBlock() {
    final item = widget.item;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 188,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            color: Pal.bg,
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: Pal.bg3),
          ),
          child: (_boot &&
                  _hiPeaks == null &&
                  item.peaks == null &&
                  item.audio?.bars == null)
              // 连粗波形都没有才占位；有粗波形先画它，细的到了再换。
              ? _PulseBox(width: double.infinity, height: 164, item: item)
              : _Waveform(
                  peaks: _hiPeaks ?? item.peaks ?? item.audio?.bars,
                  enabled: !_offline,
                  auditionFrom: (_dur > 0 && item.hasAudition)
                      ? (item.auditionStart! / _dur).clamp(0.0, 1.0)
                      : null,
                  auditionTo: (_dur > 0 && item.hasAudition)
                      ? (item.auditionEnd! / _dur).clamp(0.0, 1.0)
                      : null,
                  progress: _dur > 0 ? (_pos / _dur).clamp(0.0, 1.0) : 0.0,
                  onSeek: (f) => _seek(f * _dur),
                ),
        ),
        if (_waveRefining && _hiPeaks == null) ...[
          const SizedBox(height: 8),
          Text('正在生成更细的波形…', style: TextStyle(fontSize: 11, color: Pal.text3)),
        ],
        const SizedBox(height: 12),
        _timeRuler(),
      ],
    );
  }

  /// 时间刻度：等分五档，最后一格是真实总时长（稿里 00:00 / 01:00 / … / 04:18）。
  Widget _timeRuler() {
    final total = _dur > 0 ? _dur : (widget.item.duration ?? 0);
    final tick = TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text3);
    return SizedBox(
      height: 18,
      child: Row(
        children: [
          for (var i = 0; i <= 4; i++) ...[
            if (i > 0) const Spacer(),
            Text(total > 0 ? fmtDur(total * i / 4) : '--:--', style: tick),
          ],
          if (widget.item.hasAudition && !_boot) ...[
            const Spacer(),
            const SizedBox(width: 12),
            GestureDetector(
              onTap: _offline ? null : _jumpToAudition,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.graphic_eq, size: 11, color: Pal.accent),
                  const SizedBox(width: 4),
                  Text(
                    '试听片段 ${fmtDur(widget.item.auditionStart!)}',
                    style: TextStyle(
                      fontSize: 10,
                      height: 15 / 10,
                      fontWeight: FontWeight.w600,
                      color: Pal.accent,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _jumpToAudition() {
    final from = widget.item.auditionStart;
    if (from == null) return;
    _seek(from);
    if (!_engine.playing) _toggle();
  }

  Widget _controlRow() {
    return Row(
      children: [
        // 左：当前时间 / 总时长 / 倍速。弹性宽，窄窗不溢出。
        Expanded(
          child: Row(
            children: [
              Text(
                _boot ? '--:--' : fmtDur(_pos),
                style: TextStyle(
                  fontSize: 13,
                  height: 20 / 13,
                  fontWeight: FontWeight.w500,
                  color: Pal.text,
                ),
              ),
              const SizedBox(width: 5),
              Text('/',
                  style: TextStyle(
                      fontSize: 12, height: 18 / 12, color: Pal.text3)),
              const SizedBox(width: 5),
              Text(
                _boot ? '--:--' : fmtDur(_dur),
                style:
                    TextStyle(fontSize: 12, height: 18 / 12, color: Pal.text2),
              ),
              const SizedBox(width: 8),
              _speedButton(),
            ],
          ),
        ),
        // 中：上一首 / 播放 / 下一首。
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _skipButton(Icons.skip_previous_rounded, '上一首', () => _step(-1)),
            const SizedBox(width: 12),
            _playButton(),
            const SizedBox(width: 12),
            _skipButton(Icons.skip_next_rounded, '下一首', () => _step(1)),
          ],
        ),
        // 右：循环 + 音量。弹性宽，窄窗不溢出。
        Expanded(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (!_offline) ...[
                _VBtn(
                  label: '均衡器',
                  strong: _engine.eq.any((gain) => gain.abs() >= 0.01),
                  onTap: _showEqualizer,
                ),
                const SizedBox(width: 8),
              ],
              _squareIconButton(
                icon: Icons.repeat_rounded,
                tooltip: _repeat ? '循环播放已开启' : '循环播放',
                active: _repeat,
                onTap: () => _engine.setRepeat(!_repeat),
              ),
              const SizedBox(width: 8),
              Icon(Icons.volume_up_rounded, size: 15, color: Pal.text3),
              const SizedBox(width: 6),
              SizedBox(
                width: 72,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 2,
                    activeTrackColor: Pal.text3,
                    inactiveTrackColor: Pal.bg3,
                    thumbColor: Pal.text2,
                    overlayShape: SliderComponentShape.noOverlay,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 4),
                  ),
                  child: Slider(
                    value: _vol,
                    onChanged: _offline ? null : (v) => _engine.setVolume(v),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _playButton() {
    final on = !_offline;
    return Tooltip(
      message: _playing ? '暂停' : '播放',
      child: GestureDetector(
        onTap: on ? _toggle : null,
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            // 稿里这颗是浅色实心圆 + 深色图标：一屏里只有它是「亮」的。
            color: on ? Pal.text : Pal.veilFirm,
            shape: BoxShape.circle,
          ),
          child: Icon(
            _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 22,
            color: on ? Pal.onAccent : Pal.text3,
          ),
        ),
      ),
    );
  }

  Widget _skipButton(IconData icon, String tooltip, VoidCallback onTap) {
    final enabled = _queue.length > 1;
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          onTap: enabled ? onTap : null,
          child: Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Pal.bg2,
              borderRadius: BorderRadius.circular(Radii.control),
              border: Border.all(color: Pal.bg3),
            ),
            child: Icon(icon, size: 18, color: enabled ? Pal.text : Pal.text4),
          ),
        ),
      ),
    );
  }

  Widget _squareIconButton({
    required IconData icon,
    required String tooltip,
    required bool active,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? Pal.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(Radii.control),
            ),
            child:
                Icon(icon, size: 16, color: active ? Pal.accent2 : Pal.text3),
          ),
        ),
      ),
    );
  }

  Widget _speedButton() {
    // 预设档保留一键到，自由调节走共用面板（2027-01-02 业主 backlog：
    // 音频调速与视频一并改进）。预设/范围/步进/文案口径见
    // core/playback_rate.dart；当前速率不在预设上时菜单无勾选，
    // 按钮文案如实显示实际值，不假装落在某一档。
    final label = formatPlaybackRate(_rate);
    return MenuAnchor(
      style: _menuStyle(),
      menuChildren: [
        for (final r in kPlaybackRatePresets)
          appMenuItem(
            icon: r == 1.0 ? Icons.play_arrow_rounded : Icons.speed,
            label: formatPlaybackRate(r),
            hint: r == 1.0 ? '正常' : null,
            checked: snapPlaybackRate(_rate) == r,
            width: 140,
            onPressed: () => _setRate(r),
          ),
        appMenuDivider(),
        appMenuItem(
          icon: Icons.tune_rounded,
          label: '自由调节…',
          hint: label,
          width: 140,
          onPressed: () => showPlaybackRateDialog(
            context,
            initial: _rate,
            onChanged: _setRate,
          ),
        ),
      ],
      builder: (context, controller, child) => HoverBuilder(
        builder: (context, hover) => Tooltip(
          message: '播放速率',
          child: GestureDetector(
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: hover ? Pal.bg3 : Pal.bg2,
                borderRadius: BorderRadius.circular(Radii.control),
                border: Border.all(color: Pal.bg3),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: Pal.text)),
                  const SizedBox(width: 6),
                  Icon(Icons.expand_more, size: 10, color: Pal.text2),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _externalButton() {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: () => openItemExternally(widget.item.displayPath),
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: hover ? Pal.veilFirm : Pal.veilStrong,
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: Pal.veilPress),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.open_in_new, size: 13, color: Pal.text2),
              const SizedBox(width: 6),
              Text('用系统播放器打开',
                  style: TextStyle(
                      fontSize: 12, height: 18 / 12, color: Pal.text2)),
            ],
          ),
        ),
      );
    });
  }

  /// 浮层菜单统一外观（与工具栏那套一致）。
  MenuStyle _menuStyle() => appMenuStyle();
}

class AudioEqualizerDialog extends StatefulWidget {
  const AudioEqualizerDialog({required this.initial, required this.onChanged});

  final List<double> initial;
  final ValueChanged<List<double>> onChanged;

  @override
  State<AudioEqualizerDialog> createState() => _AudioEqualizerDialogState();
}

class _AudioEqualizerDialogState extends State<AudioEqualizerDialog> {
  late List<double> _gains = List<double>.from(widget.initial);
  late String _preset = audioEqualizerPresetFor(_gains);
  Timer? _emitTimer;

  /// 拖动期间只更新面板本地状态，下发合并到 150ms 一次、只发最后一个值；
  /// 抬手（onChangeEnd / 关闭）立即冲刷。原先每次 onChanged 都同步触发
  /// 父页重建 + 落盘 + mpv 整条滤镜链重建，拖一秒上百次，主 isolate
  /// 被压死（docs/research/音频均衡器冻结诊断-20261227-1540.md §6）。
  void _apply(List<double> next, {String preset = '自定义', bool flush = false}) {
    setState(() {
      _gains = List<double>.from(next);
      _preset = preset;
    });
    _emitTimer?.cancel();
    if (flush) {
      widget.onChanged(List<double>.unmodifiable(_gains));
    } else {
      _emitTimer = Timer(const Duration(milliseconds: 150), () {
        if (mounted) widget.onChanged(List<double>.unmodifiable(_gains));
      });
    }
  }

  @override
  void dispose() {
    // 关弹窗时把还没下发的最后一个值冲出去，不丢用户最后那一下。
    if (_emitTimer?.isActive ?? false) {
      _emitTimer?.cancel();
      widget.onChanged(List<double>.unmodifiable(_gains));
    }
    super.dispose();
  }

  String _frequencyLabel(int frequency) =>
      frequency >= 1000 ? '${frequency ~/ 1000}k' : '$frequency';

  @override
  Widget build(BuildContext context) {
    final presets = <String>[
      ...audioEqualizerPresets.keys,
      if (_preset == '自定义') '自定义',
    ];
    return AlertDialog(
      backgroundColor: Pal.bg2,
      title: const Text('均衡器'),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text('预设', style: TextStyle(fontSize: 12, color: Pal.text2)),
                const SizedBox(width: 12),
                MenuAnchor(
                  style: appMenuStyle(),
                  menuChildren: [
                    for (final preset in presets)
                      appMenuItem(
                        icon: Icons.equalizer,
                        label: preset,
                        checked: preset == _preset,
                        width: 168,
                        onPressed: () {
                          final gains = audioEqualizerPresets[preset];
                          if (gains != null) {
                            _apply(gains, preset: preset, flush: true);
                          }
                        },
                      ),
                  ],
                  builder: (context, controller, _) => InkWell(
                    borderRadius: BorderRadius.circular(Radii.control),
                    hoverColor: Pal.veilHover,
                    onTap: () => controller.isOpen
                        ? controller.close()
                        : controller.open(),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: Pal.bg3,
                        borderRadius: BorderRadius.circular(Radii.control),
                        border: Border.all(color: Pal.line),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(_preset,
                            style: TextStyle(fontSize: 12, color: Pal.text)),
                        const SizedBox(width: 4),
                        Icon(Icons.expand_more_rounded,
                            size: 14, color: Pal.text3),
                      ]),
                    ),
                  ),
                ),
                const Spacer(),
                Text('±12 dB · 实时生效',
                    style: TextStyle(fontSize: 11, color: Pal.text3)),
              ],
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (var i = 0; i < audioEqualizerFrequencies.length; i++)
                  SizedBox(
                    width: 46,
                    child: Column(
                      children: [
                        Text(
                          _frequencyLabel(audioEqualizerFrequencies[i]),
                          style: TextStyle(fontSize: 10, color: Pal.text2),
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          width: 32,
                          height: 112,
                          child: RotatedBox(
                            quarterTurns: 3,
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 2,
                                activeTrackColor: Pal.accent,
                                inactiveTrackColor: Pal.veilStrong,
                                thumbColor: Pal.text,
                                overlayShape: SliderComponentShape.noOverlay,
                                thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 5),
                              ),
                              child: Slider(
                                value: _gains[i],
                                min: -12,
                                max: 12,
                                divisions: 48,
                                onChanged: (value) {
                                  final next = List<double>.from(_gains);
                                  next[i] = value;
                                  _apply(next);
                                },
                                onChangeEnd: (value) {
                                  final next = List<double>.from(_gains);
                                  next[i] = value;
                                  _apply(next, flush: true);
                                },
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _gains[i] == 0 ? '0' : _gains[i].toStringAsFixed(1),
                          style: TextStyle(
                              fontSize: 9,
                              color: Pal.text3,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ]),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              _apply(audioEqualizerPresets['原声']!, preset: '原声', flush: true),
          child: const Text('重置'),
        ),
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭')),
      ],
    );
  }
}

/* ---------------- html ---------------- */

/// HTML 只显示源码（2026-12-28 业主定）：不内嵌浏览器，桌面端运行不了，
/// 「呈现/源码/运行」三个子 Tab 删掉——顶部页签本来就叫呈现，这里只给源码。
/// 桌面端走原生等宽视图（同文本/代码），Web 端走平台视图排源码。
class _HtmlStage extends StatefulWidget {
  const _HtmlStage({required this.item});
  final MediaItem item;
  @override
  State<_HtmlStage> createState() => _HtmlStageState();
}

class _HtmlStageState extends State<_HtmlStage> {
  String? _viewType;
  String? _source;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _loadText();
  }

  Future<void> _loadText() async {
    try {
      final text = await _itemText(widget.item);
      _source = text;
      if (!supportsEmbeddedViews) {
        if (mounted) setState(() {});
        return;
      }
      _viewType = hostHtmlDocument(
          docShell(codeBody(text, lineNumbers: true), codeStyle: true));
      if (mounted) setState(() {});
    } catch (_) {
      // 读失败必须落到一个说法上。早先这里 swallow 掉，界面就停在空转里。
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(30, 0, 30, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(Radii.card),
            child: _failed
                ? const _ErrorStage(message: '网页源码没读出来')
                : _source == null
                    ? _LoadStage(
                        item: widget.item, phase: '读取网页源码', lines: true)
                    : supportsEmbeddedViews
                        ? (_viewType == null
                            ? _NativePlainView(text: _source!)
                            : _PlatformStage(viewType: _viewType!))
                        : _NativePlainView(text: _source!),
          ),
        ),
      ),
    );
  }
}

/* ---------------- text / markdown / code ---------------- */
class _DocStage extends StatefulWidget {
  const _DocStage({required this.item, this.source = false});
  final MediaItem item;

  /// 顶层「源码」标签页为 true（仅 .md）；内部不再有渲染/源码切换。
  final bool source;
  @override
  State<_DocStage> createState() => _DocStageState();
}

class _DocStageState extends State<_DocStage> {
  String? _viewType;
  String? _text;
  bool _source = false;
  bool _failed = false;

  bool get _markdown =>
      widget.item.kind == MediaKind.markdown ||
      widget.item.ext == 'md' ||
      widget.item.ext == 'markdown';
  bool get _json => widget.item.kind == MediaKind.json;

  /// .md 源码由顶层标签决定；JSON 仍用内部结构化/源码切换。
  bool get _showSource => _markdown ? widget.source : _source;

  /// 此刻真实在做的事。文本类在桌面端没有平台视图，读文件的这几百毫秒里
  /// 以前画出来的是一个空的黑框——没有转圈、没有字，只有一片黑。
  String get _phase =>
      _json ? '读取并解析 JSON' : (_markdown ? '读取 Markdown' : '读取文本');

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final item = widget.item;
      final text = await _itemText(item);
      _text = text;
      await _rebuild();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _rebuild() async {
    // 桌面端走 Flutter 原生渲染，不需要注册平台视图。
    if (!supportsEmbeddedViews) {
      if (mounted) setState(() {});
      return;
    }
    final item = widget.item;
    final text = _text ?? '';
    String html;
    if (_markdown && !_showSource) {
      html = docShell(md.markdownToHtml(text,
          extensionSet: md.ExtensionSet.gitHubFlavored));
    } else if (_json && !_showSource) {
      html = docShell(jsonTreeBody(text), wide: true);
    } else {
      switch (item.kind) {
        case MediaKind.csv:
          html = docShell(csvBody(text), wide: true);
        case MediaKind.json:
          var pretty = text;
          try {
            pretty =
                const JsonEncoder.withIndent('  ').convert(jsonDecode(text));
          } catch (_) {}
          html = docShell(codeBody(pretty, lineNumbers: true), codeStyle: true);
        default:
          html = docShell(codeBody(text, lineNumbers: true), codeStyle: true);
      }
    }
    _viewType = hostHtmlDocument(html);
    if (mounted) setState(() {});
  }

  /// 桌面端源码 / 结构化视图：JSON 先美化缩进，其余原样保留。
  String get _prettyText {
    final text = _text ?? '';
    if (_json) {
      try {
        return const JsonEncoder.withIndent('  ').convert(jsonDecode(text));
      } catch (_) {
        return text;
      }
    }
    return text;
  }

  Widget _nativeBody() {
    final text = _text ?? '';
    if (_markdown && !_showSource) {
      return _NativeMarkdownView(text: text);
    }
    return _NativePlainView(text: _prettyText);
  }

  @override
  Widget build(BuildContext context) {
    final desktop = !supportsEmbeddedViews;
    if (!desktop && _viewType == null) {
      return _failed
          ? const _ErrorStage(message: '文本没读出来')
          : _LoadStage(item: widget.item, phase: _phase, lines: true);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(30, 0, 30, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1060),
          child: Column(
            children: [
              if (_json)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      _Tab(
                        label: '结构化',
                        active: !_source,
                        onTap: () {
                          if (_source) {
                            _source = false;
                            if (!desktop) {
                              _viewType = null;
                              _rebuild();
                            }
                            setState(() {});
                          }
                        },
                      ),
                      const SizedBox(width: 4),
                      _Tab(
                        label: '源码',
                        active: _source,
                        onTap: () {
                          if (!_source) {
                            _source = true;
                            if (!desktop) {
                              _viewType = null;
                              _rebuild();
                            }
                            setState(() {});
                          }
                        },
                      ),
                      const Spacer(),
                      Text(
                        '结构化视图只读展开，源码保留原始 JSON',
                        style: Tx.faint.copyWith(color: Pal.text4),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.card),
                  child: desktop
                      ? (_text == null
                          ? (_failed
                              ? const _ErrorStage(message: '文本没读出来')
                              : _LoadStage(
                                  item: widget.item,
                                  phase: _phase,
                                  lines: true))
                          : _nativeBody())
                      : _PlatformStage(viewType: _viewType!),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 文稿影幕的滚动容器：与其它区域同一套滑轨自适应（ScrollLineIndicator
/// 画竖向位置线、SlimScrollbar 接指针并画经典滑块，形态由 scrollBarForm
/// 判）。不用 ScrollMemory——那套按页面槽位记位置，影幕盖在文件视图上，
/// 会和底下页面的滚动位置串槽；这里控制器只活在本次打开期间。
class _DocScrollView extends StatefulWidget {
  const _DocScrollView({required this.builder, this.horizontal = false});

  final Widget Function(BuildContext context, ScrollController vertical,
      ScrollController horizontal) builder;

  /// 内容有横向滚动（纯文本长行）时，底部再挂一条横向滑轨。
  final bool horizontal;

  @override
  State<_DocScrollView> createState() => _DocScrollViewState();
}

class _DocScrollViewState extends State<_DocScrollView> {
  final _vertical = ScrollController();
  final _horizontal = ScrollController();
  final _hot = ValueNotifier<bool>(false);
  final _drag = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _vertical.dispose();
    _horizontal.dispose();
    _hot.dispose();
    _drag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 滚动条在视口外（2026-12-28 业主定）：竖/横滑轨各占独立轨道区
    // 与内容并排布局，不压文字、不占内容视口，右下角留轨道交叉空位。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: widget.builder(context, _vertical, _horizontal)),
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: SizedBox(
                  width: 24,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: IgnorePointer(
                          child: ScrollLineIndicator(
                            controller: _vertical,
                            hot: _hot,
                            drag: _drag,
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: SlimScrollbar(
                          controller: _vertical,
                          hot: _hot,
                          drag: _drag,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (widget.horizontal)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: SizedBox(
              height: 24,
              child: Row(
                children: [
                  Expanded(
                    child: SlimScrollbar(
                      controller: _horizontal,
                      axis: Axis.horizontal,
                    ),
                  ),
                  const SizedBox(width: 26),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 桌面端纯文本 / 代码 / JSON / CSV 原生视图：可选中、带行号槽、等宽字体。
class _NativePlainView extends StatelessWidget {
  const _NativePlainView({required this.text});
  final String text;

  static TextStyle get _mono => TextStyle(
        fontFamily: 'Consolas',
        fontFamilyFallback: const ['Menlo', 'DejaVu Sans Mono', 'monospace'],
        fontSize: 12,
        height: 1.75,
        color: Pal.text,
      );
  static TextStyle get _gutter => TextStyle(
        fontFamily: 'Consolas',
        fontFamilyFallback: const ['Menlo', 'DejaVu Sans Mono', 'monospace'],
        fontSize: 12,
        height: 1.75,
        color: Pal.text4,
      );

  @override
  Widget build(BuildContext context) {
    final lines = text.replaceAll('\r', '').split('\n');
    return ColoredBox(
      color: Pal.bg,
      child: SelectionArea(
        child: _DocScrollView(
          horizontal: true,
          builder: (context, vertical, horizontal) => SingleChildScrollView(
            controller: vertical,
            padding: const EdgeInsets.fromLTRB(0, 16, 24, 80),
            child: SingleChildScrollView(
              controller: horizontal,
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 52,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (var i = 1; i <= lines.length; i++)
                          Text('$i', style: _gutter),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final line in lines)
                        Text(line.isEmpty ? ' ' : line, style: _mono),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 桌面端轻量原生 Markdown 渲染：走 `package:markdown` 的 AST，覆盖标题、段落、
/// 围栏代码块、有序 / 无序列表、引用块、水平线、表格与行内粗斜体 / 行内代码 /
/// 链接。解析不出来就退回等宽纯文本视图，不留空白。
class _NativeMarkdownView extends StatelessWidget {
  const _NativeMarkdownView({required this.text});
  final String text;

  static TextStyle get _base => TextStyle(
        fontFamily: 'NotoSansSC',
        fontSize: 13,
        height: 1.85,
        color: Pal.text,
      );
  static TextStyle get _mono => TextStyle(
        color: Pal.text2,
        fontFamily: 'Consolas',
        fontFamilyFallback: ['Menlo', 'DejaVu Sans Mono', 'monospace'],
        fontSize: 12,
        height: 1.75,
      );
  static TextStyle get _inlineCode => TextStyle(
        fontFamily: 'Consolas',
        fontFamilyFallback: ['Menlo', 'DejaVu Sans Mono', 'monospace'],
        fontSize: 12,
        backgroundColor: Pal.veilStrong,
      );

  @override
  Widget build(BuildContext context) {
    List<md.Node> nodes;
    try {
      final doc = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
      nodes = doc.parse(text);
    } catch (_) {
      return _NativePlainView(text: text);
    }
    final blocks = <Widget>[];
    for (final node in nodes) {
      final w = _block(node, 0);
      if (w != null) blocks.add(w);
    }
    if (blocks.isEmpty) return _NativePlainView(text: text);
    return ColoredBox(
      color: Pal.bg,
      child: SelectionArea(
        child: _DocScrollView(
          builder: (context, vertical, horizontal) => SingleChildScrollView(
            controller: vertical,
            padding: const EdgeInsets.fromLTRB(30, 24, 30, 80),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: blocks),
          ),
        ),
      ),
    );
  }

  Widget? _block(md.Node node, int depth) {
    if (node is! md.Element) return null;
    switch (node.tag) {
      case 'h1':
        return _heading(node, 24, FontWeight.w700, top: 18, bottom: 8);
      case 'h2':
        return _heading(node, 18, FontWeight.w600,
            top: 16, bottom: 6, border: true);
      case 'h3':
        return _heading(node, 15, FontWeight.w600, top: 12, bottom: 6);
      case 'h4':
        return _heading(node, 13.5, FontWeight.w600, top: 10, bottom: 4);
      case 'p':
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text.rich(TextSpan(children: _inline(node.children))),
        );
      case 'pre':
        return _codeBlock(node);
      case 'ul':
        return _list(node, ordered: false);
      case 'ol':
        return _list(node, ordered: true);
      case 'blockquote':
        return Padding(
          padding: const EdgeInsets.only(left: 16, top: 4, bottom: 4),
          child: Container(
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: Pal.lineStrong, width: 2)),
            ),
            padding: const EdgeInsets.only(left: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: _children(node.children),
            ),
          ),
        );
      case 'hr':
        return Padding(
          padding: EdgeInsets.symmetric(vertical: 14),
          child: Divider(color: Pal.veilStrong, height: 1),
        );
      case 'table':
        return _table(node);
      default:
        final plain = node.textContent;
        if (plain.trim().isEmpty) return null;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(plain, style: _base),
        );
    }
  }

  List<Widget> _children(List<md.Node>? children) {
    final out = <Widget>[];
    if (children == null) return out;
    for (final node in children) {
      final w = _block(node, 0);
      if (w != null) out.add(w);
    }
    return out;
  }

  Widget _heading(md.Element node, double size, FontWeight weight,
      {double top = 12, double bottom = 6, bool border = false}) {
    return Padding(
      padding: EdgeInsets.only(top: top, bottom: bottom),
      child: Container(
        decoration: border
            ? BoxDecoration(
                border: Border(bottom: BorderSide(color: Pal.veilStrong)))
            : null,
        padding: border ? const EdgeInsets.only(bottom: 6) : null,
        child: Text.rich(
          TextSpan(
            style: TextStyle(
                fontSize: size,
                fontWeight: weight,
                color: Pal.text,
                height: 1.35),
            children: _inline(node.children),
          ),
        ),
      ),
    );
  }

  Widget _codeBlock(md.Element node) {
    final code = node.textContent;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Container(
        decoration: BoxDecoration(
          color: Pal.bg2,
          border: Border.all(color: Pal.line),
          borderRadius: BorderRadius.circular(9),
        ),
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(code, style: _mono),
        ),
      ),
    );
  }

  Widget _list(md.Element node, {required bool ordered}) {
    final items = <Widget>[];
    var index = 1;
    for (final child in node.children ?? const []) {
      if (child is! md.Element || child.tag != 'li') continue;
      final marker = ordered ? '${index++}.' : '•';
      final inner = _children(child.children);
      items.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 22, child: Text(marker, style: _base)),
              Expanded(
                child: inner.isEmpty
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: inner),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(children: items),
    );
  }

  Widget _table(md.Element node) {
    final head = _firstChild(node, 'thead');
    final body = _firstChild(node, 'tbody');
    final rows = <List<String>>[
      ..._tableRows(head),
      ..._tableRows(body),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    final colCount = rows.map((r) => r.length).reduce(math.max);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var r = 0; r < rows.length; r++)
            Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: Pal.line)),
              ),
              padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var c = 0; c < colCount; c++)
                    Expanded(
                      child: Text(
                        c < rows[r].length ? rows[r][c] : '',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: r == 0 ? Pal.accent2 : Pal.text,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  md.Element? _firstChild(md.Element node, String tag) {
    for (final c in node.children ?? const []) {
      if (c is md.Element && c.tag == tag) return c;
    }
    return null;
  }

  List<List<String>> _tableRows(md.Element? section) {
    if (section == null) return const [];
    final out = <List<String>>[];
    for (final tr in section.children ?? const []) {
      if (tr is! md.Element || tr.tag != 'tr') continue;
      out.add([
        for (final cell in tr.children ?? const [])
          if (cell is md.Element) cell.textContent,
      ]);
    }
    return out;
  }

  List<InlineSpan> _inline(List<md.Node>? children) {
    final out = <InlineSpan>[];
    if (children == null) return out;
    for (final node in children) {
      if (node is md.Text) {
        out.add(TextSpan(text: node.text, style: _base));
      } else if (node is md.Element) {
        switch (node.tag) {
          case 'strong':
            out.add(TextSpan(
              style: const TextStyle(fontWeight: FontWeight.w700),
              children: _inline(node.children),
            ));
          case 'em':
            out.add(TextSpan(
              style: const TextStyle(fontStyle: FontStyle.italic),
              children: _inline(node.children),
            ));
          case 'code':
            out.add(TextSpan(
                style: _inlineCode,
                children: [TextSpan(text: node.textContent)]));
          case 'a':
            out.add(TextSpan(
              style: TextStyle(color: Pal.text2),
              children: _inline(node.children),
            ));
          case 'br':
            out.add(const TextSpan(text: '\n'));
          default:
            out.addAll(_inline(node.children));
        }
      }
    }
    return out;
  }
}

/// Renders a JSON document as an indented, syntax-tinted tree.
String jsonTreeBody(String text) {
  String pretty;
  try {
    pretty = const JsonEncoder.withIndent('  ').convert(jsonDecode(text));
  } catch (_) {
    return codeBody(text, lineNumbers: true);
  }
  final lines = pretty.split('\n');
  final buffer = StringBuffer();
  buffer.writeln('<div class="json-wrap">');
  for (final line in lines) {
    final trimmed = line.trimLeft();
    final indent = line.length - trimmed.length;
    String color = _css(Pal.text2);
    if (trimmed.startsWith('"') && trimmed.contains('":'))
      color = _css(Pal.info);
    else if (RegExp(r'^(true|false|null|,?)').hasMatch(trimmed))
      color = _css(Pal.text);
    else if (RegExp(r'^[-0-9]').hasMatch(trimmed)) color = _css(Pal.warn);
    buffer.writeln(
        '<div class="jline" style="padding-left:${indent * 9}px;color:$color">${_esc(trimmed)}</div>');
  }
  buffer.writeln('</div>');
  return buffer.toString();
}

/* ---------------- unsupported ---------------- */
/* ---------------- pptx 放映 ---------------- */

/// pptx/ppsx 放映（2026-12-28 业主定）：解析 OOXML 幻灯片逐页呈现，
/// 不是把文件丢给系统 PowerPoint。操作口径与图片查看一致：左键拖动
/// 平移、滚轮以光标为锚缩放（[ViewerSurface]），单击下一页、底部栏
/// 上一页/下一页/页码。母版继承/动画/图表不还原，解析不出给降级卡。
class _DeckStage extends StatefulWidget {
  const _DeckStage({required this.item});
  final MediaItem item;
  @override
  State<_DeckStage> createState() => _DeckStageState();
}

class _DeckStageState extends State<_DeckStage> {
  PptxDeck? _deck;
  String? _fail;
  int _page = 0;
  Offset? _downAt;

  @override
  void initState() {
    super.initState();
    PreviewOverlay.onPageKey = _onPageKey;
    _load();
  }

  bool _onPageKey(LogicalKeyboardKey key) {
    final deck = _deck;
    if (deck == null) return false;
    switch (key) {
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.pageDown:
      case LogicalKeyboardKey.space:
        _go(_page + 1);
        return true;
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.pageUp:
        _go(_page - 1);
        return true;
      case LogicalKeyboardKey.home:
        _go(0);
        return true;
      case LogicalKeyboardKey.end:
        _go(deck.slides.length - 1);
        return true;
      default:
        return false;
    }
  }

  @override
  void dispose() {
    if (PreviewOverlay.onPageKey == _onPageKey) {
      PreviewOverlay.onPageKey = null;
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _DeckStage old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      _deck = null;
      _fail = null;
      _page = 0;
      _load();
    }
  }

  Future<void> _load() async {
    final item = widget.item;
    try {
      if (item.size > 96 * 1024 * 1024) {
        throw StateError('文件过大（超过 96 MB），不在影幕里解析');
      }
      final bytes = await _itemBytes(item);
      Future<Uint8List?> read(String name) async {
        final entry = zipFind(bytes, [name]);
        if (entry == null) return null;
        if (entry.isStored) return entry.data;
        if (entry.isDeflated) return inflateRaw(entry.data);
        return null;
      }

      final deck = await parsePptxDeck(read);
      if (!mounted || item.id != widget.item.id) return;
      setState(() {
        _deck = deck;
        if (deck == null) _fail = '这份文件里没有可放映的幻灯片';
      });
    } catch (e) {
      if (!mounted || item.id != widget.item.id) return;
      setState(() => _fail = e is StateError ? e.message : '$e');
    }
  }

  void _go(int page) {
    final deck = _deck;
    if (deck == null) return;
    final next = page.clamp(0, deck.slides.length - 1);
    if (next != _page) setState(() => _page = next);
  }

  @override
  Widget build(BuildContext context) {
    final fail = _fail;
    if (fail != null) {
      return _DegradeStage(
        icon: Icons.slideshow,
        title: '文档呈现不了',
        note: '$fail。可以用系统程序打开。',
        actionLabel: '用系统程序打开',
        onAction: widget.item.absPath != null
            ? () => openItemExternally(widget.item.absPath)
            : null,
      );
    }
    final deck = _deck;
    if (deck == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: _LoadStage(item: widget.item, phase: '解析演示稿'),
      );
    }
    // EMU → 96dpi 逻辑像素：13.33in 宽的稿就是 1280，字号 pt×4/3。
    const emuPx = 9525.0;
    final slideW = deck.widthEmu / emuPx;
    final slideH = deck.heightEmu / emuPx;
    final slide = deck.slides[_page];
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final k = event.logicalKey;
        if (k == LogicalKeyboardKey.arrowRight ||
            k == LogicalKeyboardKey.arrowDown ||
            k == LogicalKeyboardKey.pageDown ||
            k == LogicalKeyboardKey.space) {
          _go(_page + 1);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.arrowLeft ||
            k == LogicalKeyboardKey.arrowUp ||
            k == LogicalKeyboardKey.pageUp) {
          _go(_page - 1);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.home) {
          _go(0);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.end) {
          _go(deck.slides.length - 1);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(
        children: [
          Expanded(
            child: Listener(
              // 单击（按下抬起几乎同位）下一页；拖动是平移，不翻页。
              onPointerDown: (e) => _downAt = e.position,
              onPointerUp: (e) {
                final down = _downAt;
                _downAt = null;
                if (down != null && (e.position - down).distance < 5) {
                  _go(_page + 1);
                }
              },
              child: ViewerSurface(
                key: ValueKey('deck-${widget.item.id}'),
                contentSize: Size(slideW, slideH),
                content: _slideCanvas(slide, slideW, slideH, emuPx),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(32, 6, 26, 10),
            child: Row(
              children: [
                Text('${_page + 1} / ${deck.slides.length}',
                    style: TextStyle(
                        fontSize: 11, color: Pal.text2, letterSpacing: 0.4)),
                const SizedBox(width: 10),
                Text('单击/方向键下一页 · 拖动平移 · 滚轮缩放',
                    style: TextStyle(fontSize: 10, color: Pal.text4)),
                const Spacer(),
                _deckBtn(Icons.chevron_left, '上一页',
                    _page > 0 ? () => _go(_page - 1) : null),
                const SizedBox(width: 2),
                _deckBtn(
                    Icons.chevron_right,
                    '下一页',
                    _page < deck.slides.length - 1
                        ? () => _go(_page + 1)
                        : null),
                if (widget.item.absPath != null) ...[
                  const SizedBox(width: 10),
                  TextButton(
                    onPressed: () => openItemExternally(widget.item.absPath!),
                    child:
                        const Text('用系统程序打开', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _deckBtn(IconData icon, String tip, VoidCallback? onTap) {
    return Tooltip(
      message: tip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.control),
        child: SizedBox(
          width: 26,
          height: 26,
          child: Icon(icon,
              size: 16, color: onTap == null ? Pal.text4 : Pal.text2),
        ),
      ),
    );
  }

  Widget _slideCanvas(
      DeckSlide slide, double slideW, double slideH, double emuPx) {
    final bg =
        slide.backgroundArgb == null ? Pal.paper : Color(slide.backgroundArgb!);
    final darkBg = bg.computeLuminance() < 0.35;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        boxShadow: [
          BoxShadow(color: Pal.shadow, blurRadius: 14, offset: Offset(0, 4))
        ],
      ),
      child: SizedBox(
        width: slideW,
        height: slideH,
        child: ClipRect(
          child: Stack(
            children: [
              for (final s in slide.shapes)
                Positioned(
                  left: s.x / emuPx,
                  top: s.y / emuPx,
                  width: s.cx / emuPx,
                  height: s.cy / emuPx,
                  child: _shapeWidget(s, emuPx, darkBg),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _shapeWidget(DeckShape s, double emuPx, bool darkBg) {
    Widget child;
    if (s.isImage) {
      // srcRect 裁切：把整图放大到裁切窗的倒数再偏移，ClipRect 收口。
      final img =
          Image.memory(s.imageBytes!, fit: BoxFit.fill, gaplessPlayback: true);
      final visW = 1 - s.cropL - s.cropR;
      final visH = 1 - s.cropT - s.cropB;
      child = (visW <= 0.01 ||
              visH <= 0.01 ||
              (s.cropL == 0 && s.cropT == 0 && s.cropR == 0 && s.cropB == 0))
          ? img
          : ClipRect(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                maxWidth: double.infinity,
                maxHeight: double.infinity,
                child: Transform.translate(
                  offset: Offset(-s.cropL / visW * (s.cx / emuPx),
                      -s.cropT / visH * (s.cy / emuPx)),
                  child: SizedBox(
                    width: s.cx / emuPx / visW,
                    height: s.cy / emuPx / visH,
                    child: img,
                  ),
                ),
              ),
            );
    } else if (s.isTable) {
      child = _tableWidget(s, emuPx, darkBg);
    } else {
      final align = switch (s.anchor) {
        'ctr' => MainAxisAlignment.center,
        'b' => MainAxisAlignment.end,
        _ => MainAxisAlignment.start,
      };
      child = DecoratedBox(
        decoration: BoxDecoration(
          color: s.fillArgb == null ? Colors.transparent : Color(s.fillArgb!),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(s.insetL / emuPx, s.insetT / emuPx,
              s.insetR / emuPx, s.insetB / emuPx),
          child: Column(
            mainAxisAlignment: align,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final p in s.paragraphs) _paraWidget(p, emuPx, darkBg),
            ],
          ),
        ),
      );
    }
    if (s.flipH || s.flipV) {
      child = Transform(
        alignment: Alignment.center,
        transform: Matrix4.diagonal3Values(
            s.flipH ? -1.0 : 1.0, s.flipV ? -1.0 : 1.0, 1.0),
        child: child,
      );
    }
    if (s.rotationDeg != 0) {
      child =
          Transform.rotate(angle: s.rotationDeg * math.pi / 180, child: child);
    }
    return child;
  }

  Widget _paraWidget(DeckParagraph p, double emuPx, bool darkBg) {
    final runs = <TextSpan>[
      if (p.bullet != null)
        TextSpan(
          text: '${p.bullet} ',
          style: TextStyle(
            fontSize: (p.runs.firstOrNull?.sizePt ?? 18) * 4 / 3,
            height: p.lineSpacing,
            color: darkBg ? Pal.inkMax : Pal.paperInk,
          ),
        ),
      for (final r in p.runs)
        TextSpan(
          text: r.text,
          style: TextStyle(
            fontSize: r.sizePt * 4 / 3,
            height: p.lineSpacing,
            fontWeight: r.bold ? FontWeight.w700 : FontWeight.w400,
            fontStyle: r.italic ? FontStyle.italic : FontStyle.normal,
            decoration:
                r.underline ? TextDecoration.underline : TextDecoration.none,
            fontFamily: r.fontFamily,
            color: r.colorArgb == null
                ? (darkBg ? Pal.inkMax : Pal.paperInk)
                : Color(r.colorArgb!),
          ),
        ),
    ];
    return Padding(
      padding: EdgeInsets.only(
        left: p.indentEmu / emuPx,
        top: p.spaceBeforePt * 4 / 3,
        bottom: p.spaceAfterPt * 4 / 3,
      ),
      child: Text.rich(
        TextSpan(children: runs),
        textAlign: switch (p.align) {
          'ctr' => TextAlign.center,
          'r' => TextAlign.right,
          'just' => TextAlign.justify,
          _ => TextAlign.left,
        },
      ),
    );
  }

  Widget _tableWidget(DeckShape s, double emuPx, bool darkBg) {
    final rows = s.tableRows!;
    final totalCol = s.colWidthsEmu.fold<double>(0, (a, b) => a + b);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in rows)
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < row.length; i++)
                  Expanded(
                    flex: totalCol > 0 && i < s.colWidthsEmu.length
                        ? (s.colWidthsEmu[i] / totalCol * 1000)
                                .round()
                                .clamp(1, 1000) *
                            row[i].span
                        : row[i].span,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: row[i].fillArgb == null
                            ? Colors.transparent
                            : Color(row[i].fillArgb!),
                        border: Border.all(
                            color: darkBg ? Pal.veilPress : Pal.line,
                            width: 0.5),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 3),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final p in row[i].paragraphs)
                              _paraWidget(p, emuPx, darkBg),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 演示稿查看：借 LibreOffice 转 PDF 后复用 PDF 影幕，页面本身
/// 就是完整呈现，翻页/缩放/页码全走 PDF 影幕统一控件。
/// pptx/ppsx 没装 LibreOffice 或转换失败时回自研渲染兜底
/// （[_DeckStage]）；旧格式没得兜底，给明确降级卡不转圈。
class _ConvertedDeckStage extends StatefulWidget {
  const _ConvertedDeckStage(
      {required this.item,
      this.selfRenderFallback = false,
      this.prewarmNext,
      this.slideshow = true});
  final MediaItem item;
  final bool slideshow;
  final bool selfRenderFallback;
  final MediaItem? prewarmNext;
  @override
  State<_ConvertedDeckStage> createState() => _ConvertedDeckStageState();
}

class _ConvertedDeckStageState extends State<_ConvertedDeckStage> {
  String? _pdfPath;
  String? _error;
  bool _useSelfRender = false;
  String _phase = '借 LibreOffice 转换演示稿';
  OfficeConvertCancel? _cancel;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _ConvertedDeckStage old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      _cancel?.cancel();
      _pdfPath = null;
      _error = null;
      _useSelfRender = false;
      _load();
    }
  }

  @override
  void dispose() {
    // 离开影幕就别让转换占着串行队列堵后面的文件。
    _cancel?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final item = widget.item;
    final path = item.absPath;
    if (path == null || path.isEmpty) {
      setState(() => _error = '没有本地路径，无法转换');
      return;
    }
    final cancel = OfficeConvertCancel();
    _cancel = cancel;
    final r = await convertOfficeToPdf(path,
        size: item.size,
        mtimeMs: item.modified.millisecondsSinceEpoch,
        cancel: cancel, onPhase: (phase) {
      if (mounted && item.id == widget.item.id && phase != _phase) {
        setState(() => _phase = phase);
      }
    });
    if (!mounted || item.id != widget.item.id) return;
    if (r.pdfPath != null) {
      // 当前这份好了，趁用户看的时候预转下一份（串行队列里排它后面，
      // 不抢当前；翻过去时缓存命中秒开）。
      final next = widget.prewarmNext;
      if (next?.absPath != null) {
        prewarmOfficeConvert(next!.absPath!,
            size: next.size, mtimeMs: next.modified.millisecondsSinceEpoch);
      }
    }
    setState(() {
      _pdfPath = r.pdfPath;
      // 没装/转换失败且有自研兜底：直接自研呈现，不给降级卡；
      // 用户主动取消不兜底（取消就是不想等，降级卡给重试入口）。
      _useSelfRender =
          r.pdfPath == null && !r.cancelled && widget.selfRenderFallback;
      _error = r.cancelled ? '转换已取消' : r.error;
    });
  }

  void _retry() {
    setState(() {
      _error = null;
      _pdfPath = null;
      _useSelfRender = false;
      _phase = '借 LibreOffice 转换演示稿';
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_useSelfRender) return _DeckStage(item: widget.item);
    final error = _error;
    if (error != null) {
      return _DegradeStage(
        icon: Icons.slideshow,
        title: '演示稿放映不了',
        note: '$error。装 LibreOffice 后可在此逐页查看，或用系统程序打开。',
        actionLabel: '用系统程序打开',
        onAction: widget.item.absPath != null
            ? () => openItemExternally(widget.item.absPath)
            : null,
        secondaryLabel: '重试转换',
        onSecondary: _retry,
      );
    }
    final pdf = _pdfPath;
    if (pdf == null) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: _LoadStage(item: widget.item, phase: _phase),
          ),
          const SizedBox(height: 14),
          TextButton(
            onPressed: () => _cancel?.cancel(),
            child: const Text('取消转换', style: TextStyle(fontSize: 12)),
          ),
        ],
      );
    }
    // 合成 PDF 条目复用 PDF 影幕（滚动/缩放/页码全套现成）。
    final item = widget.item;
    return _PdfStage(
      slideshow: widget.slideshow,
      item: MediaItem(
        sourceId: item.sourceId,
        rel: item.rel,
        name: item.name,
        dir: item.dir,
        kind: MediaKind.office, // 合成条目：转换产物是 PDF，kind 随文档
        size: item.size,
        modified: item.modified,
        absPath: pdf,
      ),
    );
  }
}

/// 文件丢失异常态：明确说文件不在了、原路径在哪，给清出队列按钮。
class _MissingStage extends StatelessWidget {
  const _MissingStage({required this.item});
  final MediaItem item;
  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(Icons.error_outline, size: 46, color: Pal.text4),
          const SizedBox(height: 18),
          Text('文件已丢失', style: TextStyle(fontSize: 15, color: Pal.text)),
          const SizedBox(height: 8),
          Text(
              '${item.name}\n${item.absPath ?? ''}\n可能已被删除或移动。索引记录还在，文件回来后重新打开即可。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Pal.text3)),
          const SizedBox(height: 18),
          TextButton(
              onPressed: () {
                PlayQueue.i.removeById(item.id);
                PlayQueueStore.i.removeItemEverywhere(item.id);
              },
              child: const Text('清出队列')),
        ]),
      ),
    );
  }
}

class _MessageStage extends StatelessWidget {
  const _MessageStage({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final note = kEbookExts.contains(item.ext)
        ? '电子书暂无内置阅读器，不伪造呈现；用 Calibre / Kindle 等阅读软件打开。'
        : switch (item.kind) {
            MediaKind.office =>
              'Office 文档已完成索引与元数据读取。浏览器不能稳定渲染分页版式，因此这里不伪造呈现；用 Word / Excel / PowerPoint 打开可保留完整排版。',
            MediaKind.model => '内置 3D 查看只解析 stl / obj / glb；这个格式需要对应的三维软件打开。',
            MediaKind.design =>
              'PSD / AI / Figma 是分层源文件，需要对应的设计工具打开。Mediary 只保留索引、标签与所在集合。',
            MediaKind.archive => '压缩包只索引外层信息，不展开内部文件，以免在你不知情时解压写入磁盘。',
            MediaKind.font => '字体文件已记录格式。呈现会加载可执行字体资源，MVP 暂不自动执行，避免不必要的代码执行面。',
            MediaKind.binary => '可执行文件与磁盘镜像只做索引，不运行、不解析。',
            _ => '这个格式还没有可用的渲染器。文件已经被索引与归类，可以复制路径用熟悉的软件打开。',
          };
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(item.kind.icon, size: 46, color: Pal.text4),
            const SizedBox(height: 18),
            // 标题是用户必须看见的判断（「这一类打不开」），留在外面；
            // 为什么打不开、用什么打开，整段收进 i 标——原来它是标题下
            // 一段 2–3 行的常驻说明，把这个本就没有内容的舞台又空出一块。
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${item.kind.label} 暂不支持呈现',
                    style: TextStyle(fontSize: 15, color: Pal.text)),
                const SizedBox(width: Insets.inline),
                InfoDot(text: note),
              ],
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                for (final cap in item.capabilities)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: Pal.veilStrong,
                      borderRadius: BorderRadius.circular(Radii.card),
                      border: Border.all(color: Pal.veilPress),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(cap.icon, size: 10, color: Pal.text3),
                        const SizedBox(width: 4),
                        Text(cap.label,
                            style: TextStyle(fontSize: 10, color: Pal.text2)),
                      ],
                    ),
                  ),
              ],
            ),
            if (item.signature != null || item.mismatch != null) ...[
              const SizedBox(height: 14),
              Text(
                item.mismatch ?? '内容签名：${item.signature}',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 10,
                    color: item.mismatch != null ? Pal.text : Pal.text4),
              ),
            ],
            const SizedBox(height: 16),
            Text(item.displayPath,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 10, color: Pal.text4)),
            if (item.absPath != null) ...[
              const SizedBox(height: 16),
              TextButton(
                onPressed: () => openItemExternally(item.absPath),
                child: const Text('用系统程序打开', style: TextStyle(fontSize: 12)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/* ---------------- html builders ---------------- */
String _esc(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String codeBody(String text, {bool lineNumbers = true}) {
  final lines = text.replaceAll('\r', '').split('\n');
  final buffer = StringBuffer();
  buffer.writeln('<div class="code-wrap">');
  if (lineNumbers) {
    buffer.writeln('<div class="gutter">');
    for (var i = 1; i <= lines.length; i++) {
      buffer.writeln('<span>$i</span>');
    }
    buffer.writeln('</div>');
  }
  buffer.writeln('<pre class="code"><code>${_esc(text)}</code></pre>');
  buffer.writeln('</div>');
  return buffer.toString();
}

String csvBody(String text) {
  final rows = _parseCsv(text).take(1000).toList();
  if (rows.isEmpty) return '<p style="color:#666">空表格</p>';
  final head = rows.first;
  final body = rows.skip(1).map((row) {
    final cells =
        List<String>.generate(head.length, (i) => i < row.length ? row[i] : '');
    return '<tr>${cells.map((c) => '<td>${_esc(c)}</td>').join()}</tr>';
  }).join();
  return '<div class="table-wrap"><table><thead><tr>${head.map((h) => '<th>${_esc(h)}</th>').join()}</tr></thead><tbody>$body</tbody></table></div>';
}

List<List<String>> _parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  var cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == ',') {
      row.add(cell.toString());
      cell = StringBuffer();
    } else if (ch == '\n') {
      row.add(cell.toString());
      rows.add(row);
      row = <String>[];
      cell = StringBuffer();
    } else if (ch != '\r') {
      cell.write(ch);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString());
    rows.add(row);
  }
  return rows;
}

/// 把主题 token 变成 CSS 里的 `#rrggbb`。
///
/// 预览正文是 HTML 字符串，拿不到 Flutter 的 `Color`；但颜色仍只能有一个
/// 来源，所以在边界处转一次，模板里不再手抄色值——否则主题一改，这里就是
/// 最后一个漏改的地方（上一版就漏了一套琥珀色）。
String _css(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

String docShell(String body, {bool wide = false, bool codeStyle = false}) {
  return '''<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<style>
  :root{color-scheme:dark}
  *{box-sizing:border-box}
  html,body{margin:0;background:#101010;color:#f4f4f4;}
  ::-webkit-scrollbar{width:9px;height:9px}
  ::-webkit-scrollbar-track{background:transparent}
  ::-webkit-scrollbar-thumb{background:#ffffff24;border-radius:5px}
  ::-webkit-scrollbar-thumb:hover{background:#ffffff38}
  body{font:13.5px/1.85 -apple-system,"Segoe UI","Microsoft YaHei","PingFang SC",sans-serif;padding:${codeStyle ? 0 : 42}px ${codeStyle ? 0 : 46}px 80px;max-width:${wide ? 1060 : 820}px;margin:0 auto;}
  h1,h2,h3{color:#fff;line-height:1.35;margin:1.6em 0 .55em}
  h1{font-size:24px;margin-top:.4em} h2{font-size:18px;border-bottom:1px solid #ffffff14;padding-bottom:.3em} h3{font-size:15px}
  p{margin:0 0 1em}
  a{color:${_css(Pal.accent)}}
  code{font-family:ui-monospace,"Cascadia Mono",Consolas,monospace;font-size:12px;background:#ffffff0d;padding:2px 5px;border-radius:4px}
  pre{background:#0a0a0a;border:1px solid #ffffff12;border-radius:9px;padding:14px;overflow:auto;margin:1.2em 0}
  pre code{background:none;padding:0;font-size:11.5px;line-height:1.75}
  blockquote{border-left:2px solid ${_css(Pal.accentLine)};margin:1.2em 0;padding:.2em 0 .2em 16px;color:#b8b8b8}
  ul,ol{padding-left:22px;margin:0 0 1em}
  table{border-collapse:collapse;width:100%;margin:1em 0;font-size:12px}
  th,td{border:1px solid #ffffff17;padding:7px 10px;text-align:left}
  th{background:#ffffff0a;color:${_css(Pal.text2)};font-weight:500}
  img{max-width:100%;border-radius:8px}
  .code-wrap{display:flex;align-items:flex-start;background:#0a0a0a;min-height:100%;}
  .gutter{flex:none;padding:16px 0 80px;width:52px;text-align:right;color:#525252;font:12px/1.75 ui-monospace,Consolas,monospace;user-select:none;border-right:1px solid #ffffff0a}
  .gutter span{display:block;padding-right:14px}
  pre.code{margin:0;border:none;border-radius:0;background:transparent;padding:16px 24px 80px 18px;flex:1}
  .table-wrap{padding:22px 24px 60px}
  .json-wrap{padding:26px 28px 60px;font:12.5px/1.85 ui-monospace,"Cascadia Mono",Consolas,monospace}
  .json-wrap .jline{white-space:pre-wrap;word-break:break-all}
  table{font-size:11.5px}
  td{white-space:nowrap}
</style></head>
<body>$body</body></html>''';
}

class _Tab extends StatelessWidget {
  const _Tab({required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        // 高度跟着字走：1× 字号下是 26，字号放大后按行盒长高（否则上下裁字）。
        height:
            math.max(26.0, MediaQuery.textScalerOf(context).scale(12) * 1.4),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? Pal.veilFirm : Pal.veilHover,
          borderRadius: BorderRadius.circular(Radii.control),
          border: Border.all(color: active ? Pal.veilFirm : Pal.line),
        ),
        child: Text(label,
            style:
                TextStyle(fontSize: 12, color: active ? Pal.text : Pal.text3)),
      ),
    );
  }
}

/* ---------------- shared helpers ---------------- */
Future<String?> _urlFor(MediaItem item) async {
  // Local index service: stream straight from disk with HTTP Range, so large
  // video / audio never has to be copied into memory first.
  if (item.absPath != null) return LocalService.fileUrl(item.absPath!);
  if (item.file != null) {
    final bytes = await item.file!.readBytes();
    return objectUrlFor(bytes, item.mime);
  }
  if (item.demoBytes != null) return objectUrlFor(item.demoBytes!, item.mime);
  return null;
}

/// Single entry point for "give me this item's bytes", covering the browser
/// picker, demo assets and the desktop local index service.
Future<Uint8List> _itemBytes(MediaItem item) async {
  if (item.demoBytes != null) return item.demoBytes!;
  if (item.file != null) return item.file!.readBytes();
  if (item.absPath != null) {
    // 本地直读优先：影幕打开不依赖索引服务（pptx 放映曾因服务没起报
    // Bad state）。服务只作兜底；两条都拿不到才分清丢失与不可用。
    final local = await localFileAt(item.absPath!);
    if (local != null) return local.readBytes();
    final bytes = await LocalService.readBytes(item.absPath!);
    if (bytes != null) return bytes;
    throw StateError(
        await localFileExists(item.absPath!) ? '文件读不到（权限或被占用）' : '文件已丢失或不可达');
  }
  throw StateError('没有可读的本地路径');
}

Future<String> _itemText(MediaItem item) async {
  if (item.demoBytes != null)
    return utf8.decode(item.demoBytes!, allowMalformed: true);
  if (item.file != null) {
    final bytes = await item.file!.readBytes();
    return utf8.decode(bytes, allowMalformed: true);
  }
  if (item.absPath != null) {
    final local = await localFileAt(item.absPath!);
    if (local != null) {
      return utf8.decode(await local.readBytes(), allowMalformed: true);
    }
    final text = await LocalService.readText(item.absPath!);
    if (text != null) return text;
    throw StateError(
        await localFileExists(item.absPath!) ? '文件读不到（权限或被占用）' : '文件已丢失或不可达');
  }
  throw StateError('没有可读的本地路径');
}
