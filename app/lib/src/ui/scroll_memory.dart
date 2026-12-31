import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show
        DragStartBehavior,
        GestureBinding,
        PointerDeviceKind,
        PointerDownEvent,
        PointerMoveEvent,
        PointerScrollEvent,
        PointerUpEvent,
        kPrimaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderBox, ScrollDirection;
import 'package:flutter/scheduler.dart';

import '../library.dart';
import '../perf.dart';
import '../perf/tasks.dart';
import '../design/tokens.dart';
import '../theme.dart';
import '../thumbs.dart';
import '../plat/trace.dart';
import 'gallery/time_ticks.dart';
import 'thumb_pace.dart';

/// 回归脚本用的滚动手柄：由当前挂载的 [ScrollMemory] 注册。
void Function(double dy)? debugScrollJump;

/// 回归脚本用的「滚轮跟手」探针：由当前挂载的 [ScrollMemory] 注册。
///
/// 系统级注入滚轮（PostMessage / SendInput）在 Impeller 下拿不到，
/// 但**框架内合成** `PointerScrollEvent` 走的是同一条命中测试 →
/// PointerSignalResolver → `ScrollPosition.pointerScroll` 路径，
/// 延迟与位移都是真值，可以拿来判「加载图片时滚轮还跟不跟手」。
void Function(int count)? debugWheelPump;

/// 回归脚本用的「甩一下滚轮」探针：同一帧内连发 [count] 格。
void Function(int count)? debugWheelFlick;

/// 回归脚本用的「拖滚动条」探针：模拟 [segments] 段连续短拖。
///
/// 连续多次拖拽是这次要保的手感：每段都由一次按下、若干次移动、一次松手
/// 组成，逐次记录「移动发出 → 这一帧画完」的延迟与视口实际位移。它走的是
/// 真实命中测试 → 手势识别 → seekSoon 路径，量的不是模拟出来的数字。
void Function(int segments)? debugScrubDrag;

/// 全站不要系统滚动条：网页里那条灰条既不跟主题走，也不记录位置。
/// 只保留滚动手势，竖条由 [SlimScrollbar] 自己画。
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Widget buildScrollbar(
          BuildContext context, Widget child, ScrollableDetails details) =>
      child;
}

