import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../design/placeholder.dart';
import '../design/tokens.dart';
import '../models.dart';
import '../perf/frames.dart'
    show BuildBeat, BuildProbe, IsolateLedger, TickerTrace;
import '../perf/tex.dart';
import '../plat/trace.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'thumb_pace.dart';

/// 光栅栅栏：位图必须等**光栅线程真的画完**之后再释放。
///
/// 崩溃现场（两次 dump 一致）：`vmovdqu ymm0, [rdx]`，`rdx` 指向 MEM_FREE 区，
/// 线程是引擎的 worker（栈底 `BaseThreadInitThunk`），也就是光栅侧正在按行
/// 拷贝像素，而源位图已经被归还给系统。同帧读数：单帧 `raster=727ms`，
/// 启动首帧 `raster=1245ms`。
///
/// 这条读数说明「等一帧 / 等 32ms」这种口径不成立：光栅线程是独立队列，
/// 能落后 UI 一两秒。只要它还在队列里，任何按 UI 帧或按毫秒计的延迟都会
/// **提前**释放。所以栅栏只能按「光栅完成的帧数」推进——`FrameTiming`
/// 回调是唯一能证明「这一帧的光栅确实结束了」的信号。
///
/// 等待 2 帧而不是 1 帧：请求释放时，正在构建的这一帧可能已经引用着它，
/// 松手后至少还要经过「这一帧 + 下一帧」两次完整光栅。
class RasterFence {
  RasterFence._();

  static int _rasters = 0;
  static bool _watching = false;
  static final List<_Retire> _queued = <_Retire>[];
  static Timer? _watchdog;

  static const int _framesToWait = 2;

  /// 队列上限。正常情况 2 帧内就清空，堆到这里只可能是「窗口隐藏、帧停了」——
  /// 那时光栅也不会再碰这些位图，继续压着只是白占内存。
  static const int _maxQueued = 192;

  /// 看门狗：8 秒没有任何光栅帧完成，就认为光栅侧不会再读这些位图。
  static const Duration _watchdogAfter = Duration(seconds: 8);

  /// 队里还有几张没放。
  static int get pending => _queued.length;

  /// 排队释放：等之后再完成 2 帧光栅，才调 [release]。
  static void retire(void Function() release) {
    _queued.add(_Retire(release, _rasters + _framesToWait));
    if (!_watching) {
      _watching = true;
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    }
    if (_queued.length > _maxQueued) {
      final n = _queued.length - _maxQueued;
      _drain(n);
      traceLog('FENCE overflow dropped=$n rasters=$_rasters');
      return;
    }
    _watchdog ??= Timer(_watchdogAfter, () {
      _watchdog = null;
      if (_queued.isEmpty) return;
      final n = _queued.length;
      _drain(n);
      traceLog('FENCE watchdog released=$n rasters=$_rasters');
    });
  }

  static void _onTimings(List<FrameTiming> timings) {
    if (timings.isEmpty) return;
    _rasters += timings.length;
    while (_queued.isNotEmpty && _queued.first.due <= _rasters) {
      _release(_queued.removeAt(0));
    }
    if (_queued.isEmpty && _watchdog != null) {
      _watchdog!.cancel();
      _watchdog = null;
    }
  }

  static void _drain(int count) {
    for (var i = 0; i < count && _queued.isNotEmpty; i++) {
      _release(_queued.removeAt(0));
    }
    if (_queued.isEmpty && _watchdog != null) {
      _watchdog!.cancel();
      _watchdog = null;
    }
  }

  /// 释放一张位图，慢的单独记一行（`FENCE release`）。
  ///
  /// 这条读数回答的是「`dispose()` 到底花不花钱」：引擎放一张 10MB 位图时
  /// 要不要等 GPU 把纹理交出来，只有量过才知道。它跑在 `FrameTiming` 回调里，
  /// 若真慢，会算进紧接着那一帧的 `build`，却不出现在任何建树/布局/绘制账上。
  static void _release(_Retire r) {
    if (!traceEnabled) {
      r.release();
      return;
    }
    final sw = Stopwatch()..start();
    r.release();
    final ms = sw.elapsedMilliseconds;
    if (ms >= 8) traceLog('FENCE release ms=$ms left=${_queued.length}');
  }
}

class _Retire {
  _Retire(this.release, this.due);
  final void Function() release;
  final int due;
}

/// 自持位图（预览全图 / PDF 页图）的释放入口：过栅栏，绝不就地 `dispose()`。
void disposeImageAfterFrame(ui.Image? image) {
  if (image == null) return;
  RasterFence.retire(image.dispose);
}

/// 淡入名额闸门。
///
/// 为什么要闸：一张图淡入 150ms，而停止滚动后一屏是每 2 秒到货 20–30 张 ——
/// 换算下来「有淡入在跑」的时间是 180%–270%，也就是**永远有一张在淡**。
/// 结果是一屏明明没有可见变化，应用仍按 60fps 出帧，每帧 5–6ms 的重绘
/// 白烧（实测占 78% 的帧）。淡入本身没信息量，没必要每张都给。
///
/// N=2 / 间隔 600ms 的取值理由：
/// * 间隔 600ms → 最多约 1.7 张/秒获准淡入，覆盖率 ≈ 150/600 ≈ 25%，
///   其余直接到位（图立刻出现，只是少了那 150ms 的渐显）；
/// * 并发 2 是上限，避免两张 150ms 曲线完全重叠、把同一帧的重绘面积翻倍。
class _FadeGate {
  _FadeGate._();

  static const int maxConcurrent = 2;
  static const int minGapMs = 600;

  static int _live = 0;
  static int _nextAt = 0;

  static bool acquire() {
    if (_live >= maxConcurrent) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now < _nextAt) return false;
    _live++;
    _nextAt = now + minGapMs;
    return true;
  }

  static void release() {
    if (_live > 0) _live--;
  }
}

/// 键盘焦点环 + Enter/Space 激活。
///
/// 为什么单独抽一层：仓库里的可点元素几乎都是 `GestureDetector`，天生拿不到
/// 键盘焦点，`FocusRing.color` 曾经零引用。这里给它们补上「能被 Tab 找到、
/// 焦点可见、回车/空格能按」这三件事，视觉上**只有键盘落点才画环**，鼠标
/// 点选与截图都没有变化。
///
/// 环用 `foregroundDecoration` 画在最上层：不参与布局，获得/失去焦点时
/// 控件尺寸不动，行内 chips 不会左右抖。
class FocusRingBox extends StatefulWidget {
  const FocusRingBox({
    super.key,
    required this.child,
    this.onActivate,
    this.radius = Radii.control,
  });

  final Widget child;

  /// 回车 / 空格触发。为空表示这个元素不可激活（也不进 Tab 序列）。
  final VoidCallback? onActivate;

  final double radius;

  @override
  State<FocusRingBox> createState() => _FocusRingBoxState();
}

class _FocusRingBoxState extends State<FocusRingBox> {
  bool _focused = false;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.space) {
      widget.onActivate?.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: widget.onActivate != null,
      onFocusChange: (f) {
        if (f != _focused) setState(() => _focused = f);
      },
      onKeyEvent: _onKey,
      child: Container(
        foregroundDecoration: _focused
            ? BoxDecoration(
                border: Border.all(
                  color: FocusRing.color,
                  width: FocusRing.width,
                ),
                borderRadius: BorderRadius.circular(widget.radius),
              )
            : null,
        child: widget.child,
      ),
    );
  }
}

