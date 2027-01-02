// MED-IARY CONTRACT
// 职责：维护 thumb_pace.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';

import 'package:flutter/scheduler.dart';

import '../perf/tasks.dart';
import '../thumbs.dart';

/// 缩略图「入场」节流。
///
/// 为什么要它：停止滚动 180ms 后，引擎会统一唤醒屏上所有占位卡去要图。
/// 几十张图在同一批里解码完，回调又都在同一个 tick 里 `setState`，于是
/// 下一两帧里同时出现几十个新的 `Image.memory` —— Impeller(OpenGLES) 会在
/// 光栅线程上一次性上传几十张纹理，实测单帧光栅 40–80ms（`RASTER ms=`），
/// 帧的 `wait` 随之涨到 100ms+，也就是肉眼看到的「停下来那一顿」。
///
/// 这里给「每帧允许新开解码的卡片数」设一个配额：到额度就排到下一帧。
///
/// 配额不是常数，而是**按实测帧时间自适应**：拿 `addTimingsCallback` 回来的
/// 总帧耗时算一条慢速 EMA，帧只要开始接近 16.7ms 预算就先降到 1 张/帧，
/// 等帧重新变快再放开到 3 张/帧。固定值只能选在「这台机器某一刻不出事」，
/// 自适应才能保证任何时刻都不会为了出图去挤掉帧率。
///
/// 只做「开始」的节流，不做「完成」的节流：解码本身是异步的，真正的成本
/// 在纹理首次上传，而上传发生在图片第一次被绘制的那一帧，也就是 setState
/// 之后的那一帧。控制入场顺序等于控制上传分布。
class ThumbPace {
  ThumbPace._();

  /// 两次「放行」之间至少隔多久。
  ///
  /// 原来按「每帧几张」放行（最多 3 张/帧）。这台机器的屏是 165Hz，3 张/帧
  /// 实际是**每秒 495 张纹理上传**——比 60Hz 屏密 2.75 倍，而 `nvwgf2umx.dll
  /// 0xC0000005` 那一族崩溃与光栅 30–45ms 连成片的尖峰正是这个密度攒出来的。
  /// 密度必须按时间给，不能按帧给：帧率越高越危险，这不是直觉能推到的。
  static int _nextAt = 0; // 毫秒时间戳

  static int get _gapMs {
    if (_slow) return slowGapMs;
    if (_emaMs >= _badMs || _rasterEmaMs >= 12) return 96;
    if (_emaMs >= _tightMs || _rasterEmaMs >= 8) return 48;
    // 光栅还不到 8ms：一屏 30 张按 20ms 放约 0.6 秒铺完。
    // 12ms 那张实测在 S1 会攒出 rasterMax 38ms（门禁 5% 超线），
    // 这里退回 20/28ms；真正的安全阀仍是上面的 raster EMA。
    if (_rasterEmaMs >= 5) return 28;
    return 20;
  }

  /// 缓存命中的入场间隔：与正常档同一密度，只是**不受「手在动」整队按住**。
  ///
  /// 快车道的价值是「预取好的成品在滚动期也能贴出来」，不是「贴得更密」。
  /// 之前压到 24ms/张，S8/S13 实测 raster 尖峰 182ms/B=17%；退回同一密度后
  /// 滚动照样能出图，帧预算不再被纹理上传拖垮。
  static int get _fastGapMs => _gapMs;

  /// 总帧耗时 EMA 超过这个值就降档（16.7ms 是 60Hz 预算，本机 165Hz 约 6ms，
  /// 取 8ms 作「开始吃紧」的界线）。
  static const double _tightMs = 8.0;

  /// 超过这个值说明已经在掉帧了，直接降到最慢档。
  static const double _badMs = 14.0;

  static final List<void Function()> _queue = <void Function()>[];
  static bool _armed = false;