/// 滚轮滚动控制器：即时响应优先（2026-12-29 业主定）。
///
/// 第一版把每格 120px 全程 170ms easeOut 滑过去，手感是缓进缓出、
/// 跟拖滚动条混在一起、混乱操作（连滚、反向、滚完立刻拖条）时
/// 视口还在追旧目标，不能即时响应。现在每格位移 75% 当帧落地，
/// 只剩 25% 用 70ms 短惯性收尾；连滚逐格即时累积，反向滚或拖
/// 滚动条立刻作废未走完的余量，绝不和用户抢。触控板小位移
/// （<40px）本身连续，直达。
class SmoothWheelScrollController extends ScrollController {
  SmoothWheelScrollController({super.initialScrollOffset});

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics,
      ScrollContext context, ScrollPosition? oldPosition) {
    return _SmoothWheelPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

class _SmoothWheelPosition extends ScrollPositionWithSingleContext {
  _SmoothWheelPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  double? _wheelTarget;

  @override
  void pointerScroll(double delta) {
    // 与 progressive（渐进补批）无关：曾把 smooth 绑在 progressive 上，
    // 文件视图 progressive:false 导致滚轮逻辑从未生效（2026-12-29 实测）。
    // 这里无条件走新物理，热重载后旧 position 对象也立刻吃到。
    if (delta.abs() < 40 && _wheelTarget == null) {
      // 触控板本身连续、无余量在飞时直达，不加任何延迟。
      super.pointerScroll(delta);
      return;
    }
    // 目标累积记账（含反向：下滚一格再上滚一格净位移为零，
    // 不许因作废余量丢账）；即时位移朝新目标当帧走大半，
    // 混乱操作下视口立刻跟着手变向，不追旧方向。
    final base = _wheelTarget ?? pixels;
    final target =
        (base + delta).clamp(minScrollExtent, maxScrollExtent).toDouble();
    _wheelTarget = target;
    // 75% 当帧落地（即时响应），25% 短惯性收尾。
    final instant = (pixels + (target - pixels) * 0.75)
        .clamp(minScrollExtent, maxScrollExtent)
        .toDouble();
    if ((target - instant).abs() < 0.5) {
      jumpTo(target);
      return;
    }
    // setPixels 要求当前活动 isScrolling：先起短惯性活动，
    // 再把即时位移落地，动画从 instant 继续收到 target。
    beginActivity(DrivenScrollActivity(
      this,
      from: instant,
      to: target,
      duration: const Duration(milliseconds: 70),
      curve: Curves.easeOutCubic,
      vsync: context.vsync,
    ));
    if ((instant - pixels).abs() >= 0.5) {
      setPixels(instant);
    }
  }

  @override
  void jumpTo(double value) {
    _wheelTarget = null;
    super.jumpTo(value);
  }

  @override
  void beginActivity(ScrollActivity? newActivity) {
    // 拖拽/惯性等非滚轮动画接管时，旧滚轮目标作废，不和用户抢。
    if (newActivity is! DrivenScrollActivity) _wheelTarget = null;
    super.beginActivity(newActivity);
  }
}

/// 会记位置的滚动容器。
///
/// 之前的问题：`filtered()` 换 key 就清空结果 → `GalleryView` 用骨架屏替换
/// 整棵滚动视图 → `ScrollPosition` 被销毁 → 数据回来从 0 开始，看起来就是
/// 「滚到一半突然弹回顶端」。这里做两件事：
///   1. 控制器在页面内保留，偏移量按「页面 × 视图」写进 localStorage；
///   2. 自己画一条细滚动条，可拖、可点轨道，不依赖浏览器默认实现。
class ScrollMemory extends StatefulWidget {
  const ScrollMemory({
    super.key,
    required this.lib,
    required this.builder,
    this.rightInset = 0,
    this.bottomInset = 0,
    this.progressive = true,
    this.bar = true,
    this.timeTicks = false,
  });

  final Library lib;
  final Widget Function(BuildContext context, ScrollController controller)
      builder;

  /// 轨道距右边的距离（信息面板打开时可以让开）；轨道本身在视口外。
  final double rightInset;
  final double bottomInset;

  /// 是否由这里画竖向滚动条。
  ///
  /// 表格视图自己带一条：它的滚动条装在表格外框右侧的窄槽里，和外框一起
  /// 定位。这里再画一条 24px 的轨道就会压在表格最右那列上，指针先被轨道
  /// 截走，视觉上也是两条竖条并排。
  final bool bar;

  /// 滚动到底是否继续展开下一批（渐进载入）。
  ///
  /// 只对文件视图（瀑布流/网格/时间轴/文件夹/列表）成立：那边一屏可能对应
  /// 上万张卡，分批进内存是真省。智能首页与内容集合页是「模块墙 / 封面墙」，
  /// 内容量本来就小且自成一体，接上这套会变成滚到底莫名其妙多出一批，
  /// 还会弹出「正在载入下一批」的回执，所以那两个页面显式传 false。
  final bool progressive;

  /// 是否在滚动条上画时间轴年份刻度与日期气泡。只属于文件视图：
  /// PDF、文稿、设置、首页的滚动条滚的不是时间，画上去是串台。
  final bool timeTicks;

  @override
  State<ScrollMemory> createState() => _ScrollMemoryState();
}

class _ScrollMemoryState extends State<ScrollMemory> {
  late String _slot;
  late ScrollController _controller;

  /// 滚动条此刻是不是「被指着/被拖着」：横向位置线要跟着变粗、变亮。
  /// 只放在这里当一条线，不参与滚动换算。
  final ValueNotifier<bool> _sbHot = ValueNotifier<bool>(false);
  /// 正在拖滑块（和「只是指着」分开）：那条横线的粗细要分 3/4/6 三档。
  final ValueNotifier<bool> _sbDrag = ValueNotifier<bool>(false);
  double _restore = 0;
  bool _restored = false;
  late int _resetTick;

  /// 恢复过程中会多次 jump，不能把中间位置写回存档，否则下次就记错了。
  bool _restoring = false;
  DateTime _ignoreWritesUntil = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _slot = widget.lib.scrollKey;
    _restore = widget.lib.scrollOffsetOf(_slot);
    _restoring = _restore > 0;
    // 冷启动就落在深位置：先压住出图节奏，别让第一屏几十张卡同时上传纹理。
    if (_restore > 2400) ThumbPace.slow(const Duration(milliseconds: 1400));
    _resetTick = widget.lib.scrollResetTick;
    _controller = SmoothWheelScrollController(
        initialScrollOffset: _restore);
    _controller.addListener(_onScroll);
    // 回归脚本要能把列表滚到指定位置（注入滚轮事件在 Impeller 下不可靠）。
    // dy=-1 是哨兵，表示「直接跳到底」，对应命令 `scroll=bottom`。
    //
    // 滚到底是典型的「深位置恢复」场景：ViewPort 从 0 一下跳到 maxScrollExtent，
    // VirtualGrid 的 deferred 卡片瞬间被唤醒，ThumbEngine endScroll + 180ms
    // 解禁 visible 队列后，上百张卡会在 1 秒内全部 setState —— Impeller 光栅
    // 线程一次性上传上百张纹理，实测 rasterMax 1000ms+（trace_3.log 22:46:05
    // 那次就是 seg:S2-bottom 里最坏帧）。这里复用 ThumbPace.slow，把滚到底
    // 也纳入慢出图窗口，上百张卡分散在 ~4 秒里每 34ms 放 1 张，rasterMax
    // 降到个位数。
    debugScrollJump = (dy) {
      if (!_controller.hasClients) return;
      final max = _controller.position.maxScrollExtent;
      final isBottom = dy < 0;
      final target = isBottom ? max : dy.clamp(0.0, max);
      if (isBottom) ThumbPace.slow(const Duration(milliseconds: 1400));
      _controller.jumpTo(target);
    };
    debugWheelPump = (count) => unawaited(_wheelPump(count));
    debugWheelFlick = (count) => unawaited(_wheelFlick(count));
    debugScrubDrag = (segments) => unawaited(_scrubDrag(segments));
  }

  @override
  void didUpdateWidget(covariant ScrollMemory old) {
    super.didUpdateWidget(old);
    // 排序换了之类「明确要求回顶」的动作。
    if (_resetTick != widget.lib.scrollResetTick) {
      _resetTick = widget.lib.scrollResetTick;
      _restore = 0;
      _restoring = false;
      _restored = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_controller.hasClients) return;
        if (_controller.offset != 0) _controller.jumpTo(0);
      });
    }
    // 换页面 / 换视图：换槽位，各自记住各自的偏移。
    if (_slot != widget.lib.scrollKey) {
      _pendingWheel = 0;
      _controller.removeListener(_onScroll);
      if (!_restoring) {
        widget.lib.rememberScroll(
            _slot, _controller.hasClients ? _controller.offset : _restore);
      }
      _controller.dispose();
      _slot = widget.lib.scrollKey;
      _restore = widget.lib.scrollOffsetOf(_slot);
      _restoring = _restore > 0;
      _controller = SmoothWheelScrollController(
          initialScrollOffset: _restore)
        ..addListener(_onScroll);
      _restored = false;
    }
  }

  void _onScroll() {
    if (_restoring || !_controller.hasClients) return;
    if (DateTime.now().isBefore(_ignoreWritesUntil)) return;
    widget.lib.rememberScroll(_slot, _controller.offset);
  }

  /// 滚轮顶到底、被 `ScrollPosition` 夹掉的那部分位移。
  ///
  /// `pointerScroll` 会先把 pixels 夹在 maxScrollExtent 之内，多出来的位移
  /// 直接丢弃——内容还没长出来时，这一格滚轮就等于被吞了，用户看到的是
  /// 「滚轮卡住不动」。这里把被吞掉的部分记账，等内容长高再一格格补回去。
  double _pendingWheel = 0;
  bool _draining = false;

  void _drainWheel() {
    if (_draining || _pendingWheel <= 0) return;
    _draining = true;
    final deadline = DateTime.now().add(const Duration(milliseconds: 1500));
    // 整页匹配正常一两秒内落地，真卡住也别无限挂着还账循环。
    final hardStop = DateTime.now().add(const Duration(seconds: 8));
    void pump() {
      if (!mounted || !_controller.hasClients || _pendingWheel <= 0) {
        _pendingWheel = 0;
        _draining = false;
        return;
      }
      final pos = _controller.position;
      // 每帧也补一批：内容长多快，欠下的位移就还多快。
      widget.lib.wheelBurst();
      final room = pos.maxScrollExtent - pos.pixels;
      if (room > 0.5) {
        final take = _pendingWheel < room ? _pendingWheel : room;
        _pendingWheel -= take;
        pos.jumpTo(pos.pixels + take);
        if (_pendingWheel <= 0) {
          _draining = false;
          return;
        }
      }
      if (DateTime.now().isAfter(deadline) && !widget.lib.viewLoading) {
        // 到底了就是到底了：别让补位移的循环一直挂着。但整页匹配还没跑完
        // （`viewLoading`）不算到底——那一轮落地之后范围才会长，欠着的位移
        // 得留着，否则「切页立刻甩一下」就等于被吞了。
        _pendingWheel = 0;
        _draining = false;
        return;
      }
      if (DateTime.now().isAfter(hardStop)) {
        _pendingWheel = 0;
        _draining = false;
        return;
      }
      if (room <= 0.5 && !widget.lib.hasMoreItems && !widget.lib.viewLoading) {
        // 已经没有任何东西可以再长出来了，欠着的位移作废。整库重扫期间
        // （`viewLoading`）不算「没有了」——那一轮回来会带新条目，先挂着。
        if (traceEnabled) {
          traceLog(
              'DRAIN zero: no more items (pending=${_pendingWheel.round()})');
        }
        _pendingWheel = 0;
        _draining = false;
        return;
      }
      if (!SchedulerBinding.instance.hasScheduledFrame) {
        // 分帧展开是 16ms 定时器排的帧，跨过两个定时器之间这一小段可能
        // 一帧都没排；自己排一帧，别让「还账」停在这里。
        SchedulerBinding.instance.scheduleFrame();
      }
      SchedulerBinding.instance.addPostFrameCallback((_) => pump());
    }

    SchedulerBinding.instance.addPostFrameCallback((_) => pump());
  }

  /// 滚轮跟手探针（回归脚本用）。
  ///
  /// 连发 [count] 个滚轮 tick，逐个记录「事件发出 → 这一帧画完」的延迟、
  /// 实际位移、发出时距底部还有多少、以及期间是否在补批。判据只看两件事：
  /// 每个 tick 有没有把视口推动、以及从发轮到画完最长等了多久。
  Future<void> _wheelPump(int count) async {
    if (!_controller.hasClients) {
      traceLog('WHEELBENCH 未就绪：没有滚动客户端');
      return;
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) {
      traceLog('WHEELBENCH 未就绪：拿不到区域');
      return;
    }
    final at =
        box.localToGlobal(Offset(box.size.width * 0.45, box.size.height * 0.5));
    final revs0 = widget.lib.viewBatchSignal.value;
    final started = DateTime.now();
    // 从「已经贴底」起步：这正是用户觉得滚轮卡住的那一刻。
    _controller.jumpTo(_controller.position.maxScrollExtent);
    await SchedulerBinding.instance.endOfFrame;
    var maxLag = 0;
    var worstAt = -1;
    var totalMove = 0.0;
    var missed = 0;
    for (var i = 0; i < count; i++) {
      final before = _controller.offset;
      final extent = _controller.position.maxScrollExtent - before;
      final t0 = DateTime.now();
      GestureBinding.instance.handlePointerEvent(PointerScrollEvent(
        device: 1,
        position: at,
        scrollDelta: const Offset(0, 120),
        kind: PointerDeviceKind.mouse,
      ));
      final drew = await Future.any<bool>([
        SchedulerBinding.instance.endOfFrame.then((_) => true),
        Future<bool>.delayed(const Duration(milliseconds: 600), () => false),
      ]);
      final lag = DateTime.now().difference(t0).inMilliseconds;
      final moved = _controller.offset - before;
      if (moved.abs() < 1) missed++;
      if (lag > maxLag) {
        maxLag = lag;
        worstAt = i;
      }
      totalMove += moved;
      traceLog('WHEEL i=$i lag=$lag drew=$drew moved=${moved.round()}'
          ' extent=${extent.round()} rev=${widget.lib.viewBatchSignal.value}');
      if (i + 1 < count) {
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
    }
    final elapsed = DateTime.now().difference(started).inMilliseconds;
    traceLog('WHEELBENCH n=$count maxLag=$maxLag worst=$worstAt'
        ' total=${totalMove.round()} missed=$missed'
        ' batches=${widget.lib.viewBatchSignal.value - revs0} ms=$elapsed');
  }

  /// 快速连续滚轮（一次「甩」）：同一帧内打入 [count] 格。
  ///
  /// 调用方负责先落到可滚位置；本探针从当前位置起量，不再擅自跳到底部。
  /// 固定总高下每一甩都应产生 |count|×120 的实际位移，旧分页的底部增长豁免
  /// 不再适用于这里。
  ///
  /// [count] 为负表示**向上**甩。贴底时向下甩会被 `ScrollPosition` 合法夹停
  /// （位移 0 不是掉帧也不是滚不动），要量「还在不在跟手」就得反方向甩。
  Future<void> _wheelFlick(int count) async {
    final step = count.isNegative ? -120.0 : 120.0;
    // ScrollMemory 已经 build（debugWheelFlick 已赋值），但子 Scrollable 可能还没
    // attached controller——启动期切视图 / 等页面匹配就会出现这个窗口。最多等
    // 2 秒（两次屏幕刷新），等不到再放弃，让 F6 判定至少有行可抓。
    var waited = 0;
    while (!_controller.hasClients && waited < 2000) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      waited += 100;
      if (!mounted) return;
    }
    if (!_controller.hasClients) {
      traceLog('WHEELFLICK 未就绪：等了 ${waited}ms 还是没有滚动客户端'
          ' n=$count moved=0 want=${count.abs() * 120} ratio=0');
      return;
    }
    // 整页匹配（`viewLoading`）还没落地时，列表本身还没长齐，这一甩量的
    // 不是「触底补批跟不跟手」，而是「页面还没建完」。先等它落地（最多 3s）。
    waited = 0;
    while (widget.lib.viewLoading && waited < 3000) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      waited += 100;
      if (!mounted) return;
    }
    if (waited > 0) traceLog('WHEELFLICK 等页面匹配 ${waited}ms');
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) {
      traceLog('WHEELFLICK 未就绪：拿不到区域');
      return;
    }
    final at =
        box.localToGlobal(Offset(box.size.width * 0.45, box.size.height * 0.5));
    // 从调用方已经落定的位置起甩。固定总高的新虚拟网格没有“触底补批”，
    // 不能再偷偷 jumpTo(maxScrollExtent)，否则每次量的都是底部合法夹停。
    await SchedulerBinding.instance.endOfFrame;
    final before = _controller.offset;
    if (traceEnabled) {
      traceLog('WHEELFLICK 起甩 vis=${widget.lib.filteredLoaded}'
          '/${widget.lib.filteredTotal} loading=${widget.lib.viewLoading}'
          ' pending=${widget.lib.viewPending}'
          ' max=${_controller.position.maxScrollExtent.round()}');
    }
    final t0 = DateTime.now();
    for (var i = 0; i < count.abs(); i++) {
      GestureBinding.instance.handlePointerEvent(PointerScrollEvent(
        device: 1,
        position: at,
        scrollDelta: Offset(0, step),
        kind: PointerDeviceKind.mouse,
      ));
    }
    await SchedulerBinding.instance.endOfFrame;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final moved = _controller.offset - before;
    final want = count.abs() * 120.0;
    if (traceEnabled) {
      traceLog('WHEELFLICK 收尾 vis=${widget.lib.filteredLoaded}'
          '/${widget.lib.filteredTotal} loading=${widget.lib.viewLoading}'
          ' pending=${widget.lib.viewPending}'
          ' max=${_controller.position.maxScrollExtent.round()}'
          ' off=${_controller.offset.round()}');
    }
    traceLog('WHEELFLICK n=$count moved=${moved.round()} want=${want.round()}'
        ' ratio=${(moved.abs() / want).toStringAsFixed(2)}'
        ' lag=${DateTime.now().difference(t0).inMilliseconds}ms');
  }

  /// 「连续多次拖拽滚动条」探针（回归脚本用）。
  ///
  /// 每段 = 一次按下 + 6 次移动 + 一次松手，段间停 80ms 再抓下一段。
  /// 判据：每次移动都要把视口推动（`missed` 不做假），且「移动发出 →
  /// 这一帧画完」的最长延迟（`maxLag`）不能因为后台任务而抬起来。
  ///
  /// 同一时刻只允许跑一份：两路同时拖同一根滚动条时，A 的 `before` 会被 B 的
  /// 跳转抹平，位移记成 0，丢步率凭空变高（现场日志里 seg=0 与 seg=3 的动作在
  /// 同一毫秒交错、off 停在中间不动，既不是贴端点也不是界面卡）。
  static bool _scrubBusy = false;

  Future<void> _scrubDrag(int segments) async {
    if (_scrubBusy) {
      traceLog('SCRUBDRAG 未就绪：上一次还在跑');
      return;
    }
    _scrubBusy = true;
    try {
      await _scrubDragBody(segments);
    } finally {
      _scrubBusy = false;
    }
  }

  Future<void> _scrubDragBody(int segments) async {
    if (!_controller.hasClients) {
      traceLog('SCRUBDRAG 未就绪：没有滚动客户端');
      return;
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) {
      traceLog('SCRUBDRAG 未就绪：拿不到区域');
      return;
    }
    final origin = box.localToGlobal(Offset.zero);
    final x = origin.dx + box.size.width - widget.rightInset - 14;
    final top = origin.dy + 24;
    final bottom = origin.dy + box.size.height - widget.bottomInset - 24;
    if (bottom <= top) {
      traceLog('SCRUBDRAG 未就绪：滚动条太短');
      return;
    }
    // 从中间起步：上下都留出拖动空间，别一按就贴到端点。
    _controller.jumpTo(_controller.position.maxScrollExtent * 0.5);
    await SchedulerBinding.instance.endOfFrame;
    final decode0 = ThumbEngine.decodeStarts;
    var maxLag = 0;
    var worst = -1;
    var missed = 0;
    var moves = 0;
    var totalMove = 0.0;
    final started = DateTime.now();
    for (var seg = 0; seg < segments; seg++) {
      final pointer = seg + 1;
      final startY = top + (bottom - top) * (seg.isEven ? 0.32 : 0.62);
      GestureBinding.instance.handlePointerEvent(PointerDownEvent(
        pointer: pointer,
        position: Offset(x, startY),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
      ));
      for (var i = 1; i <= 6; i++) {
        final before = _controller.offset;
        final at = Offset(x, startY + i * 18.0);
        final t0 = DateTime.now();
        GestureBinding.instance.handlePointerEvent(PointerMoveEvent(
          pointer: pointer,
          position: at,
          delta: const Offset(0, 18),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        ));
        final drew = await Future.any<bool>([
          SchedulerBinding.instance.endOfFrame.then((_) => true),
          Future<bool>.delayed(const Duration(milliseconds: 600), () => false),
        ]);
        final lag = DateTime.now().difference(t0).inMilliseconds;
        final moved = _controller.offset - before;
        moves++;
        totalMove += moved.abs();
        if (moved.abs() < 1) missed++;
        if (lag > maxLag) {
          maxLag = lag;
          worst = moves;
        }
        if (traceEnabled) {
          traceLog('SCRUBDRAG seg=$seg i=$i lag=$lag drew=$drew'
              ' moved=${moved.round()}'
              ' hand=${TaskScheduler.instance.interacting ? 1 : 0}');
          // 位移为 0 的那一步单独留证：位置是不是已经贴在端点（夹停），还是
          // 发了目标却没落地。丢步率要怎么算，得看这两个数才说得清。
          if (moved.abs() < 1) {
            final p = _controller.position;
            traceLog('SCRUBMISS seg=$seg i=$i'
                ' off=${p.pixels.round()}'
                ' max=${p.maxScrollExtent.round()}'
                ' min=${p.minScrollExtent.round()}'
                ' hand=${TaskScheduler.instance.interacting ? 1 : 0}');
          }
        }
        if (i < 6) {
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
      }
      GestureBinding.instance.handlePointerEvent(PointerUpEvent(
        pointer: pointer,
        position: Offset(x, startY + 6 * 18.0),
        kind: PointerDeviceKind.mouse,
      ));
      await SchedulerBinding.instance.endOfFrame;
      // 段间停顿模拟「松手、再抓一次」——连续拖拽正是在这里最容易掉链子。
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    traceLog('SCRUBDRAG n=$segments moves=$moves maxLag=$maxLag worst=$worst'
        ' missed=$missed moved=${totalMove.round()}'
        ' decode=$decode0..${ThumbEngine.decodeStarts}'
        ' ms=${DateTime.now().difference(started).inMilliseconds}');
  }

  @override
  void dispose() {
    widget.lib.flushScroll();
    if (debugWheelPump != null) debugWheelPump = null;
    if (debugScrubDrag != null) debugScrubDrag = null;
    _controller.removeListener(_onScroll);
    _controller.dispose();
    _sbHot.dispose();
    _sbDrag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleRestore();
    return Listener(
      // 「已经贴在底部、滚轮继续往下」的唯一可靠入口。
      // 这时 pointerScroll 的目标位置等于当前位置，Flutter 静默返回，
      // ScrollUpdate / Overscroll 通知一个都不发；只有原始的滚轮信号
      // （PointerScrollEvent，中键自动滚动在浏览器里也走这里）能抓到。
      // 拖滚动条是 jumpTo，不产生指针信号，所以「拖滚动条永不展开」不受影响。
      onPointerSignal: (e) {
        if (!widget.progressive || e is! PointerScrollEvent) return;
        if (e.scrollDelta.dy <= 0 || !_controller.hasClients) return;
        final pos = _controller.position;
        if (pos.extentAfter >= 900) return;
        // 内容不够了：先同步把下一段推出来，再处理这一格被夹掉的位移。
        widget.lib.wheelBurst();
        if (pos.extentAfter <= 1) {
          _pendingWheel += e.scrollDelta.dy;
          _drainWheel();
        }
      },
      // 滚动条在视口外（2026-12-28 业主定）：滑轨占独立轨道区与内容
      // 并排布局，内容视口不含轨道、不被压、不靠内容内边距让位。
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  // 用户自己动手了：立刻放弃“补位置”，绝不和用户抢。
                  // 只认有方向的滚动——程序 jumpTo 结束时补发的 idle 通知不算。
                  child: NotificationListener<UserScrollNotification>(
                    onNotification: (n) {
                      if (n.direction != ScrollDirection.idle) {
                        _restoring = false;
                        _restored = true;
                        // 用户真的在滚（滚轮 / 按住内容拖）：后台档、索引构视图、
                        // 缩略图入场一起让路。程序化 jumpTo 的方向是 idle，不进这里。
                        TaskScheduler.instance.noteInteraction();
                      }
                      return false;
                    },
                    child: widget.builder(context, _controller),
                  ),
                ),
                // 「又载入了一批」的可见回执，浮在列表底部中央。
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: widget.bottomInset + 40,
                  // 恢复滚动位置时后台也在成批补内容，那不是用户动作，别弹提示。
                  child: IgnorePointer(
                    child: BatchNotice(
                      lib: widget.lib,
                      active: () => widget.progressive && !_restoring,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 竖向滚动指示自适应（scrollBarForm）：滚动杆形态画位置线
          // （24px 独立轨道内纯白横线，粗细 3/4/6），经典形态由
          // SlimScrollbar 画比例滑块。只画不吃指针——指针交互由
          // SlimScrollbar 接。轨道在视口外，右缘留 2px。
          if (widget.bar)
            Padding(
              padding: EdgeInsets.only(
                  right: widget.rightInset + 2, bottom: widget.bottomInset),
              child: SizedBox(
                width: 24,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ScrollLineIndicator(
                          controller: _controller,
                          hot: _sbHot,
                          drag: _sbDrag,
                        ),
                      ),
                    ),
                    Positioned.fill(
                      // 整个命中区 24px：可点、可拖、可滚轮的区域，不只是把线画粗。
                      child: SlimScrollbar(
                        controller: _controller,
                        hot: _sbHot,
                        drag: _sbDrag,
                        timeTicks: widget.timeTicks,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 内容刚到位时，把位置补回去。只在「本槽位第一次有内容」时做一次，
  /// 之后完全交给控制器，避免和用户抢滚动。
  ///
  /// 深位置需要配合增量载入：列表首屏只铺 120 条，直接跳到第 9000px 会被
  /// 夹到当前底部。这里先按需 loadMore，够了再跳，用户回到页面仍在原位。
  void _scheduleRestore() {
    if (_restored || _restore <= 0) return;
    _restored = true;
    final target = _restore;
    var tries = 0;
    var stable = 0;

    void finish() {
      _restoring = false;
      // 刚跳完的一瞬间布局还会夹一次位置，别把夹过的值当作用户选择记下来。
      _ignoreWritesUntil =
          DateTime.now().add(const Duration(milliseconds: 600));
      // 落到深位置之后那一屏是「整屏同时要图」。这一刻最容易把纹理上传
      // 挤成尖峰（驱动崩溃就是这条路径），所以先进入慢出图窗口。
      if (target > 2400) ThumbPace.slow(const Duration(milliseconds: 900));
      if (traceEnabled) traceLog('RESTORE done tries=$tries target=$target');
    }

    void step() {
      if (!mounted) {
        _restoring = false;
        return;
      }
      if (!_controller.hasClients) {
        if (tries++ < 40) {
          Future<void>.delayed(const Duration(milliseconds: 120), step);
        } else {
          _restored = false;
          finish();
        }
        return;
      }
      final pos = _controller.position;
      final max = pos.maxScrollExtent;
      // jumpTo 会先把 pixels 设成目标值，真正可滚的长度要等下一次布局，
      // 所以必须「像素到位 + 内容够长」连续两拍成立才算恢复完成。
      if (pos.pixels + 1 >= target && max + 1 >= target) {
        if (++stable >= 2) {
          finish();
          return;
        }
      } else {
        stable = 0;
      }
      if (tries++ > 160) {
        finish();
        return;
      }
      // 恢复策略：**先把内容补够，再一次跳到位**。
      //
      // 以前是每有一点点新内容就 `jumpTo(min(target, max))`：要回 148498px
      // 就得沿途跳二十多次，而每一次跳完，视口都在"半新半旧"的布局里重建
      // 一整屏卡片（含 RepaintBoundary/阴影/圆角裁剪）。实测这条路 3 次里
      // 崩 2–3 次（0xC0000005，stderr 只有 Impeller 的 16x0 噪声，不指向真凶）。
      // 改成只在长度真够的时候跳一次，中间只负责 loadMore，重建次数从
      // 二十几次降到 1 次。
      var canJump = max + 1 >= target;
      if (!canJump &&
          widget.progressive &&
          !widget.lib.viewLoading &&
          widget.lib.hasMoreItems) {
        // 首屏只铺 120 条，深位置要靠增量载入把内容补出来。
        widget.lib.loadMoreItems();
      } else if (!canJump) {
        // 内容长不动了（到底 / 不能再展开）：贴在能到的位置收工。
        if (max > pos.pixels + 1) _controller.jumpTo(max);
        finish();
        return;
      }
      if (canJump && pos.pixels + 1 < target) {
        _controller.jumpTo(target);
      }
      if (traceEnabled && tries % 10 == 0) {
        traceLog('RESTORE t=$tries px=${pos.pixels.round()} max=${max.round()}'
            ' target=${target.round()}');
      }
      Future<void>.delayed(const Duration(milliseconds: 220), step);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => step());
  }
}

/// 临界阻尼弹簧的解析积分。与显式 Euler 不同，任意正 dt 都不会数值发散。
/// 返回值仍是「相对目标的位移」和速度，调用方自行加回目标位置。
({double displacement, double velocity}) criticallyDampedSpringStep({
  required double displacement,
  required double velocity,
  required double omega,
  required double dt,
}) {
  if (dt <= 0) return (displacement: displacement, velocity: velocity);
  final decay = math.exp(-omega * dt);
  final coefficient = velocity + omega * displacement;
  return (
    displacement: (displacement + coefficient * dt) * decay,
    velocity: (velocity - coefficient * omega * dt) * decay,
  );
}

/// 滚动杆的基准粗细（静止档）。悬停 4 / 拖动 6 只是反馈档。
const double kScrollRodHeight = 3.0;

/// 经典滑块的基准宽度（静止档）。悬停 7 / 拖动 8 只是反馈档，
/// 自适应判据只认这个基准值，免得指针一悬停形态就翻面。
const double kScrollThumbWidth = 6.0;

/// 滚动条的两种形态（2026-12-28 业主定，滑轨组件层统一判，各视图自动生效）。
enum ScrollBarForm {
  /// 经典滚动条：滑块长度按 轨道 × 视口 ÷ 内容总高 的比例画。
  classic,

  /// 滚动杆：比例滑块长已不大于自身宽度（成圆形/方形），改画位置线只报进度。
  rod,
}

/// 自适应判据（2026-12-28 业主放宽）：比例滑块长
///   轨道 × 视口 ÷ 内容总高
/// 一旦 ≤ 滑块自身宽度，滑块就成圆形/方形，失去承载「视口相对于
/// 容器高度比例」的作用，改用滚动杆（位置线）；大于宽度才经典滚动条。
/// 恰好相等（正方形/正圆）归滚动杆。横向同理，三个量换成宽度。
/// 内容不满一屏 / 尺寸无效时归经典（那种情况根本不画滚动条，形态无所谓）。
ScrollBarForm scrollBarForm({
  required double contentExtent,
  required double viewportExtent,
  required double trackExtent,
  double thumbWidth = kScrollThumbWidth,
}) {
  if (contentExtent <= 0 ||
      viewportExtent <= 0 ||
      trackExtent <= 0 ||
      thumbWidth <= 0) {
    return ScrollBarForm.classic;
  }
  final thumb = trackExtent * viewportExtent / contentExtent;
  return thumb <= thumbWidth ? ScrollBarForm.rod : ScrollBarForm.classic;
}

/// 经典形态的比例滑块长：轨道 × 视口 ÷ 内容总高，不设下限撑大——
/// 撑大就不再是比例，用户会误读内容量。判据保证经典形态下它长于自身宽度。
double scrollThumbExtent({
  required double contentExtent,
  required double viewportExtent,
  required double trackExtent,
}) {
  if (contentExtent <= 0 || viewportExtent <= 0 || trackExtent <= 0) {
    return 0;
  }
  return (trackExtent * viewportExtent / contentExtent)
      .clamp(0.0, trackExtent);
}

/// 自绘细滚动条：静止时隐去，滚动或悬停时出现，可拖拽、可点轨道。
///
/// 竖向滚动杆形态的滚动指示：右缘那条可拖拽轨道「里面」的一条横线。
/// 经典形态不画这条线，改由 [SlimScrollbar] 画比例滑块（见 [scrollBarForm]）。
///
/// 为什么要一条横线而不是竖条：竖条会读成「第二根滚动条」，和轨道本身重复；
/// 一条横线读起来是「进度游标」，Windows「照片」也是这个语言。
/// 这条线只表达一件事——现在滚到哪了：
/// * 宽度 = 轨道宽（24px），整条线都在轨道内，不越出到内容区；
/// * 纵向位置 = 进度，滚到顶贴顶（top=0）、滚到底贴底（top=轨道高-线粗）；
/// * 粗细 3px，悬停 4px，拖动 6px；两端圆角（半径 = 粗细的一半）；
/// * 颜色是纯白（[Pal.scrollLine]），只靠粗细和明暗区分三档；
/// * 内容不满一屏不画。
///
/// 只画不吃指针：真正接指针的仍是右缘那条 24px 轨道（[SlimScrollbar]），
/// 否则这一层铺在内容上会把点击全部吞掉。
class ScrollLineIndicator extends StatefulWidget {
  const ScrollLineIndicator({
    super.key,
    required this.controller,
    required this.hot,
    this.drag,
  });

  final ScrollController controller;

  /// 轨道是否被指着/被拖着（由 [SlimScrollbar] 广播）。
  final ValueNotifier<bool> hot;

  /// 是否正在拖滑块。和 [hot] 分开，是因为粗细要分三档：3（静止）/ 4（悬停）/
  /// 6（拖动）。只用一个 bool 的话，「悬停」和「拖动」就只能是同一档。
  final ValueNotifier<bool>? drag;

  @override
  State<ScrollLineIndicator> createState() => _ScrollLineIndicatorState();
}

class _ScrollLineIndicatorState extends State<ScrollLineIndicator> {
  DateTime _lastLog = DateTime.fromMillisecondsSinceEpoch(0);
  late Listenable _anim = _merge();
  Listenable _merge() => Listenable.merge([
        widget.controller,
        widget.hot,
        if (widget.drag != null) widget.drag!,
      ]);
  @override
  void didUpdateWidget(covariant ScrollLineIndicator old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller) ||
        !identical(old.hot, widget.hot) ||
        !identical(old.drag, widget.drag)) {
      _anim = _merge();
    }
  }
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, _) => LayoutBuilder(
        builder: (context, c) {
          final track = c.maxHeight;
          if (!widget.controller.hasClients || track <= 0 || c.maxWidth <= 0) {
            return const SizedBox.shrink();
          }
          final pos = widget.controller.position;
          // 并排布局首帧轨道可能先于视口尺寸就绪：没尺寸就不画，
          // 下一帧控制器通知会重建（旧浮层布局靠子序掩盖了这点）。
          if (!pos.hasViewportDimension) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() {});
            });
            return const SizedBox.shrink();
          }
          final viewport = pos.viewportDimension;
          final total = pos.maxScrollExtent + viewport;
          // 内容不满一屏：没有「滚到哪」这回事，不画。
          if (viewport <= 0 || total <= viewport + 1) {
            return const SizedBox.shrink();
          }
          // 自适应：只有滚动杆形态才画位置线；经典形态由 SlimScrollbar
          // 画比例滑块，两层共用同一判据，绝不同时出现。
          if (scrollBarForm(
                contentExtent: total,
                viewportExtent: viewport,
                trackExtent: track,
              ) !=
              ScrollBarForm.rod) {
            return const SizedBox.shrink();
          }
          final prog = pos.maxScrollExtent <= 0
              ? 0.0
              : (pos.pixels / pos.maxScrollExtent).clamp(0.0, 1.0);
          final hotNow = widget.hot.value;
          final dragging = widget.drag?.value ?? false;
          // 3 / 4 / 6：静止一条细线，悬停粗一档，拖动最粗。圆角半径取 h/2，
          // 所以两端永远是完整半圆，不会出现「像素台阶」。
          final h = dragging ? 6.0 : (hotNow ? 4.0 : 3.0);
          // 线宽 = 轨道宽（父级给的 24px）。这条线只在轨道里上下走，
          // 绝不横贯内容区。
          final w = c.maxWidth;
          // 中心按基准杆粗走行程（与 SlimScrollbar 的拖拽几何同一口径），
          // 悬停/拖动变粗只是往两边长，不改变中心位置。
          final center =
              prog * math.max(0.0, track - kScrollRodHeight) +
                  kScrollRodHeight / 2;
          final top = (center - h / 2)
              .clamp(0.0, math.max(0.0, track - h))
              .toDouble();
          // 纯白：滚动进度只表达「位置」，不该再带一个色相去和内容抢注意力。
          final color = Pal.scrollLine;

          if (traceEnabled) {
            final now = DateTime.now();
            if (now.difference(_lastLog) >
                const Duration(milliseconds: 300)) {
              _lastLog = now;
              // 沿用 SB 前缀，但字段含义换了：这里报的是那条横线自己的几何
              // （w=线宽 h=线粗 top=线的纵向位置 prog=进度 hov=是否悬停）。
              traceLog('SB vp=${viewport.round()}'
                  ' max=${pos.maxScrollExtent.round()}'
                  ' track=${track.round()}'
                  ' w=${w.round()} h=${h.round()}'
                  ' top=${top.round()} prog=${(prog * 100).round()}'
                  ' hov=${hotNow ? 1 : 0} drag=${dragging ? 1 : 0}'
                  ' axis=vertical');
            }
          }

          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                top: top,
                width: w,
                height: h,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(h / 2),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 两个方向共用这一个组件：竖向给图库那条时间轴，横向给表格的多余列。
/// 方向只影响「轨道怎么量、滑块摆在哪」，颜色、粗细、形态判据、拖拽换算
/// 完全一样——各写一份的话，改一次配色就有两处要改，迟早不一致。
class SlimScrollbar extends StatefulWidget {
  const SlimScrollbar({
    super.key,
    required this.controller,
    this.axis = Axis.vertical,
    this.hot,
    this.drag,
    this.timeTicks = false,
  });
  final ScrollController controller;

  /// 滚动方向。横向时轨道量宽度、滑块摆在底缘。
  final Axis axis;

  /// 悬停/拖动状态对外广播：竖向滚动杆形态的位置线要跟着变粗。
  /// 竖向杆形态的位置线由 [ScrollLineIndicator] 画，状态只能由这里给出去；
  /// 经典形态的比例滑块本组件自己画。
  final ValueNotifier<bool>? hot;

  /// 单独广播「正在拖」：那条线的粗细要分 3 / 4 / 6 三档，只靠 [hot] 分不开
  /// 「指着」和「拖着」。
  final ValueNotifier<bool>? drag;

  /// 时间轴年份刻度与日期气泡（读全局 galleryTimeTicks）。
  /// 默认关：只有文件视图显式打开，PDF 等其它滚动条不许串台。
  final bool timeTicks;

  @override
  State<SlimScrollbar> createState() => _SlimScrollbarState();
}

class _SlimScrollbarState extends State<SlimScrollbar>
    with SingleTickerProviderStateMixin {
  bool _hover = false;
  bool _dragging = false;
  bool _scrolling = false;

  /// 当前是否滚动杆形态（[scrollBarForm] 判据，build 里算）。
  /// 形态切换只改画法与滑块几何口径，不改拖拽换算方式。
  bool _rodForm = false;

  /// 量测日志的节流时间戳（800ms 一条）。
  DateTime _lastGeomLog = DateTime.fromMillisecondsSinceEpoch(0);
  double _hoverY = 0;
  Timer? _idle;

  /// 指针落点到 thumb 顶端的距离。抓住 thumb 拖动时要保持这个距离不变，
  /// thumb 才会「黏在指针下面」；否则按下的一瞬间就会跳一下。
  double _grab = 0;

  /// 拖拽基准：按下时的像素位置、指针 y、当时的 travel 与可滚长度。
  ///
  /// 不用「每次由指针绝对位置反算」，是因为这里的列表会在拖到底时继续
  /// 增量加载：maxScrollExtent 一变，同一个 thumb 位置对应的像素就变大，
  /// 内容会被一路「甩」下去（实测拖 40px 后内容多走了 1.7 万像素）。
  /// 冻结按下瞬间的 max/travel，只按指针相对位移换算，就没有这个漂移。
  double _dragStartPixels = 0;
  double _dragStartY = 0;

  /// 拖动期间冻结的换算比例。
  /// 拖到底会触发增量载入、maxScrollExtent 变大，如果每帧重算比例，
  /// 指针走同样一段距离对应的像素却在变，手感会忽快忽慢。
  double _scale = 0;

  /// 拖动期间的目标像素：既是「待落地的跳转」，也用来画 thumb，
  /// 让滑块严格跟着指针走，而不是跟着（慢一帧的）实际偏移。
  double _dragTarget = 0;

  /// 拖动期间冻结的滑块几何（按下瞬间快照）。
  /// 虚拟化列表的 maxScrollExtent 是估算值，滚动中会抖动；若滑块高/
  /// 行程/进度分母每帧重算，滑块高度不稳定且不跟手（设置页实测）。
  /// 冻结后整段拖动几何不变，松手才按新估算重画。
  double? _dragThumbH;
  double? _dragTravel;
  double? _dragMaxExtent;

  /// 一帧最多落地一次跳转。指针事件在 web 上可以到几百赫兹，
  /// 每个事件都 jumpTo 等于同一帧里反复重建视口——大跨度拖动最直接的开销。
  bool _seekQueued = false;
  double? _seekWanted;

  /// 只用于 ?perf=1 的诊断：这次拖动收到了多少指针移动、真正落地了几次跳转。
  int _scrubMoves = 0;
  int _scrubJumps = 0;

  /// 这次拖动是否已进入「大跨度」降级态（跨过一屏半才置位）。
  /// 微调式的短拖动保持原样：真卡、真缩略图、实时解码。
  bool _scrubArmed = false;

  /// 拖动滚动条时的交互宽限：每次指针移动都把窗口推到 150ms 之后。
  ///
  /// 鼠标拖动的移动事件间隔通常 8–50ms（125Hz 鼠标 8ms、蓝牙鼠标 40ms 上下），
  /// 150ms 相当于连丢两三个事件仍然整段覆盖；而 400ms 会让松手后的
  /// 「手还在动」拖得太长，真卡与冷解码白白晚回来 0.4 秒。
  /// 停下超过 150ms 本就到了滞留揭示（260ms）的节奏里，那时候开活不冤。
  static const Duration _dragGrace = Duration(milliseconds: 150);

  /// 拖动中静止多久算「滞留」：用户停下来，说明他想看清这一段。
  static const Duration _holdAfter = Duration(milliseconds: 260);

  /// 滞留计时。每次指针移动都重置；到点就把降级态撤掉，让真卡与缩略图
  /// 回到这一屏——这就是「拖滚动条预览」的落点。
  Timer? _hold;

  /// 上一次揭示（或起拖）时指针所在的位置，用来做「重新降级」的回滞：
  /// 揭示后再动 120px 以上才认为用户又飞起来了，否则停一下动一下会来回
  /// 整屏换卡，比不揭示还卡。
  double? _revealY;

  // ---- 滑块运动曲线 + 惯性 ----
  //
  // 触底整段提交时 maxScrollExtent 一帧长高，旧版 thumb 直接按新比例重画，
  // 肉眼看就是「跳」一下（录屏里极底部反复上下跳）。这里让渲染用的 top/height
  // 走一条临界阻尼弹簧去追目标：几何突变时是 ease-out 的滑移（运动曲线），
  // 滚动停下后还有短暂的收尾滑行（惯性），不再瞬移。
  //
  // 拖拽期间弹簧旁路（_dragging 直接快照），保证滑块 1:1 黏指针——跟手是
  // 早就锁死的契约，不能被曲线破坏。弹簧只重绘本条，不碰视口，帧开销极小。
  double _tTop = 0, _tH = 0; // 本帧几何目标
  double _rTop = 0, _rH = 0; // 渲染值（弹簧输出）
  double _vTop = 0, _vH = 0; // 弹簧速度
  bool _rInit = false;
  Ticker? _tick;
  Duration _lastElapsed = Duration.zero;
  int _glideTick = 0;

  /// 临界阻尼角频率：约 160ms 收敛，够跟手又看得出曲线。
  static const double _omega = 40.0;

  void _syncGeom(double top, double h, bool dragging) {
    _tTop = top;
    _tH = h;
    if (!_rInit) {
      _rTop = top;
      _rH = h;
      _rInit = true;
    }
    if (dragging) {
      _rTop = top;
      _rH = h;
      _vTop = 0;
      _vH = 0;
      _stopTick();
      return;
    }
    final active = (_rTop - top).abs() > 0.25 ||
        (_rH - h).abs() > 0.25 ||
        _vTop.abs() > 0.5 ||
        _vH.abs() > 0.5;
    if (active) {
      _startTick();
    } else {
      _rTop = top;
      _rH = h;
      _stopTick();
    }
  }

  void _startTick() {
    _tick ??= createTicker(_onTick);
    if (!_tick!.isActive) {
      _lastElapsed = Duration.zero;
      _tick!.start();
    }
  }

  void _stopTick() {
    _tick?.stop();
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _lastElapsed).inMicroseconds / 1e6;
    _lastElapsed = elapsed;
    if (dt <= 0) return;
    // 用解析解跨过整段真实 dt。旧显式 Euler 在 ω=40、dt=1/30 时会发散，
    // 侧栏重排后的长帧曾把 thumb top 放大到 1e13 并连续空转数秒。
    final top = criticallyDampedSpringStep(
      displacement: _rTop - _tTop,
      velocity: _vTop,
      omega: _omega,
      dt: dt,
    );
    final height = criticallyDampedSpringStep(
      displacement: _rH - _tH,
      velocity: _vH,
      omega: _omega,
      dt: dt,
    );
    _rTop = _tTop + top.displacement;
    _vTop = top.velocity;
    _rH = _tH + height.displacement;
    _vH = height.velocity;
    final settled = (_rTop - _tTop).abs() < 0.1 &&
        (_rH - _tH).abs() < 0.1 &&
        _vTop.abs() < 1 &&
        _vH.abs() < 1;
    if (settled) {
      _rTop = _tTop;
      _rH = _tH;
      _vTop = 0;
      _vH = 0;
      _stopTick();
    }
    if (traceEnabled && (_glideTick++ % 3 == 0)) {
      traceLog('SBGLIDE top=${_rTop.toStringAsFixed(1)}'
          ' h=${_rH.toStringAsFixed(1)} tgt=${_tTop.toStringAsFixed(1)}'
          ' settled=$settled');
    }
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onController);
  }

  @override
  void didUpdateWidget(covariant SlimScrollbar old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
  }

  @override
  void dispose() {
    _idle?.cancel();
    _hold?.cancel();
    _tick?.dispose();
    widget.controller.removeListener(_onController);
    // 拖动中途被销毁（切视图、换筛选）就拿不到 dragEnd 了。
    // scrub 是静态开关，漏关会让缩略图与卡片永远停在拖动态，这里必须补一刀。
    if (_scrubArmed) {
      _scrubArmed = false;
      ThumbEngine.endScrub(force: true);
    }
    super.dispose();
  }

  DateTime _lastScrollAt = DateTime.fromMillisecondsSinceEpoch(0);
  // 时间刻度标注缓存：滚动每 tick 都 setState 重建滚动条，年份 Text
  // 逐帧重建+重排是固定税。标注只随 ticks/几何/主题色变，缓存命中
  // 直接复用同一批 Widget（气泡是动态的，单独加）。
  List<Widget>? _tickCache;
  Object? _tickCacheKey;
  void _onController() {
    if (!mounted) return;
    // 滑块位置由 controller 通知驱动重绘（不能省）；但 _scrolling 标志
    // 只在 false→true 时 setState，900ms 空闲计时只在快到期时续，
    // 避免每个像素都 cancel/create Timer 占主线程（操作偏卡来源之一）。
    _lastScrollAt = DateTime.now();
    if (!_scrolling) {
      setState(() => _scrolling = true);
    } else {
      setState(() {});
    }
    if (_idle == null || !_idle!.isActive) {
      _idle = Timer(const Duration(milliseconds: 900), () {
        if (!mounted) return;
        final idleFor = DateTime.now().difference(_lastScrollAt);
        if (idleFor < const Duration(milliseconds: 900)) {
          _idle = Timer(const Duration(milliseconds: 900) - idleFor, () {
            if (mounted) setState(() => _scrolling = false);
          });
        } else {
          setState(() => _scrolling = false);
        }
      });
    }
  }

  bool get _awake => _hover || _dragging || _scrolling;

  /// 把「指着/拖着」广播出去（给竖向那条位置线用）。
  /// 只在事件里调用，不在 build 里写 notifier——build 里写会让监听方
  /// 在帧中途 setState。
  void _pushHot() {
    final n = widget.hot;
    if (n != null) {
      final v = _hover || _dragging;
      if (n.value != v) n.value = v;
    }
    final d = widget.drag;
    if (d != null && d.value != _dragging) d.value = _dragging;
  }

  /// 守望「拖动中途停下来」。
  ///
  /// 降级态（色块）只在**移动**时才是对的：它省掉了整屏卡片的构建与解码。
  /// 但用户停下来，就是要看清这些色块到底是哪几张图——这时应当把真卡挂
  /// 回来，并让这一屏的缩略图优先开跑（[ThumbEngine.endScrub] 会清掉拖动
  /// 期间累积的滚动暂停，在屏卡片随即重取；屏外的卡片根本不会被实例化，
  /// 所以「优先」是天然的）。继续拖则按 [_revealY] 回滞重新降级。
  void _armHold() {
    _hold?.cancel();
    _hold = Timer(_holdAfter, () {
      if (!mounted || !_dragging || !_scrubArmed) return;
      _scrubArmed = false;
      _revealY = _lastPointerY;
      // 滞留揭示 = 整屏真卡同时要图，与深位置恢复同一场景：
      // 先进慢出图窗口再唤醒，纹理上传按 96ms/张排，别挤成尖峰。
      // 窗口只盖光栅 EMA 的反应期（500ms 约放 5 张）：EMA 一旦测到
      // 光栅吃紧会自己升到 48/96ms 档，固定长窗只会把整屏完成时间
      // 从约 0.8s 拖到约 1.9s（合成模型，见 pace_variant_test）。
      ThumbPace.slow(const Duration(milliseconds: 500));
      ThumbEngine.endScrub(force: true);
    });
  }

  /// 最近一次指针 y（滞留时把回滞基准钉在这里）。
  double _lastPointerY = 0;

  /// 松手收尾：把还没落地的那次跳转补上，再结束整段拖动。
  void _finishDrag(void Function(double) apply) {
    _hold?.cancel();
    _hold = null;
    _revealY = null;
    final want = _seekWanted;
    _seekWanted = null;
    if (want != null && widget.controller.hasClients) apply(want);
    perfMark('scrubSeek', data: {
      'moves': _scrubMoves,
      'jumps': _scrubJumps,
      'armed': _scrubArmed
    });
    if (_scrubArmed) {
      _scrubArmed = false;
      // 松手唤醒 = 整屏真卡同时要图，与深位置恢复/滚到底同一场景，
      // 此前唯独这条路径漏了慢出图窗口：唤醒按正常密度（20ms/张）
      // 把几十张纹理涌进光栅队列，积压 1–2 秒；用户这时再抓滚动条，
      // 第二下就等在积压后面。先开慢窗口再冷却唤醒。
      // 窗口 500ms 只盖 EMA 反应期，理由同滞留揭示处；96ms 节奏不动。
      ThumbPace.slow(const Duration(milliseconds: 500));
      // 松手后不立刻挂回真卡：连续拖拽的间隙里，下一次拖动优先。
      ThumbEngine.endScrubSoon();
    }
    _dragThumbH = null;
    _dragTravel = null;
    _dragMaxExtent = null;
    if (mounted) setState(() => _dragging = false);
    _pushHot();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        // 轨道长度沿滚动轴量：竖向是高度、横向是宽度。下面所有几何只认这个数，
        // 方向只在最后摆位置时出现一次。
        final trackLen =
            widget.axis == Axis.vertical ? c.maxHeight : c.maxWidth;
        final controller = widget.controller;
        if (!controller.hasClients || trackLen <= 0)
          return const SizedBox.shrink();
        final pos = controller.position;
        if (!pos.hasViewportDimension) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() {});
          });
          return const SizedBox.shrink();
        }
        final viewport = pos.viewportDimension;
        final total = pos.maxScrollExtent + viewport;
        if (total <= viewport + 1 || viewport <= 0)
          return const SizedBox.shrink();

        // 自适应形态（业主判据，见 [scrollBarForm]）：
        // 比例滑块长 ≤ 自身宽度（成圆形/方形）→ 滚动杆（位置线）；
        // 否则经典滚动条，滑块长严格按 轨道 × 视口 ÷ 内容总高，
        // 不设下限撑大——撑大就不再是比例，会误读内容量。
        // 杆形态的几何长就是杆粗本身，行程与位置线中心同一口径。
        final rawThumb = scrollThumbExtent(
          contentExtent: total,
          viewportExtent: viewport,
          trackExtent: trackLen,
        );
        _rodForm = scrollBarForm(
              contentExtent: total,
              viewportExtent: viewport,
              trackExtent: trackLen,
            ) ==
            ScrollBarForm.rod;
        final thumbH = _dragging && _dragThumbH != null
            ? _dragThumbH!
            : (_rodForm ? kScrollRodHeight : rawThumb);
        final travel = _dragging && _dragTravel != null
            ? _dragTravel!
            : math.max(1.0, trackLen - thumbH);
        // 拖动中用「目标位置」画 thumb：滑块跟指针走，不等列表先落地。
        // 进度分母同样冻结，估算抖动不传导到滑块位置。
        final shownPixels = _dragging ? _dragTarget : pos.pixels;
        final denom =
            _dragging && _dragMaxExtent != null ? _dragMaxExtent! : pos.maxScrollExtent;
        final progress =
            denom <= 0 ? 0.0 : (shownPixels / denom).clamp(0.0, 1.0);
        final top = travel * progress;
        // 几何目标交给弹簧；拖拽时旁路快照，保证 1:1 跟手。
        _syncGeom(top, thumbH, _dragging);
        final rTop = _rTop;
        final rH = _rH;
        // 经典滑块的横向粗细：静默 6、悬停 7、拖动 8。
        // 横向时容器高只有 6px（表格横滚条），粗细封顶到容器高不溢出。
        var barW = _dragging ? 8.0 : (_hover ? 7.0 : kScrollThumbWidth);
        if (widget.axis != Axis.vertical) {
          barW = math.min(barW, c.maxHeight);
        }
        // 量测：视口、最大滚动量、轨道高、比例高度。排查「滚动区被压在中间」
        // 时看这四个数就知道是观感还是布局（视口 < 轨道 = 真的没占满）。
        //
        // 前缀是 SBT（track），不是 SB：竖向杆形态的位置线由
        // [ScrollLineIndicator] 画，它自己落 SB 行（w/h/top/prog）。
        if (traceEnabled) {
          final now = DateTime.now();
          if (now.difference(_lastGeomLog) > const Duration(milliseconds: 800)) {
            _lastGeomLog = now;
            traceLog('SBT vp=${viewport.round()} max=${pos.maxScrollExtent.round()}'
                ' track=${trackLen.round()} raw=${rawThumb.round()}'
                ' thumb=${thumbH.round()} form=${_rodForm ? 'rod' : 'classic'}'
                ' top=${rTop.round()}'
                ' right=${((c.maxWidth - barW) / 2).round()}'
                ' w=${barW.round()} h=${rH.round()}'
                ' hov=${_hover ? 1 : 0} maxW=${c.maxWidth.round()}'
                ' axis=${widget.axis.name}'
                ' rTop=${rTop.round()} rH=${rH.round()}');
          }
        }

        /// 立即落地。只给「按下轨道」这一下用：那一下必须即时响应。
        void seekNow(double pixels) {
          if (!controller.hasClients) return;
          final p = controller.position;
          final target = pixels.clamp(p.minScrollExtent, p.maxScrollExtent);
          if ((target - p.pixels).abs() < 0.5) return;
          _scrubJumps++;
          ThumbEngine.scrollbarSeek = true;
          controller.jumpTo(target);
          ThumbEngine.scrollbarSeek = false;
        }


        // 沿轴位置：竖向取 dy、横向取 dx。下面所有几何都只认这一个数，
        // 两个方向共用同一段拖拽逻辑（换算、回滞、落地时机完全一样）。
        final bool vertical = widget.axis == Axis.vertical;
        double along(Offset o) => vertical ? o.dy : o.dx;

        void beginDrag(double p) {
          setState(() => _dragging = true);
          _pushHot();
          // 手按在滚动条上的每一段都算交互：后台档、索引构视图、
          // 缩略图入场一起让路，直到松手后一小段。
          TaskScheduler.instance.noteInteraction(grace: _dragGrace);
          // 重置本轮的诊断计数与降级状态（轨道命中分支可能马上把它置位）。
          _scrubMoves = 0;
          _scrubJumps = 0;
          _scrubArmed = false;
          _revealY = null;
          _hold?.cancel();
          _hold = null;
          _lastPointerY = p;
          if (p >= rTop && p <= rTop + rH) {
            // 抓在滑块上：原地起拖，第一帧不动、不跳。
            _grab = p - rTop;
            _dragStartPixels = pos.pixels;
            // 上一次松手的整屏唤醒还在慢出图窗口里排纹理积压时再抓：
            // 立刻回降级态，不等拖过 24px——等待那几帧里每次 jumpTo
            // 都在积压后面重建真卡，正是「第二下等 1–2 秒」。
            if (vertical && ThumbPace.slowActive) {
              _scrubArmed = true;
              ThumbEngine.beginScrub();
              _armHold();
            }
          } else {
            // 抓在轨道上：先把滑块中心对到指针（浏览器同款行为），
            // 再以这个新位置为基准继续拖。
            _grab = rH / 2;
            final wanted = ((p - _grab) / travel) * pos.maxScrollExtent;
            _dragStartPixels =
                wanted.clamp(pos.minScrollExtent, pos.maxScrollExtent);
            // 「按在远处轨道」这一下本身就是一次大跨度跳转，先降级再落地，
            // 免得第一帧就撞上整屏卡片的构建开销。只对竖向（图库列表）做：
            // 那里一屏是几百张缩略图，跳过去要解码；横向只是把列左移，
            // 没有解码这回事，不该去动缩略图队列。
            if (vertical &&
                (_dragStartPixels - pos.pixels).abs() >
                    pos.viewportDimension * 0.5) {
              _scrubArmed = true;
              ThumbEngine.beginScrub();
            }
            seekNow(_dragStartPixels);
            if (_scrubArmed) _armHold();
          }
          _dragStartY = p;
          _dragTarget = _dragStartPixels;
          _dragThumbH = thumbH;
          _dragTravel = travel;
          _dragMaxExtent = pos.maxScrollExtent;
          // 冻结换算比例：拖动过程中列表可能继续变长，比例一变手感就飘。
          _scale = travel <= 0 ? 0 : pos.maxScrollExtent / travel;
          // ?perf=1 诊断：这一拖开始时滚动条眼里的几何。滑块长度是否
          // 等于「轨道 × 视口 ÷ 内容总高」，看这四个数就能对账。
          if (perfOn) {
            perfMark('geo', data: {
              'extent': pos.maxScrollExtent.round(),
              'viewport': pos.viewportDimension.round(),
              'track': trackLen.round(),
              'thumb': thumbH.round(),
              'pixels': pos.pixels.round(),
              'scale': _scale.round(),
            });
          }
        }

        void updateDrag(double p) {
          _scrubMoves++;
          _lastPointerY = p;
          TaskScheduler.instance.noteInteraction(grace: _dragGrace);
          final dy = p - _dragStartY;
          final wanted = _dragStartPixels + dy * _scale;
          _dragTarget =
              wanted.clamp(pos.minScrollExtent, pos.maxScrollExtent);
          // 回滞：滞留把降级态撤掉之后，指针得再走出一段才重新降级。
          final reopened = _revealY == null || (p - _revealY!).abs() > 120;
          // 只要真的在拖（超过 24px）就退成轻量卡：
          //
          // 以前要跨过一屏半才降级，于是「拖一下、松、再拖」的每一段
          // 都在用真卡建整屏——拖动帧里塞进几十次卡片构建，手就追不上。
          // 轻量卡画的是缓存里已有的图，视觉上几乎不变；停下 260ms 由
          // _armHold 把真卡揭示回来。
          if (vertical &&
              !_scrubArmed &&
              reopened &&
              (_dragTarget - _dragStartPixels).abs() > 24) {
            _scrubArmed = true;
            _revealY = null;
            // 整段拖动按一次「滚动」处理：期间不冷解码、不唤醒卡片、
            // 不做增量载入、卡片先退成色块，松手时统一收尾。
            ThumbEngine.beginScrub();
          }
          if (_scrubArmed) _armHold();
          // 立即落地，不延帧：jumpTo 只标脏、重建由框架按帧合并，
          // 延到下一帧起始回调只会多一帧延迟，就是「不跟手」。
          seekNow(_dragTarget);
        }

        /// 滑块本体：颜色与圆角只在这里写一次，两个方向共用。
        Widget grabBox() => DecoratedBox(
              decoration: BoxDecoration(
                // 颜色全部取主题 token（[Pal.scrollGrab*]）：四档是同一个基色
                // 的四个透明度，只改「醒着」的程度，不改色相。
                color: _dragging
                    ? Pal.scrollGrabDrag
                    : _hover
                        ? Pal.scrollGrabHover
                        : _awake
                            ? Pal.scrollGrabAwake
                            : Pal.scrollGrabIdle,
                borderRadius: BorderRadius.circular(barW / 2),
                boxShadow: _dragging || _hover
                    ? [
                        BoxShadow(
                          color: Pal.scrollGrabIdle,
                          blurRadius: 10,
                          spreadRadius: 1,
                        ),
                      ]
                    : null,
              ),
            );

        return MouseRegion(
          cursor: SystemMouseCursors.basic,
          onEnter: (d) {
            setState(() {
              _hover = true;
              _hoverY = along(d.localPosition);
            });
            _pushHot();
          },
          onHover: (d) {
            // 竖向才需要逐点更新：那是时间轴气泡的指针位置；横向只看在不在。
            if (!vertical) return;
            if (galleryTimeTicks.value.isEmpty) return;
            final y = along(d.localPosition);
            if ((y - _hoverY).abs() < 1) return;
            setState(() => _hoverY = y);
          },
          onExit: (_) {
            setState(() => _hover = false);
            _pushHot();
          },
          // 滚动条自己也要吃滚轮。
          //
          // 它是 Stack 里盖在列表上方的一层，命中测试到此为止，滚轮信号不会
          // 落到下面的 Scrollable——指针停在右边那 12px 上滚轮，列表一动不动，
          // 用起来就像「坏了」。这里把信号原样转交给滚动位置。
          // 注意这是真实滚动（不是 jumpTo），所以触底照样会触发展开，符合
          // 「拖滚动条不加载、滚轮才加载」的约定。
          child: Listener(
            onPointerSignal: (e) {
              if (e is PointerScrollEvent && controller.hasClients) {
                controller.position.pointerScroll(vertical
                    ? e.scrollDelta.dy
                    : (e.scrollDelta.dx != 0
                        ? e.scrollDelta.dx
                        : e.scrollDelta.dy));
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // 关键：默认 start 行为要等 kTouchSlop(18px) 才判定成功，
              // 鼠标拖动会先「空走」一段才动，鼠标下没有任何理由留这个 slop。
              dragStartBehavior: DragStartBehavior.down,
              onVerticalDragStart:
                  vertical ? (d) => beginDrag(d.localPosition.dy) : null,
              onVerticalDragUpdate:
                  vertical ? (d) => updateDrag(d.localPosition.dy) : null,
              onVerticalDragEnd:
                  vertical ? (_) => _finishDrag(seekNow) : null,
              onVerticalDragCancel:
                  vertical ? () => _finishDrag(seekNow) : null,
              onHorizontalDragStart:
                  vertical ? null : (d) => beginDrag(d.localPosition.dx),
              onHorizontalDragUpdate:
                  vertical ? null : (d) => updateDrag(d.localPosition.dx),
              onHorizontalDragEnd:
                  vertical ? null : (_) => _finishDrag(seekNow),
              onHorizontalDragCancel:
                  vertical ? null : () => _finishDrag(seekNow),
              child: Stack(
                // 不裁剪：滑块的圆角抗锯齿在轨道边缘那 1px 上会被硬裁成直边。
                clipBehavior: Clip.none,
                children: [
                  // 时间轴刻度和年份气泡只属于文件视图那一条竖向滚动条，
                  // 由调用方显式打开（timeTicks）；横向滚的是列、PDF 滚的
                  // 是页，都不是时间，画上去只会是噪声。
                  if (vertical && widget.timeTicks)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ValueListenableBuilder<List<ScrollTimeTick>>(
                          valueListenable: galleryTimeTicks,
                          builder: (context, ticks, _) {
                            if (ticks.isEmpty || !_awake) {
                              return const SizedBox.shrink();
                            }
                            final cacheKey = (
                              identityHashCode(ticks),
                              travel,
                              rH,
                              trackLen,
                              pos.maxScrollExtent,
                              galleryTimeContentExtent,
                              Pal.text3,
                              Pal.inkFaint,
                            );
                            if (_tickCacheKey != cacheKey) {
                              _tickCacheKey = cacheKey;
                              final built = <Widget>[];
                              var lastYearY = -1000.0;
                              for (final tick in ticks) {
                                if (!tick.major) continue;
                                final contentOffset =
                                    tick.frac * galleryTimeContentExtent;
                                final tickProgress = pos.maxScrollExtent <= 0
                                    ? 0.0
                                    : (contentOffset / pos.maxScrollExtent)
                                        .clamp(0.0, 1.0);
                                final y = travel * tickProgress + rH / 2;
                                if (y - lastYearY < 64) continue;
                                lastYearY = y;
                                built.add(Positioned(
                                  top: y - 1,
                                  right: 12,
                                  width: 4,
                                  height: 2,
                                  child: DecoratedBox(
                                    decoration:
                                        BoxDecoration(color: Pal.inkFaint),
                                  ),
                                ));
                                built.add(Positioned(
                                  top: (y - 8).clamp(
                                      0.0, math.max(0.0, trackLen - 16)),
                                  right: 32,
                                  child: Text(
                                    tick.label.split('年').first,
                                    style: Tx.faint.copyWith(
                                      fontSize: 10,
                                      color: Pal.text3,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ));
                              }
                              _tickCache = built;
                            }
                            final annotations = <Widget>[...?_tickCache];
                            final previewPixels = _dragging
                                ? _dragTarget
                                : _hover
                                    ? (((_hoverY - rH / 2) / travel)
                                            .clamp(0.0, 1.0)) *
                                        pos.maxScrollExtent
                                    : pos.pixels;
                            final label = galleryTimeLabelAt(previewPixels);
                            if (label.isNotEmpty) {
                              final bubbleY = (_dragging ? rTop : _hoverY) - 16;
                              annotations.add(Positioned(
                                right: 28,
                                top: bubbleY.clamp(
                                    0.0, math.max(0.0, trackLen - 32)),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Pal.bg3,
                                    borderRadius:
                                        BorderRadius.circular(Radii.control),
                                    border: Border.all(color: Pal.accentLine),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Pal.shadow,
                                        blurRadius: 12,
                                        offset: Offset(0, 4),
                                      )
                                    ],
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 7),
                                    child: Text(
                                      label,
                                      style: Tx.body2.copyWith(
                                        color: Pal.text,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ),
                              ));
                            }
                            return Stack(
                                clipBehavior: Clip.none, children: annotations);
                          },
                        ),
                      ),
                    ),
                  // 悬停/拖动/刚滚过时先铺一条 1px 淡轨道，两种形态都铺：
                  // 杆形态只有一条细线，没有轨道看不出「这里能滚、能拖」；
                  // 经典形态轨道也在告诉用户剩余行程有多长。
                  // 位置与滑块同一中线，不会多出「两个东西」的错觉。
                  if (_hover || _dragging || _awake)
                    vertical
                        ? Positioned(
                            top: 0,
                            bottom: 0,
                            left: (c.maxWidth - 1) / 2,
                            width: 1,
                            child: ColoredBox(color: Pal.scrollTrack),
                          )
                        : Positioned(
                            left: 0,
                            right: 0,
                            bottom: (c.maxHeight - 1) / 2,
                            height: 1,
                            child: ColoredBox(color: Pal.scrollTrack),
                          ),
                  // 经典形态：两轴都画比例滑块（长 = rH，严格比例）。
                  // 滚动杆形态：竖向位置线由 [ScrollLineIndicator] 画
                  // （它知道内缩宽度），这里不重复画；横向没有那一层，
                  // 自己画一条竖位置线，粗细 3/4/6 与竖向同一口径。
                  if (!_rodForm)
                    vertical
                        ? Positioned(
                            top: rTop,
                            left: (c.maxWidth - barW) / 2,
                            width: barW,
                            height: rH,
                            child: grabBox(),
                          )
                        : Positioned(
                            left: rTop,
                            bottom: (c.maxHeight - barW) / 2,
                            width: rH,
                            height: barW,
                            child: grabBox(),
                          )
                  else if (!vertical)
                    Positioned(
                      left: rTop + rH / 2 - (_dragging ? 6.0 : (_hover ? 4.0 : kScrollRodHeight)) / 2,
                      bottom: 0,
                      width: _dragging ? 6.0 : (_hover ? 4.0 : kScrollRodHeight),
                      height: c.maxHeight,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Pal.scrollLine,
                          borderRadius: BorderRadius.circular(
                              (_dragging ? 6.0 : (_hover ? 4.0 : kScrollRodHeight)) / 2),
                        ),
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

/// 展开下一批时的可见回执。
///
/// `loadMoreItems()` 本身是同步的（数据早在内存里），点下去没有任何动静，
/// 用户只会觉得"滚到底了但没反应"。这里在每次真的加了一批之后，浮一条
/// 带转圈的提示：「正在载入下一批 · 已显示 240 / 8000」——转圈对应的是
/// 新卡片补缩略图的那一两百毫秒，所以这个提示不是假动作。
class BatchNotice extends StatefulWidget {
  const BatchNotice({super.key, required this.lib, this.active});
  final Library lib;

  /// 这一次展开要不要给用户看（恢复滚动位置时就不必）。
  final bool Function()? active;

  @override
  State<BatchNotice> createState() => _BatchNoticeState();
}

class _BatchNoticeState extends State<BatchNotice> {
  bool _show = false;
  int _shown = 0;
  int _total = 0;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    widget.lib.viewBatchSignal.addListener(_onBatch);
  }

  @override
  void dispose() {
    widget.lib.viewBatchSignal.removeListener(_onBatch);
    _hide?.cancel();
    super.dispose();
  }

  void _onBatch() {
    _shown = widget.lib.filteredLoaded;
    _total = widget.lib.filteredTotal;
    _hide?.cancel();
    if (widget.active != null && !widget.active!()) return;
    setState(() => _show = true);
    _hide = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _show = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: _show ? 1 : 0,
      duration: Duration(milliseconds: _show ? 120 : 260),
      curve: Curves.easeOut,
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Pal.bg3,
            borderRadius: BorderRadius.circular(Radii.pill),
            border: Border.all(color: Pal.outline),
            boxShadow: [
              BoxShadow(
                  color: Pal.shadowStrong,
                  blurRadius: 18,
                  offset: Offset(0, 6)),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 这个提示常驻在树上（靠 AnimatedOpacity 淡入淡出），
                // 里面的转圈是 `AnimationController..repeat()`：只要它挂着，
                // 引擎就一直按垂直同步出帧。实测 165 Hz 屏上静止也有 165 fps、
                // 1.6 个核，窗口最小化都不停——点一下卡很久就是这么来的。
                // 用 TickerMode 在「不显示」时停掉它内部的 Ticker：
                // 外观、位置、淡入淡出一概不变，只是不再空转。
                TickerMode(
                  enabled: _show,
                  child: SizedBox(
                    width: 11,
                    height: 11,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: Pal.accent,
                    ),
                  ),
                ),
                const SizedBox(width: 9),
                Text(
                  // 两种状态说两件事：正在加载时给「还要等」，提交完给「已到位」。
                  // 用同一句话糊过去，用户没法判断滚动范围到底放开没有。
                  widget.lib.viewPending
                      ? '正在加载下一批 · 已显示 $_shown / $_total'
                      : '已载入 $_shown / $_total · 继续滚动查看更多',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.2,
                    color: Pal.text,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 顶部进度条式的「正在整理」提示，滚动位置不动，只做状态告知。
class ScrollBusyStrip extends StatelessWidget {
  const ScrollBusyStrip({super.key, required this.progress, this.height = 2});
  final double progress;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: progress.clamp(0.02, 1.0),
        child: DecoratedBox(
            decoration: BoxDecoration(
                color: Pal.accent,
                borderRadius: BorderRadius.circular(Radii.dot))),
      ),
    );
  }
}