class Surface extends StatelessWidget {
  Surface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.radius = Radii.panel,
    this.color,
    this.border,
    this.margin,
  });

  final Widget child;
  final EdgeInsets padding;
  final double radius;

  /// 底色默认取当前主题的卡片底（`Pal.bg2`）。主题是运行时的，所以默认值
  /// 只能是 null，在 build 里落值。
  final Color? color;

  /// 默认不描边。要在底色几乎相同的两块面之间分层时，才显式传一条线；
  /// 「每块面板都围一圈 1px」会让整页看起来像线框图，这是旧版的主要问题。
  final Color? border;
  final EdgeInsets? margin;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? Pal.bg2,
        borderRadius: BorderRadius.circular(radius),
        border: border == null
            ? null
            : Border.all(color: border!, width: Strokes.hairline),
      ),
      child: child,
    );
  }
}

class ToolButton extends StatefulWidget {
  const ToolButton({
    super.key,
    required this.icon,
    this.label,
    this.active = false,
    this.onTap,
    this.tooltip,
    this.iconOnly = false,
    this.iconSize = 14,
  });

  final IconData icon;
  final String? label;
  final bool active;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool iconOnly;

  /// Material 图标的名义尺寸。字形实际只占名义的 ~80%，所以纯图标按钮
  /// （如「详情」）要用比手绘视图图标更大的名义值才能视觉等大。
  final double iconSize;

  @override
  State<ToolButton> createState() => _ToolButtonState();
}

class _ToolButtonState extends State<ToolButton> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    // 无边框按钮要靠「状态填充」立住：静止透明，悬停才浮出一层浅面，选中是琥珀浅面。
    // 这是成熟界面的做法——不动时界面是干净的，动起来才出现容器。
    // 之前去掉描边后只剩一层 4% 白，静止态太糊，反而更廉价。
    final Color fill = widget.active
        ? Pal.accentSoft
        : (_hover && !_down
            ? Pal.line
            : (_down ? Pal.veilPress : Colors.transparent));
    final Color ink =
        widget.active ? Pal.accent2 : (_hover ? Pal.text : Pal.text2);
    final content = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _down = false;
      }),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        // 按下 0.97 的缩放是「手感」而不是动效：约 1px 的收缩，回弹 90ms。
        // 成熟工具栏按钮都是这个量级；再大就成了弹性球。
        child: AnimatedScale(
          scale: _down ? Motion.pressScale : 1,
          duration: Motion.tap,
          curve: Motion.standard,
          child: AnimatedContainer(
            duration: Motion.hoverOut,
            // 高度是下限，不是定值：字号放大后按钮跟着字长高，
            // 标签不会被裁成半行（底部状态条、筛选条都吃这一条）。
            constraints: const BoxConstraints(minHeight: 32),
            width: widget.iconOnly ? 32 : null,
            padding: EdgeInsets.symmetric(horizontal: widget.iconOnly ? 0 : 10),
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(Radii.control),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(widget.icon,
                    size: widget.iconSize,
                    color: widget.active
                        ? Pal.accent2
                        : (_hover ? Pal.text2 : Pal.text3)),
                if (widget.label != null) ...[
                  const SizedBox(width: 6),
                  Text(widget.label!,
                      style: TextStyle(fontSize: 12, color: ink)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    final framed = FocusRingBox(onActivate: widget.onTap, child: content);
    return widget.tooltip == null
        ? framed
        : Tooltip(message: widget.tooltip!, child: framed);
  }
}

class SoftIconButton extends StatefulWidget {
  SoftIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.tooltip,
    this.size = 28,
    this.color,
    this.hoverColor,
    this.active = false,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double size;

  /// 默认取当前主题的辅助字色 / 强调色；主题是运行时的，所以留 null 在 build 里落值。
  final Color? color;
  final Color? hoverColor;
  final bool active;

  @override
  State<SoftIconButton> createState() => _SoftIconButtonState();
}

class _SoftIconButtonState extends State<SoftIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final button = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: _hover ? Pal.veilStrong : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Icon(
            widget.icon,
            size: widget.size * 0.52,
            color: widget.active
                ? Pal.accent
                : (_hover
                    ? (widget.hoverColor ?? Pal.accent)
                    : (widget.color ?? Pal.text3)),
          ),
        ),
      ),
    );
    final framed = FocusRingBox(onActivate: widget.onTap, child: button);
    return widget.tooltip == null
        ? framed
        : Tooltip(message: widget.tooltip!, child: framed);
  }
}

/// A thumbnail that loads itself and fades in over a tinted placeholder.
class MiniThumb extends StatefulWidget {
  const MiniThumb({
    super.key,
    required this.item,
    required this.thumbs,
    this.fit = BoxFit.cover,
    this.onLoaded,
    this.radius = 0,
    this.surface = ThumbEngine.thumbSurfaceGrid,
  });

  final MediaItem item;
  final ThumbEngine thumbs;
  final BoxFit fit;
  final void Function(ThumbResult result)? onLoaded;
  final double radius;

  /// 这块缩略图属于哪个面：网格卡片 / 胶片条 / 预览背景。
  /// 成品宽度与缓存键都按面分开，互不冒充（见 ThumbEngine.noteCardWidth）。
  final String surface;

  @override
  State<MiniThumb> createState() => _MiniThumbState();
}