  /* ---------------- 缓存命中的快车道 ----------------
     预取/磁盘命中的成品在滚动期也能贴出来，但不能再走 [_queue]：
     那条队列遇到「手还在动」会整队按住，等于预取的收益要等停手才兑现。
     快车道独立串行，按 [_fastGapMs] 一张一张放，仍然不在一帧里连开多张。 */
  static final List<void Function()> _fastQueue = <void Function()>[];
  static bool _fastRunning = false;

  /// 每帧最多放几张「新纹理」：**1 张**。
  ///
  /// 光栅线程上传纹理是按像素量算的，一帧里塞两张三张 480px 的图就是一个
  /// 40–80ms 的尖峰，而崩溃签名（`InternalFlutterGpu_Texture_InitializeFromImage`
  /// 读到 MEM_FREE）正好落在这种尖峰那一帧。上限本身不负责密度——密度由
  /// [_gapMs] 的时间间隔决定；它管的是「两条来源撞在同一帧」：卡片入场和
  /// 预览换图各有各的时机，加起来可能同一帧落好几张。1 张 = 一帧之内
  /// 不管来几条来源，只有一条能上传，其余排到下一帧。
  static const int maxPerFrame = 1;
  static int _frameUsed = 0;
  static bool _frameWindow = false;

  /// 申请一个「本帧纹理上传名额」。false = 这一帧已经满了，调用方排到下一帧。
  ///
  /// 窗口在每个 post-frame 回调里翻页：一帧内无论谁申请，只认前 [maxPerFrame] 个。
  static bool takeUploadSlot() {
    if (!_frameWindow) {
      _frameWindow = true;
      _frameUsed = 0;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _frameWindow = false;
        _frameUsed = 0;
      });
    }
    if (_frameUsed >= maxPerFrame) return false;
    _frameUsed++;
    return true;
  }

  /// 预览换图也走同一条「时间闸」。
  ///
  /// 只卡帧配额的话，165Hz 屏上「一帧一张」连着几帧就是每秒上百张纹理，
  /// 和卡片入场叠在一起照样是尖峰。这里复用网格入场的 [_nextAt]，
  /// 让「卡片入场」与「预览换图」两条来源共用同一个最少间隔。
  static Future<void> awaitGap() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final wait = _nextAt - now;
    if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
    _nextAt = DateTime.now().millisecondsSinceEpoch + _gapMs;
  }

  /// 手还在动时的等待定时器：先压住队列，交互窗口过去再放行。
  static Timer? _holdTimer;

  /// 「还没到下一张的时刻」的等待定时器。必须留引用：网格被销毁（切页、
  /// 关预览、测试里换掉整棵树）时如果不取消，它会挂在事件循环上——
  /// `flutter_test` 会在用例结束时报「A Timer is still pending」。
  static Timer? _gapTimer;

  static double _emaMs = 0;

  /// 光栅线程自身的耗时。纹理上传的代价直接落在这里，比总帧耗时（含 vsync）
  /// 更适合做「还能不能再快一张」的判据。
  static double _rasterEmaMs = 0;
  static bool _watching = false;

  /// 「慢出图」窗口：深位置恢复、拖滚动条大跨度跳位之后，视口里那一屏卡片
  /// 会同时要图。正常配额是每帧 1–3 张，在这台机器上仍然会在 300ms 内往
  /// 驱动里塞进几十张纹理——事件日志里那条 `nvwgf2umx.dll 0xC0000005` 就是
  /// 这条路径攒出来的。窗口期内改成「每 96ms 一张」（约 10.4 张/秒），出图慢
  /// 一点，但不再有纹理尖峰。
  ///
  /// 这里原来的值是 34ms：那是按「每帧几张」的老口径写的，改成时间闸之后
  /// 34 < 正常档 56，反而比正常还密（29 张/秒 vs 17.9 张/秒）——所谓「慢
  /// 出图」实际在加速上传。S8 切页时崩在纹理上传，正是这条路径。
  static DateTime _slowUntil = DateTime.fromMillisecondsSinceEpoch(0);
  static const int slowGapMs = 96;

  static bool get _slow => DateTime.now().isBefore(_slowUntil);

  /// 进入「慢出图」窗口。
  static void slow([Duration d = const Duration(milliseconds: 700)]) {
    final until = DateTime.now().add(d);
    if (until.isAfter(_slowUntil)) _slowUntil = until;
  }

  static int get queued => _queue.length;

  /// 开始读帧时间。第一次 schedule 时自动挂上，之后一直挂着——
  /// 这个回调是引擎已有的统计出口，不开 trace 也几乎不花钱。
  static void _watch() {
    if (_watching) return;
    _watching = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  static void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      final ms = t.totalSpan.inMicroseconds / 1000.0;
      final raster = t.rasterDuration.inMicroseconds / 1000.0;
      // EMA：只关心「最近这一阵子是不是开始吃紧了」，偶发一帧尖峰不降档。
      _emaMs = _emaMs == 0 ? ms : _emaMs * 0.85 + ms * 0.15;
      _rasterEmaMs =
          _rasterEmaMs == 0 ? raster : _rasterEmaMs * 0.85 + raster * 0.15;
    }
  }

  /// 手是否还在滚动/拖动。
  ///
  /// 不只看交互宽限：滚动条拖动的「降级态」（`scrubbing`）从按下一直持续到
  /// 冷却结束，比逐次指针事件更可靠。宽限调短后哪怕两次移动之间隔得久一点，
  /// 只要还在拖，入场就一张都不放。
  static bool get _handBusy =>
      TaskScheduler.instance.interacting || ThumbEngine.scrubbing;

  /// 排队执行 [f]：进队后由 [_arm] 按「时间间隔」一张一张放出去。
  static void schedule(void Function() f) {
    _watch();
    _queue.add(f);
    _arm();
  }

  /* ---------------- 集合封面快档 ----------------
     封面格成品宽封顶 256，单张纹理像素量约为网格 480 档的四分之一，
     同一光栅预算下间隔可按比例收紧：正常档 20ms→6ms，降档时随
     [_gapMs] 同步放大（慢窗口 96→32），安全阀不拆。旧口径封面与
     网格共用 20ms/张串行，一屏 80 格末格光贴图就等 1.6 秒。 */
  static final List<void Function()> _coverQueue = <void Function()>[];
  static bool _coverRunning = false;
  static int get _coverGapMs => (_gapMs / 3).ceil().clamp(6, 32);

  /// 每 tick 放几格：4 格 256 档 ≈ 1 格 512 档的像素量，与网格
  /// 「一帧一张」同预算。旧口径封面也吃每帧 1 张名额，80 格在
  /// 60Hz 屏光排队就 1.3 秒——骨架阶段的大头其实在这里。
  /// 光栅吃紧（[_gapMs] 降档）时批量同步收回 2/1，安全阀不拆。
  static int get _coverBatch => _gapMs >= 48 ? 1 : (_gapMs >= 28 ? 2 : 4);

  static void scheduleCover(void Function() f) {
    _watch();
    _coverQueue.add(f);
    _drainCover();
  }

  static Future<void> _drainCover() async {
    if (_coverRunning) return;
    _coverRunning = true;
    try {
      while (_coverQueue.isNotEmpty) {
        // 手在滚封面墙：与普通队列同口径按住，松手再铺，不在拖动帧上传。
        if (_handBusy) {
          await Future<void>.delayed(const Duration(milliseconds: 90));
          continue;
        }
        var n = _coverBatch;
        while (n-- > 0 && _coverQueue.isNotEmpty) {
          final f = _coverQueue.removeAt(0);
          try {
            f();
          } catch (_) {}
        }
        await Future<void>.delayed(Duration(milliseconds: _coverGapMs));
      }
    } finally {
      _coverRunning = false;
    }
  }

  /// 缓存命中专用：滚动/交互期也放行，按 [_fastGapMs] 串行铺。
  static void scheduleFast(void Function() f) {
    _watch();
    _fastQueue.add(f);
    _drainFast();
  }

  static Future<void> _drainFast() async {
    if (_fastRunning) return;
    _fastRunning = true;
    try {
      while (_fastQueue.isNotEmpty) {
        // 预览打开：卡片没人看，直接清掉，不和预览抢纹理。
        if (TaskScheduler.instance.hasFocus) {
          _fastQueue.clear();
          break;
        }
        // 与普通闸门共用「一帧最多一张」的名额：快车道再急，也不和预览
        // 换图/正常入场在同一帧里叠两张纹理。
        if (!takeUploadSlot()) {
          SchedulerBinding.instance.ensureVisualUpdate();
          // 等这一帧结束再试；窗口最小化时没有帧，用超时兜底，绝不空转。
          await Future.any<void>(<Future<void>>[
            SchedulerBinding.instance.endOfFrame,
            Future<void>.delayed(const Duration(milliseconds: 32)),
          ]);
          continue;
        }
        final f = _fastQueue.removeAt(0);
        try {
          f();
        } catch (_) {
          // 单张失败不影响后面的卡片。
        }
        await Future<void>.delayed(Duration(milliseconds: _fastGapMs));
      }
    } finally {
      _fastRunning = false;
    }
  }

  /// 交互期把队列按住，交互结束后再按时间间隔放行。
  ///
  /// 已经解好的图只差一次 `setState` 和一次纹理上传；一次放几十张出去，
  /// 光栅线程会在拖动帧里上传纹理——用户看到的就是「拖到一半顿一下」。
  /// 这里不丢弃，只是把「入场」推迟到用户松手之后。
  static void _holdUntilQuiet() {
    _holdTimer?.cancel();
    _holdTimer = Timer(const Duration(milliseconds: 90), () {
      _holdTimer = null;
      if (_queue.isEmpty) return;
      if (_handBusy) {
        _holdUntilQuiet();
        return;
      }
      _arm();
    });
  }

  /// 按「时间间隔」放行：一张一张来，密度由 [_gapMs] 定。
  ///
  /// 不用「每帧几张」：这台屏 165Hz，3 张/帧等于 495 张/秒的纹理上传，
  /// 60Hz 屏上同样的配额只有 180 张/秒——同一个常数在两种屏上差 2.75 倍。
  /// 帧率越高越危险，这件事只能按时间表达。
  static void _arm() {
    if (_armed) return;
    _armed = true;
    final now = DateTime.now().millisecondsSinceEpoch;
    final wait = _nextAt - now;
    if (wait > 0) {
      // 还没到下一张的时刻：等够了再来。等待不占帧。
      _gapTimer?.cancel();
      _gapTimer = Timer(Duration(milliseconds: wait), () {
        _gapTimer = null;
        _armed = false;
        if (_queue.isEmpty) return;
        _arm();
      });
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _armed = false;
      // 用户正拖着滚动条 / 滚轮还在滚：这一帧一张都不放。
      if (_handBusy) {
        _holdUntilQuiet();
        return;
      }
      if (_queue.isEmpty) return;
      // 每帧最多 1 张：本帧名额用完了就排到下一帧，绝不在同一帧里连放。
      // 名额被预览换图先占掉时同样让路——两条来源共用这一个计数器。
      if (!takeUploadSlot()) {
        SchedulerBinding.instance.ensureVisualUpdate();
        _arm();
        return;
      }
      final f = _queue.removeAt(0);
      try {
        f();
      } catch (_) {
        // 单个卡片刷新失败不该影响队列里其它卡片。
      }
      _nextAt = DateTime.now().millisecondsSinceEpoch + _gapMs;
      if (_queue.isNotEmpty) _arm();
    });
  }

  /// 视口整体换掉（切视图、换目录）时清空，避免旧卡片的回调拖住新卡片。
  static void reset() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _gapTimer?.cancel();
    _gapTimer = null;
    _armed = false;
    _queue.clear();
    _fastQueue.clear();
    _coverQueue.clear();
    _nextAt = 0;
    _frameUsed = 0;
    _frameWindow = false;
  }
}