class _MiniThumbState extends State<MiniThumb>
    with SingleTickerProviderStateMixin {
  Uint8List? _bytes;
  bool _failed = false;

  /// 第二档回退：缩略图定论无图时，能打开它的软件的图标（PDF→Acrobat、
  /// 工程→对应软件）。此前 MiniThumb 失败只剩一块占位底色，PDF/PPT 卡
  /// 「拿不到缩略图也没有回退图标」（2026-12-28 用户实测）。
  Uint8List? _iconBytes;
  Timer? _iconRetry;
  int _iconTries = 0;

  /// 可见卡片自检：停稳后图还没来就周期性重发，有上限退避。
  /// 兜 deferred 信号丢失/请求被吞——不许靠用户再滚一次才出图。
  Timer? _watchdog;
  int _watchdogTries = 0;
  int _deferredTries = 0;
  bool _loading = false;

  /// 必出格式（mustThumb）失败退避重试：可见期间不终态，
  /// 组件销毁（滑出视口/退出呈现）即停。间隔 0.8s 起翻倍封顶 30s，
  /// 并发仍走引擎 urgent 队列与像素闸，不卡主线程。
  Timer? _mustRetry;
  int _failTries = 0;

  /// 缩略图已定论出不来（2026-12-28 业主纠正）：能出缩略图的等
  /// 缩略图替掉骨架占位，**不许**提前并行问图标顶上；定论无图
  /// 才落应用图标（本机已装真图标优先，取不到内置真图）。
  bool _thumbConcluded = false;

  /// 源图宽度（像素）。图标、表情这类小图会小到 16px，若照卡片宽度解码，
  /// 引擎会把它们放大成 400px 的纹理——纯浪费显存和上传带宽。
  int? _srcW;

  /// 淡入是否正在跑（只用于计数器，避免重复加减）。
  bool _fading = false;

  /// 是否占着一个淡入名额（见 [_FadeGate]）。
  bool _gateHeld = false;

  /// 上次拿到的画面的高宽比。纹理上传取证要在布局里按实际解码宽度算像素量，
  /// 而布局只拿得到宽度，高度得靠这个比例（见 `perf/tex.dart`）。
  double _aspect = 1;

  /// 这一份字节是否已经记过账。清了字节（换文件）就重置，避免重建时重复记。
  bool _noted = false;

  /// 本卡片当前这张位图的 keepAlive 手柄。
  ///
  /// 为什么要拿：`ui.Image` 由框架的 ImageCache / ImageStream 管释放，卡片
  /// 滑出、监听者清零的那一刻它就 `dispose()`——而这一帧的光栅可能还压在
  /// 队列里（实测单帧 `raster=727ms`、启动首帧 1245ms）。拿住手柄，位图就
  /// 不会在光栅读完之前被回收；放手同样过 [RasterFence]。
  ImageStreamCompleterHandle? _hold;
  int? _holdCw;

  /// 出图淡入的不透明度，直接喂给 `RawImage.opacity`。
  ///
  /// 以前这里是 `frameBuilder` 里的 `AnimatedOpacity`：图片每淡入一次就开一张
  /// 离屏合成层（GLES 上是 saveLayer + 纹理），一屏几十张图先后到货时，光栅
  /// 每帧都要多做一遍「离屏渲染 + 混回」。`RawImage.opacity` 只是把这个纹理
  /// 的画笔颜色 alpha 调低，一次普通混合，不建层、不分配离屏纹理。
  /// 150ms / easeOut：上方占位是单色面（[Placeholder]），交叉淡入必须压在
  /// ≤150ms 以内，否则它自己就成了「静止画面还在出帧」的来源。
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
    value: 0,
  );

  @override
  void initState() {
    super.initState();
    // 新建一整个 MiniThumb 实例（不是重建）也记一笔：`thumb=876x` 到底是
    // 「一屏真的铺了 876 格」还是「30 格被反复重建」，靠这一行分开。
    if (BuildProbe.on) {
      BuildBeat.add('thumbnew', 0, id: widget.item.cacheKey);
    }
    ThumbEngine.scrollSignal.addListener(_onScrollIdle);
    // 集合封面热命中同步直达（2026-12-31 业主定）：常驻分区里已有
    // 成品就首帧画图，跳过纯色/骨架两环，不再排贴图串行队列——
    // 旧口径热进首帧 80 格全骨架、末格等 1.6 秒。字节是缓存里同一
    // 份，ImageCache 多半还留着解码纹理，不构成冷纹理风暴。
    if (widget.surface == ThumbEngine.thumbSurfaceCollection) {
      final hit = widget.thumbs
          .peekBytes(widget.item, surface: widget.surface);
      if (hit != null) {
        _bytes = hit;
        _fade.value = 1;
        _armWatchdog();
        return;
      }
    }
    _load();
    // 看门狗 init 即武装：只在 _load finally 里武装的话，请求
    // 挂住时永远不触发，骨架无限（2026-12-31 根源之一）。
    _armWatchdog();
  }

  @override
  void dispose() {
    _iconRetry?.cancel();
    _watchdog?.cancel();
    _mustRetry?.cancel();
    _endFade();
    _fade.dispose();
    _releaseHold();
    ThumbEngine.scrollSignal.removeListener(_onScrollIdle);
    super.dispose();
  }

  /// 拿住（或换掉）这张位图的 keepAlive 手柄。在 build 里调，幂等。
  ///
  /// provider 的写法必须和下面 `Image.memory(..., cacheWidth: cw)` 完全一致，
  /// 否则两边各解一张、各上一份纹理，白花显存还多一个可被提前释放的副本。
  void _holdDecoded(int cw) {
    if (_hold != null && _holdCw == cw) return;
    _releaseHold();
    final bytes = _bytes;
    if (bytes == null) return;
    final provider = ResizeImage.resizeIfNeeded(cw, null, MemoryImage(bytes));
    final completer = provider.resolve(ImageConfiguration.empty).completer;
    if (completer == null) return;
    _hold = completer.keepAlive();
    _holdCw = cw;
  }

  void _releaseHold() {
    final hold = _hold;
    _hold = null;
    _holdCw = null;
    if (hold != null) RasterFence.retire(hold.dispose);
  }

  /// 换了一个文件就重取。
  ///
  /// 信息面板只在「选中的文件变了」时刷新，而它的缩略图组件位置不变、
  /// 类型不变，Flutter 会复用同一个 State —— 不在这里清空，右边就会一直
  /// 停着上一张图（这就是「点了详情但缩略图不更新」的原因）。
  @override
  void didUpdateWidget(covariant MiniThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id == widget.item.id) return;
    _releaseHold();
    _bytes = null;
    _failed = false;
    _iconBytes = null;
    _iconRetry?.cancel();
    _iconTries = 0;
    _watchdog?.cancel();
    _mustRetry?.cancel();
    _watchdogTries = 0;
    _failTries = 0;
    _deferredTries = 0;
    _loading = false;
    _thumbConcluded = false;
    _srcW = null;
    _fade.value = 0;
    _load();
  }

  /// 滚动期间引擎会延后冷解码；停下来后仍在屏上的卡片在这里补一次请求。
  void _onScrollIdle() {
    if (!mounted || _bytes != null || _failed) return;
    _load();
  }

  void _armWatchdog() {
    if (!mounted) return;
    _watchdog?.cancel();
    if (_bytes != null || _failed) return;
    if (_watchdogTries >= 5) {
      if (widget.item.mustThumb) {
        // 必出格式不终态（2026-12-31 业主定）：看门狗耗尽转
        // 退避重试，可见期间一直取，直到滑出/退出组件销毁。
        _scheduleMustRetry();
        return;
      }
      // 重试耗尽必落终态：定论无图落内置图标（音视频停骨架终态，
      // 业主定失败回退骨架也可以），不无限加载无反馈。
      if (!_thumbConcluded) {
        setState(() {
          _failed = true;
          _thumbConcluded = true;
        });
        _fetchIcon(widget.item);
      }
      return;
    }
    // 4 秒一检、最多 5 次：不是忙轮询，是给丢失的唤醒信号兜底。
    _watchdog = Timer(const Duration(seconds: 4), () {
      if (!mounted || _bytes != null || _failed) return;
      if (ThumbEngine.scrubbing || widget.thumbs.handBusy) {
        _armWatchdog();
        return;
      }
      _watchdogTries++;
      _load();
    });
  }

  /// 必出格式退避重试调度。已在排/已有图/已销毁都不重复排。
  void _scheduleMustRetry() {
    if (!mounted || _bytes != null || _mustRetry?.isActive == true) return;
    final secs = _failTries <= 0
        ? 0.8
        : (0.8 * (1 << (_failTries - 1))).clamp(0.8, 30.0);
    _mustRetry = Timer(Duration(milliseconds: (secs * 1000).round()), () {
      if (!mounted || _bytes != null) return;
      _watchdogTries = 0;
      _load();
    });
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    final item = widget.item;
    try {
      final result = await widget.thumbs.request(item, surface: widget.surface);
      // 结果回来时已经换成别的文件了：丢弃，避免把旧图刷到新条目上。
      if (!mounted || item.id != widget.item.id) return;
      if (result.deferred) {
        // 拖动滚动条期间不自我重试：那时每张卡都会立刻再要一次，然后又被
        // 挡回来，等于在拖动中排队空转。松手时 endScrub 会统一唤醒。
        if (ThumbEngine.scrubbing) return;
        // 滚动中被延后：自己排一次补取，不依赖外部信号一定到达。
        // 200ms 而不是 350ms：预取通常在 100–200ms 内就把成品放进缓存/挂上
        // pending，补取越早，滚动中看到图的时间越早；成本只是一次磁盘负查询。
        Future<void>.delayed(const Duration(milliseconds: 200), () {
          // 上限封顶：手势状态若卡死不释放，200ms 空转不许无限跑；
          // 之后靠看门狗 4 秒一检。
          if (mounted && _bytes == null && !_failed && _deferredTries < 25) {
            _deferredTries++;
            _load();
          }
        });
        return;
      }
      // 入场节流：见 thumb_pace.dart。一屏几十张图在同一 tick 里 setState，
      // 会让纹理上传挤在一两帧里，光栅单帧 40–80ms。这里按帧放行。
      //
      // 缓存命中（预取/磁盘里已经有的成品）走快车道：真正在滚时也允许贴图，
      // 否则「预取好了却要等停手」等于白预取。快车道与正常档同一密度，
      // 只是绕开「手在动就整队按住」；点按/预览这类交互仍走正常档。
      void apply() {
        if (!mounted || item.id != widget.item.id) return;
        _releaseHold();
        setState(() {
          _bytes = result.bytes;
          _failed = result.failed;
          // 源图实际像素：图比卡片窄时不要放大解码（见 _build 里的 cacheWidth）。
          _srcW = result.width;
          _aspect = result.aspect;
          _noted = false;
        });
        widget.onLoaded?.call(result);
        _startFade();
        if (result.bytes == null && item.mustThumb) {
          // 必出格式（2026-12-31 业主定）：失败不是定论，退避
          // 重复发起取图直到出图或用户不再看；不落应用图标。
          // _failed 不置终态，占位继续；多次失败后标注无法解码。
          _failTries++;
          if (mounted) setState(() => _failed = false);
          _scheduleMustRetry();
        } else if (result.bytes == null &&
            item.kind != MediaKind.audio &&
            item.kind != MediaKind.video) {
          // 无图定论 → 第二档软件图标。能出的等缩略图替骨架，
          // 不能出的才用应用图标（2026-12-28 业主纠正）。
          _thumbConcluded = true;
          _fetchIcon(item);
        }
      }

      if (widget.surface == ThumbEngine.thumbSurfaceCollection) {
        // 封面格小（256 封顶）：走集合面快档贴图，间隔约网格三分之一。
        ThumbPace.scheduleCover(apply);
      } else if (widget.surface == ThumbEngine.thumbSurfaceStrip ||
          widget.surface == ThumbEngine.thumbSurfaceInspector) {
        // 优先面格数少且用户正看着：直接贴图，不进网格入场队列
        // （快车道在焦点期会清队列，相似区图会被清掉永不贴）。
        apply();
      } else if (result.cached && widget.thumbs.scrollPaused) {
        ThumbPace.scheduleFast(apply);
      } else {
        ThumbPace.schedule(apply);
      }
    } catch (e, st) {
      // 请求抛错不许静默停在占位：退避重试，有上限，终态落失败占位。
      if (mounted && item.id == widget.item.id && _watchdogTries < 5) {
        _watchdogTries++;
        _watchdog?.cancel();
        _watchdog = Timer(Duration(seconds: 1 << _watchdogTries), () {
          if (mounted && _bytes == null && !_failed) _load();
        });
      } else if (mounted && item.id == widget.item.id) {
        setState(() => _failed = true);
      }
    } finally {
      _loading = false;
      _armWatchdog();
    }
  }

  /// 第二档图标取不到不能停在占位图：旧服务 404/服务未连属未定论，
  /// 负缓存 60 秒后必须重试（.sesx 一直占位不回退 AU 图标的根源，
  /// 2026-12-28）。有界重试 3 次，间隔盖过负缓存。
  void _fetchIcon(MediaItem item) {
    // 必出格式不落应用图标（2026-12-31 业主定，含音频/视频旧规）：
    // 可见期间退避重试取图，见 _scheduleMustRetry。
    if (item.mustThumb ||
        item.kind == MediaKind.audio ||
        item.kind == MediaKind.video) {
      return;
    }
    unawaited(() async {
      final icon = await widget.thumbs.appIconFor(item.ext);
      if (!mounted || item.id != widget.item.id) return;
      if (icon != null) {
        setState(() => _iconBytes = icon);
      } else {
        // 先落内置真应用图标，再后台退避重试本机已装真图标（服务后起/
        // 换新版时能自动升级），重试间隔封顶 5 分钟、按扩展名去重。
        setState(() {});
        _iconTries++;
        _iconRetry?.cancel();
        final secs = _iconTries < 3 ? 65 : 300;
        _iconRetry = Timer(Duration(seconds: secs), () {
          if (mounted && _iconBytes == null && _bytes == null) {
            _fetchIcon(widget.item);
          }
        });
      }
    }());
  }

  /// 图到了：起跑 150ms 淡入。滚动 / 拖滚动条期间直接满不透明度——
  /// 位移中的淡入本来也看不清，还会让一屏几十张图同时占用动画回调。
  /// 系统开了「减少动态效果」时同样直接到位：不为了一个渐显再要 150ms 的帧。
  void _startFade() {
    if (!mounted) return;
    if (_fading) return;
    if (WidgetsBinding
        .instance.platformDispatcher.accessibilityFeatures.disableAnimations) {
      _fade.value = 1;
      return;
    }
    if (widget.thumbs.scrollPaused || !_FadeGate.acquire()) {
      // 没拿到名额（或正在滚动）：直接到位，不做淡入。
      _fade.value = 1;
      return;
    }
    _gateHeld = true;
    _fading = true;
    IsolateLedger.fadeLive++;
    TickerTrace.begin('fade');
    _fade.forward(from: 0).whenCompleteOrCancel(_endFade);
  }

  /// 淡入结束（或被取消 / 组件销毁）时归还名额。
  void _endFade() {
    if (_gateHeld) {
      _gateHeld = false;
      _FadeGate.release();
    }
    if (!_fading) return;
    _fading = false;
    IsolateLedger.fadeLive--;
    TickerTrace.end('fade');
  }

  @override
  Widget build(BuildContext context) {
    final sw = BuildProbe.on ? (Stopwatch()..start()) : null;
    final out = _build(context);
    if (sw != null) {
      sw.stop();
      BuildProbe.add(sw.elapsedMicroseconds,
          tag: 'thumb', id: widget.item.cacheKey);
    }
    return out;
  }

  Widget _build(BuildContext context) {
    // 这一帧是否由 [Placeholder] 表达占位（未到货、没失败、没定性、可预览）。
    // 三态：缩略图 / 软件图标 / 占位图。没出图一律占位图（含失败、定论
    // 无图、不可预览），不再只剩一块无信息底色。
    final _waiting = _bytes == null && _iconBytes == null;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 中性底：真实相册在缩略图未到时是「灰面」，不是按文件算出来的一块颜色。
        //
        // 只在没有画面时才画：图一旦到位，`BoxFit.cover` 会整块盖住它，
        // 这时候每帧再铺一层就是纯浪费的着色器填充（一屏上百张卡加起来是
        // 实打实的光栅时间）。淡入那 150ms 露出的底就是同一档中性面。
        if (_bytes != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(widget.radius),
            child: LayoutBuilder(builder: (context, c) {
              final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
              final w = c.maxWidth.isFinite ? c.maxWidth : 0;
              // 退化尺寸直接不画图：宽或高 ≤0 的槽位（折叠分组、刚展开还没
              // 定高的行）会让引擎算出 0 高的纹理，Impeller 校验不过就
              // fail-fast 退进程（stderr: texture descriptor invalid 32x0）。
              // 这种槽位本来也看不见，留占位底色即可。
              if (w < 8 || !c.maxHeight.isFinite || c.maxHeight < 8) {
                return const SizedBox.expand();
              }
              // 这一块属于哪个面就报哪个面：每个面各有一份成品宽度，互不影响
              // （见 ThumbEngine.noteCardWidth）。memo 在引擎里，这里每次
              // build 只是几次比较，没有副作用。
              widget.thumbs
                  .noteCardWidth(w.toDouble(), dpr, surface: widget.surface);
              // 解码宽度 = 卡片物理宽度，但绝不超过源图本身的宽度：
              // 图标 / 表情 / 小截图放大解码只会多占显存和上传带宽，
              // 放大到卡片尺寸本来就是 GPU 缩放该干的事。
              var cacheWidth = (w * dpr).round().clamp(48, 960);
              final sw = _srcW;
              if (sw != null && sw > 0 && sw < cacheWidth) cacheWidth = sw;
              // 解码宽度不得超过这一面的**成品宽度**。
              //
              // 成品字节本身就是按该面的目标宽生成的（`ThumbEngine._thumbW`），
              // 槽位比它宽时再往上解，得到的只是「把 368px 的 JPEG 放大到 735px」，
              // 画质一点不涨，像素量翻两倍多。实测侧栏检视面板（4:3、约 420 逻辑宽）
              // 每次选中变化都解出 735×1305 ≈ 0.96Mpx 一张，预览里来回切一张图就是
              // 一次 4MB 的纹理上传；夹住之后是 368×654 ≈ 0.24Mpx。
              // `_srcW` 夹不住这种情形：它是原图宽度（4000 之类），不是成品宽度。
              final capW = widget.thumbs.targetWidthOf(widget.surface);
              if (cacheWidth > capW) cacheWidth = capW;
              // 位图生命周期：拿住这一张的 keepAlive，卡片滑走时才经栅栏放手。
              // 放在这里而不是字节落地处，是因为解码宽度只有布局才知道——
              // 换宽度就是换 provider，等于换一张位图。
              _holdDecoded(cacheWidth);
              // 取证：这张图第一次被画出来就是一次纹理上传，像素量按实际
              // 解码宽度算（见 `perf/tex.dart`）。放在布局里而不是字节落地处，
              // 是因为只有这里才知道真的会解多宽——预览背景那种「槽位比成品
              // 宽一倍」的情形，差的就是这一倍。
              if (!_noted) {
                _noted = true;
                final h = _aspect.isFinite && _aspect > 0
                    ? (cacheWidth / _aspect).round()
                    : cacheWidth;
                TexTrace.note(
                  id: widget.item.cacheKey,
                  surface: widget.surface,
                  w: cacheWidth,
                  h: h,
                );
              }
              return Image.memory(
                _bytes!,
                fit: widget.fit,
                cacheWidth: cacheWidth,
                // 淡入走画笔 alpha（`RawImage.opacity`），不建合成层。
                // 时长 / 曲线与原 `AnimatedOpacity` 一致，见 [_fade]。
                opacity: _fade,
                // Cover algorithm's focal point: keeps the subject in frame
                // when BoxFit.cover crops the image, instead of centring it.
                alignment: widget.fit == BoxFit.cover &&
                        widget.item.focalX != null &&
                        widget.item.focalY != null
                    ? Alignment(widget.item.focalX!, widget.item.focalY!)
                    : Alignment.center,
                gaplessPlayback: true,
                // 卡片缩略图是按「卡片实际宽度 × dpr」解码的，贴图尺寸和显示
                // 尺寸基本 1:1，只有裁切、没有缩放。这种情形下 medium（双线性
                // ＋ mipmap）与 low（双线性）肉眼无差别，但每像素采样更贵；
                // 一屏几十张同时栅格化时，这就是实打实的帧时间。
                filterQuality: FilterQuality.low,
              );
            }),
          )
        else if (_iconBytes != null)
          // 与 ContentThumb 同口径走 AppIconFace：扩展名条带与图标硬分界。
          AppIconFace(
            ext: widget.item.ext,
            icon: Image.memory(
              _iconBytes!,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              cacheWidth: 256,
            ),
          )
        else if (_waiting)
          // 能出缩略图：骨架占位等它来替；定论出不来：内置真应用图标。
          // 必出格式多次失败仍重试，标注无法解码不冒充应用图标收场。
          if (_thumbConcluded)
            BundledAppIcon(item: widget.item)
          else ...[
            MediaPlaceholder(item: widget.item),
            if (widget.item.mustThumb && _failTries >= 6)
              Positioned(
                left: 6,
                right: 6,
                bottom: 6,
                child: Center(
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Pal.mediaWellSoft,
                      borderRadius: BorderRadius.circular(Radii.pill),
                    ),
                    child: Text('缩略图无法生成 · 重试中',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Tx.faint.copyWith(color: Pal.text2)),
                  ),
                ),
              ),
          ],
      ],
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
      child: Row(
        children: [
          // 不再 toUpperCase、不再用大字距小字（那是英文 eyebrow 的写法，
          // 中文被撑开就散）。照 Figma 的 .section-name：12/500，读作目录项。
          Text(text, style: Tx.section),
          const SizedBox(width: 8),
          if (trailing != null) Expanded(child: trailing!),
        ],
      ),
    );
  }
}

/// 品牌位：Figma 原型那枚「M」字标。
///
/// 32 网格上是一块 rx 7 的圆角壳 + 两枚对称的翼面：左半 94% 不透明、右半 50%，
/// 靠这个明度差把一个字母读成「两片材质折起来」。之前这里画的是两枚错开的
/// 方块（实心 + 描边），它只有 20px 时像两个叠起来的空白卡片，不像字标，
/// 也不和原型的品牌位对应——现在按原型的 `Brand()` 路径一比一画。
class MediaryMark extends StatelessWidget {
  /// 颜色默认取当前主题的主文字色；主题色是运行时的，所以这里留 null，
  /// 不能写成 `const` 的默认值。
  const MediaryMark({super.key, this.size = 22, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _MarkPainter(color ?? Pal.text)),
    );
  }
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // 所有坐标按 32×32 的 viewBox 写（与原型 SVG 的 d 属性逐字对应），
    // 再整体缩放到实际尺寸，20/22/32 都一样锐。
    final k = size.width / 32.0;
    canvas.save();
    canvas.scale(k);

    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(1, 1, 30, 30), const Radius.circular(7)),
      Paint()..color = color.withValues(alpha: 0.10),
    );

    final left = Path()
      ..moveTo(8, 8.5)
      ..lineTo(11.2, 8.5)
      ..lineTo(16, 14.6)
      ..lineTo(16, 20)
      ..lineTo(11.2, 14.1)
      ..lineTo(11.2, 23.5)
      ..lineTo(8, 23.5)
      ..close();
    final right = Path()
      ..moveTo(24, 8.5)
      ..lineTo(20.8, 8.5)
      ..lineTo(16, 14.6)
      ..lineTo(16, 20)
      ..lineTo(20.8, 14.1)
      ..lineTo(20.8, 23.5)
      ..lineTo(24, 23.5)
      ..close();

    canvas.drawPath(left, Paint()..color = color.withValues(alpha: 0.94));
    canvas.drawPath(right, Paint()..color = color.withValues(alpha: 0.5));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MarkPainter old) => old.color != color;
}

class ToastView extends StatelessWidget {
  const ToastView({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    // 这里原来固定画一颗「对勾」。但走同一个通道的既有「已复制」「已保存」，
    // 也有「导入失败：…」「索引服务没接住这次请求」——一律打勾等于对失败
    // 也说成功。给提示再配一套图标/配色分级，只是把一句话包成三层装饰；
    // 结论由文案本身说清楚，提示只负责「不挡住任何东西」。
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: Insets.md, vertical: Insets.sm),
      decoration: BoxDecoration(
        color: Pal.bg3,
        borderRadius: BorderRadius.circular(Radii.sheet),
        // 浮层是唯一该有描边的对象：它盖在任意内容上，需要一条边界把自己托起来。
        border: Border.all(color: Pal.lineStrong, width: Strokes.hairline),
        boxShadow: [
          BoxShadow(
              color: Pal.shadowStrong, blurRadius: 24, offset: Offset(0, 8))
        ],
      ),
      child: Text(
        message,
        style: Tx.dim.copyWith(color: Pal.text, fontSize: 12),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class HoverBuilder extends StatefulWidget {
  const HoverBuilder(
      {super.key,
      required this.builder,
      this.cursor = SystemMouseCursors.click});
  final Widget Function(BuildContext context, bool hovering) builder;
  final SystemMouseCursor cursor;

  @override
  State<HoverBuilder> createState() => _HoverBuilderState();
}

class _HoverBuilderState extends State<HoverBuilder> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.cursor,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: widget.builder(context, _hover),
    );
  }
}

/* ---------------- 单行输入框的统一壳 ----------------
   以前每个输入框各写一遍：自己定高度、自己填 `contentPadding`、自己
   上下对齐。中文字形的 ascent/descent 和拉丁不同，用「手填上下 padding」
   去凑中线必然偏——搜索框就是这么偏上 3px，然后在调用点用
   `Transform.translate(0, -3)` 补回来的。

   这里改成先定壳的几何（高度/字号/左右内边距只有这一处来源），再让文字
   **按容器几何中线排**：`isCollapsed` 去掉 Material 的默认上下内边距，
   两侧 Row 用居中交叉轴对齐，文字的行盒中心就是壳的中心。不写死 offset。 */

/// 单行输入壳的高度。
const double kFieldHeight = 32;

/// 单行输入的左右内边距（壳与文字共用同一个数）。
const double kFieldPadX = 10;

/// 单行输入的字号。
const double kFieldFontSize = 12;

/// 单行输入的行高倍数。
///
/// 行距默认按字体度量分配（[TextLeadingDistribution.proportional]），中文字形
/// 的墨迹会被压到行盒偏下 2–3px——放大到 32 高的壳里就是「字偏下」。这里把
/// 行盒定死在 1.2，并让多出来的行距**上下均分**，墨迹的光学中心才和壳的几何
/// 中线重合。这仍然是对齐，不是手填 padding。
const double kFieldLineHeight = 1.2;

/// 壳内图标的名义尺寸。
const double kFieldIconSize = 14;

/// 壳内一行字的行盒高度（1× 字号）。
const double kFieldLineBox = kFieldFontSize * kFieldLineHeight;

/// 壳内上下的留白：1× 字号时正好把 32 的壳分完 —— (32 - 14.4) / 2。
///
/// 字号放大后这一档**不跟着放大**（留白是装饰，不是内容）：壳高度改成
/// 「行盒 + 两份留白」，字有多高壳就有多高。之前壳高写死 32、字盒写死 14.4，
/// 放大到 200% 时 28.8 的行盒被压进 14.4 的框里，`RenderParagraph` 会直接
/// 把上下裁掉——搜索框里只剩半个「搜索」就是这个原因。
const double kFieldPadY = (kFieldHeight - kFieldLineBox) / 2;

/// 「至少放得下一行字」的容器高度。
///
/// 参数是设计稿上的像素值（1× 字号那一版）：它当**下限**，字号放大后按
/// 「行盒 + 上下留白」长高。留白取设计稿里剩下的那一半，最少 4。
///
/// 为什么要有这个函数：仓库里一排小容器（元数据输入框 27、标签输入框 27、
/// 小按钮 26）原本都是写死像素高度，字号到 200% 时行盒已经比容器高，
/// `RenderParagraph` 会把字的上下沿裁掉。规则只有这一份，别再各写一遍
/// `height: 27`。
double textBoxHeight(
  BuildContext context, {
  required double designHeight,
  required double fontSize,
  required double lineHeight,
}) {
  final line = MediaQuery.textScalerOf(context).scale(fontSize) * lineHeight;
  final pad =
      ((designHeight - fontSize * lineHeight) / 2).clamp(4.0, double.infinity);
  final want = line + pad * 2;
  return want > designHeight ? want : designHeight;
}

/// 单行输入的外壳：高度、内边距、圆角、聚焦细环都从这里出。
///
/// `child` 自己排（通常是 Row：图标 + 输入 + 清除键），壳只负责几何与底色。
class FieldBox extends StatelessWidget {
  FieldBox({
    super.key,
    required this.child,
    this.width,
    this.height = kFieldHeight,
    this.focused = false,
    this.color,
  });

  final Widget child;
  final double? width;
  final double height;
  final bool focused;

  /// 默认取当前主题的嵌入层底色（`Pal.bg3`）；主题是运行时的，所以留 null 在 build 里落值。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    // 壳的高度是「内容说了算」：行盒（字号 × 倍率 × 文本缩放）+ 两份留白。
    // 1× 字号下这个数正好等于 [height]（32），观感不变；放大字号时壳跟着长高，
    // 不再把字压扁、裁掉上下沿。
    final lineBox = MediaQuery.textScalerOf(context).scale(kFieldFontSize) *
        kFieldLineHeight;
    final minH = lineBox + kFieldPadY * 2;
    return Container(
      width: width,
      constraints: BoxConstraints(minHeight: math.max(height, minH)),
      padding: const EdgeInsets.symmetric(horizontal: kFieldPadX),
      decoration: BoxDecoration(
        color: color ?? Pal.bg3,
        borderRadius: BorderRadius.circular(Radii.field),
        border: focused
            ? Border.all(color: Pal.accentLine, width: Strokes.hairline)
            : null,
      ),
      child: child,
    );
  }
}

/// 输入文字的墨迹校正量（px，负=上移）。
///
/// 中文字形的墨迹在行盒里重心偏下：量出来的墨迹包围盒中心比壳的几何中线低
/// 4.5px（12px 字、32 高壳）。几何居中只保证「行盒居中」，不保证「墨迹居中」，
/// 所以这里按**实测量**做一次光学校正：只挪文字本身（连光标/选区一起），壳与
/// 图标都不动。取 -4.0 是因为 placeholder（墨迹 11 行）与已输入中文（12 行）
/// 差 1 行，取中间值让两种内容都落在 ±0.5px 以内。
/// 字或字号一改，重跑 `test\measure_ink.ps1` 拿新值，别凭手感改这个数。
const double kFieldInkShift = -4.0;

/// 单行输入本体：没有自己的上下 padding，行盒由对齐落在壳的中线上。
class FieldInput extends StatelessWidget {
  const FieldInput({
    super.key,
    required this.controller,
    this.focusNode,
    this.hint,
    this.style,
    this.hintStyle,
    this.onChanged,
    this.onSubmitted,
    this.cursorColor,
    this.keyboardType,
    this.fontSize = kFieldFontSize,
    this.autofocus = false,
    this.readOnly = false,
    this.onTapOutside,
    this.inkShift = kFieldInkShift,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String? hint;
  final TextStyle? style;
  final TextStyle? hintStyle;
  final void Function(String)? onChanged;
  final void Function(String)? onSubmitted;
  final Color? cursorColor;
  final TextInputType? keyboardType;

  /// 字号（默认搜索框档）。表格活动编辑用格内 11.5，避免进编辑跳字号；
  /// 行盒/墨迹校正按此比例缩放，口径仍只有这一份（2027-01-01）。
  final double fontSize;
  final bool autofocus;
  final bool readOnly;
  final void Function(PointerDownEvent)? onTapOutside;

  /// 墨迹校正量，逐控件量（规范：不许一刀切套用）。
  /// 默认值只属于 32 高搜索壳；表格活动编辑行高 40、字号 11.5，
  /// 实测墨迹中心偏上正好一个校正量（2027-01-01 业主截图+云端量墨迹
  /// -4.0px），该上下文传 0，字形中心与格中线重合。
  final double inkShift;

  @override
  Widget build(BuildContext context) {
    // 行盒与墨迹校正都跟字号一起放大：行盒由 kFieldFontSize 的**实际**缩放后
    // 尺寸算出，校正量按同一个比例线性放大（墨迹偏移是字体的几何属性，正比于
    // 字号）。字被放大而这两个数不动，就是「搜索框上下裁字」的成因。
    final scaledFont = MediaQuery.textScalerOf(context).scale(fontSize);
    final ratio = scaledFont / kFieldFontSize;
    TextStyle metrics(TextStyle? base) => (base ?? Tx.dim).copyWith(
          fontSize: fontSize,
          height: kFieldLineHeight,
          leadingDistribution: TextLeadingDistribution.even,
        );
    return SizedBox(
      // 把输入框的高度钉成「一行」：Material 的 InputDecorator 在拿到更高
      // 的容器时会按自己的规则往上堆内边距（实测字被压到壳的下半截），
      // 给它一个正好等于行盒的高度，再由外层 Row 居中，字才谈得上「居中」。
      height: scaledFont * kFieldLineHeight,
      child: Transform.translate(
        // 光学校正：见 [kFieldInkShift]（按墨迹包围盒实测，不靠手感）。
        offset: Offset(0, inkShift * ratio),
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          keyboardType: keyboardType,
          autofocus: autofocus,
          readOnly: readOnly,
          onTapOutside: onTapOutside,
          cursorColor: cursorColor ?? Pal.accent,
          // 内容高度由行盒决定，剩下的高度交给对齐（见 [FieldBox] 的说明）。
          textAlignVertical: TextAlignVertical.center,
          // 行盒钉死：不钉的话实际行高由字体度量（中文字体常见 1.34em）说了算，
          // 壳里剩下的余量就全堆在字的一侧。forceStrutHeight + even 让行盒严格
          // 等于 1.2em、多出来的行距上下均分，剩下的偏差再交给墨迹校正。
          strutStyle: StrutStyle(
            fontSize: fontSize,
            height: kFieldLineHeight,
            forceStrutHeight: true,
            leadingDistribution: TextLeadingDistribution.even,
          ),
          style: metrics(style).copyWith(color: style?.color ?? Pal.text),
          decoration: InputDecoration(
            // 关键：去掉 Material 默认的 8/8 上下内边距，否则文字会被它顶偏。
            isCollapsed: true,
            border: InputBorder.none,
            hintText: hint,
            hintStyle: metrics(hintStyle)
                .copyWith(color: hintStyle?.color ?? Pal.text4),
          ),
        ),
      ),
    );
  }
}

/// 界面上的「解释」入口：一颗自绘的圆形 i，点开弹一小块说明。
///
/// 弹出菜单里每一项的样式：悬停面圆角（[Radii.control]），不贴满整行。
///
/// `MenuItemButton` 没有主题入口，Material 默认给方形悬停——浮层本身是
/// [Radii.sheet] 圆角，里面悬停出一块直角色块就是两套形状打架。凡是
/// `MenuAnchor` 里的 `MenuItemButton` 都带上这个 style；浮层容器与
/// 对话框 / 按钮的圆角在 theme.dart 的主题层收口。规则见
/// docs/设计系统.md §7。
ButtonStyle menuItemStyle() => ButtonStyle(
      shape: const WidgetStatePropertyAll(RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(Radii.control)))),
      overlayColor: WidgetStatePropertyAll(Pal.veilHover),
    );

/// 弹出菜单的统一美化水平（2026-12-29 业主定，以标题栏菜单为标杆）：
/// 浮层 bg3 + 12 圆角 + Pal.line 描边 + 6 内边距；每项图标放 26px
/// 小圆角底块里对齐成列，文字 13px，右侧可跟一句 11px 小字说明去向；
/// 分组之间细线分隔，危险项用危险色。所有弹出菜单走这一套
/// （[appMenuStyle] / [appMenuItem] / [appMenuDivider]），不再各写各的。
/// 面板型浮层（筛选/关注度/任务/类型/目录树）不是菜单项列表，
/// 只统一浮层描边与圆角，内部排布保持各自的。
MenuStyle appMenuStyle({double? minWidth}) => MenuStyle(
      backgroundColor: WidgetStatePropertyAll(Pal.bg3),
      elevation: const WidgetStatePropertyAll(24),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.sheet),
          side: BorderSide(color: Pal.line),
        ),
      ),
      padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(vertical: 6, horizontal: 6)),
      minimumSize:
          minWidth == null ? null : WidgetStatePropertyAll(Size(minWidth, 0)),
    );

/// 菜单落点横坐标钳制（2026-12-29 业主定：下拉菜单弹出时要知道
/// 自己的位置）。[desiredX] 是想放的左缘，[menuWidth] 菜单宽，
/// [visibleLeft]/[visibleRight] 是当前可见范围（窗口内坐标；窗口探出
/// 屏幕时可见范围比窗口窄，标题栏菜单按屏幕工作区算）。菜单整体
/// 钳进可见范围、两侧各退 [margin]；可见范围比菜单还窄时贴左界，
/// 至少左半边可读可点，不许死守锚点居中把一半推出屏幕外。
double clampMenuX({
  required double desiredX,
  required double menuWidth,
  required double visibleLeft,
  required double visibleRight,
  double margin = 8,
}) {
  final lo = visibleLeft + margin;
  final hi = visibleRight - margin - menuWidth;
  if (hi <= lo) return lo;
  return desiredX.clamp(lo, hi);
}

/// 菜单分组线：左右各退 8，与图标底块左缘对齐。
Widget appMenuDivider() => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: Divider(height: 1, color: Pal.line),
    );

/// 菜单小节标题（排序方式/分组方式这类）。左缘与菜单项图标底块对齐
/// （浮层内边距 6 + 这里 10 = 菜单项 6 + 10），下距大于标题自身行高
/// 的一半，标题与首项不贴。
Widget appMenuHeader(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      child: Text(label, style: Tx.faint.copyWith(letterSpacing: 1.4)),
    );

/// 一行菜单项。[checked] 表示当前选中（选项型菜单）：底块染 accentSoft、
/// 图标与文字提亮、右侧打勾。[hint] 是右侧小字说明（去向/数量）。
/// [trailing] 给需要自带控件的行（曲目行的打开影幕钮）留的口，
/// 给了就不用 [hint]/勾。
Widget appMenuItem({
  required IconData icon,
  required String label,
  String? hint,
  String? subtitle,
  bool danger = false,
  bool checked = false,
  double? width,
  Widget? trailing,
  VoidCallback? onPressed,
}) {
  final fg = danger ? Pal.danger : (checked ? Pal.text : Pal.text2);
  // 双行项（带 subtitle）比单行疏一档：单行 38 高是排序菜单的密度，
  // 双行内容约 34 高还塞 38 就是贴。双行 52 高、上下各退 9，
  // 行与行之间靠内边距分开，不另加分隔线。
  final twoLine = subtitle != null;
  return MenuItemButton(
    style: menuItemStyle().copyWith(
      padding: WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 10, vertical: twoLine ? 9 : 5)),
      minimumSize: WidgetStatePropertyAll(Size(width ?? 0, twoLine ? 52 : 38)),
      textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 13, color: fg)),
    ),
    leadingIcon: Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color:
            danger ? Pal.dangerSurface : (checked ? Pal.accentSoft : Pal.bg2),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Icon(icon,
          size: 15,
          color: danger ? Pal.danger : (checked ? Pal.accent : Pal.text3)),
    ),
    trailingIcon: trailing ??
        (hint != null
            ? Text(hint, style: TextStyle(fontSize: 11, color: Pal.text4))
            : (checked
                ? Icon(Icons.check, size: 14, color: Pal.accent)
                : null)),
    onPressed: onPressed,
    child: subtitle == null
        ? Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(height: 1.25)),
              const SizedBox(height: 3),
              Text(subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      TextStyle(fontSize: 11, color: Pal.text4, height: 1.35)),
            ],
          ),
  );
}

/// 为什么不用 Material 的 info 图标：那个图标在 12–14px 下有很重的填充感，
/// 一屏放几颗就像一排小喇叭；这里的口径是「解释是提示，不是控件」。所以
/// 自己画：1.2 描边的圆 + 衬线小写 i（一个点、一根竖笔、一道底衬线），
/// 常态 Pal.text4，悬停 Pal.text2。
///
/// 交互：点开/点关，点外面自动关（MenuAnchor 自带）。浮层宽度上限见
/// [OverlayStyle.infoMaxWidth]，再宽就读不成一行一句了。
class InfoDot extends StatefulWidget {
  const InfoDot({super.key, required this.text, this.size = Chrome.infoDot});
  final String text;
  final double size;

  @override
  State<InfoDot> createState() => _InfoDotState();
}

class _InfoDotState extends State<InfoDot> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: [
        ConstrainedBox(
          constraints:
              const BoxConstraints(maxWidth: OverlayStyle.infoMaxWidth),
          child: Padding(
            padding: const EdgeInsets.all(Insets.md),
            child: Text(
              widget.text,
              style: Tx.body2
                  .copyWith(color: Pal.text2, fontSize: 12, height: 1.5),
            ),
          ),
        ),
      ],
      // 14px 是硬约束，任何父级都不能改它。
      //
      // 以前这里只有 `CustomPaint(size:)`：那只是「首选尺寸」，父级一旦给出
      // 紧约束（例如列里 `crossAxisAlignment: stretch`），画布就会被拉成
      // 一条 200×14 的长条，而画笔按 `size.width / 2` 算半径，于是画出一个
      // 巨大的圆弧——侧栏里那个「巨型 i」就是这么来的。
      // 两层保险：外层 UnconstrainedBox + SizedBox 保证布局拿到的就是 14×14；
      // 画笔再按 min(宽, 高) 算半径，即使将来又被拉长也不会画出巨圆。
      builder: (context, controller, _) => UnconstrainedBox(
        alignment: Alignment.centerLeft,
        child: SizedBox.square(
          dimension: widget.size,
          // 命中区按 Chrome.infoDotHit 放大，视觉与布局仍是 14：
          // 用透明 padding 撑到 24 会把每一行标题行都撑高 7px。
          child: _HitExpand(
            target: Chrome.infoDotHit,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _hover = true),
              onExit: (_) => setState(() => _hover = false),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () =>
                    controller.isOpen ? controller.close() : controller.open(),
                child: CustomPaint(
                  painter: _InfoDotPainter(_hover ? Pal.text2 : Pal.text4),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 保持布局尺寸不变、只把命中区放大到 [target] 的包装。
///
/// 做法是重写 `hitTest`：指针落在中心 ±(target − 框宽)/2 的方形范围内都算
/// 命中，位置再夹回框内交给子节点（内部的 GestureDetector 不必知道自己被
/// 放大了）。父级 Row/Flex 的 `hitTestChildren` 不会先判断子节点边界，
/// 所以框外这 5px 真的能收到事件。
class _HitExpand extends SingleChildRenderObjectWidget {
  const _HitExpand({required this.target, required Widget super.child});
  final double target;

  @override
  _RenderHitExpand createRenderObject(BuildContext context) =>
      _RenderHitExpand(target);

  @override
  void updateRenderObject(
          BuildContext context, _RenderHitExpand renderObject) =>
      renderObject.target = target;
}

class _RenderHitExpand extends RenderProxyBox {
  _RenderHitExpand(this._target);
  double _target;

  set target(double v) {
    if (v == _target) return;
    _target = v;
    markNeedsLayout();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final pad = math.max(0.0, (_target - size.width) / 2);
    if (position.dx < -pad ||
        position.dy < -pad ||
        position.dx > size.width + pad ||
        position.dy > size.height + pad) {
      return false;
    }
    final clamped = Offset(
      position.dx.clamp(0.0, math.max(0.0, size.width - 0.01)),
      position.dy.clamp(0.0, math.max(0.0, size.height - 0.01)),
    );
    return hitTestChildren(result, position: clamped);
  }
}

class _InfoDotPainter extends CustomPainter {
  const _InfoDotPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // 半径只认短边：盒子里就算被拉成 200×14，也只画一个 14px 的圆，
    // 不画 200px 的巨弧。
    final side = math.min(size.width, size.height);
    final center = size.center(Offset.zero);
    final r = side / 2;
    canvas.drawCircle(
      center,
      r - 0.75,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    // 点：字母 i 的上点
    canvas.drawCircle(
      Offset(center.dx, center.dy - r * 0.42),
      0.9,
      Paint()..color = color,
    );
    // 竖笔 + 底衬线：衬线的意思是「这是字，不是图标」
    final stroke = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.3;
    canvas.drawLine(Offset(center.dx, center.dy - r * 0.1),
        Offset(center.dx, center.dy + r * 0.44), stroke);
    canvas.drawLine(
        Offset(center.dx - r * 0.2, center.dy + r * 0.44),
        Offset(center.dx + r * 0.2, center.dy + r * 0.44),
        stroke..strokeWidth = 1.0);
  }

  @override
  bool shouldRepaint(_InfoDotPainter oldDelegate) => oldDelegate.color != color;
}
