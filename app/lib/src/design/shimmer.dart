import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../plat/trace.dart';

/// 载入占位：一道低对比高光扫过底色块。
///
/// 为什么不继续用转圈：一屏 120 张卡各转一个 14px 的圈，加起来是一片
/// 噪点，读者看到的是「很多小东西在动」，而不是「这块地方马上有图」。
/// 一道慢速扫光只在整片上表达一次「正在来」，同样一眼看懂，但安静得多。
/// 这也是 Image Browse Opus（shimmer placeholder）与 Immich（低成本占位、
/// 不抢注意力）共同的取舍。
///
/// 尊重系统「减少动画」：关掉动效时它退化成什么都不画，底下的色块自己
/// 就是占位。
///
/// 性能：所有占位块共用一条时钟。
///
/// 一屏几十个占位，如果每个都持一个 `AnimationController..repeat()`，就是
/// 几十条独立时间线在按帧驱动、几十个 RepaintBoundary 各自重画，即使画面
/// 看上去是静止的，引擎仍会一直出帧把显卡和 CPU 顶满（实测空载 165 fps）。
/// 这里改成整棵树上只有一条 [Ticker]，全部占位块只订阅同一个相位值；
/// 没有占位块存活时时钟直接停掉，界面重新回到 0 帧。外观完全不变。
class Shimmer extends StatefulWidget {
  const Shimmer({
    super.key,
    this.period = const Duration(milliseconds: 1600),
    this.highlight = const Color(0x14FFFFFF),
  });

  final Duration period;
  final Color highlight;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> {
  @override
  void initState() {
    super.initState();
    _ShimmerClock.acquire();
  }

  @override
  void dispose() {
    _ShimmerClock.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduced) return const SizedBox.shrink();
    // 滚动 / 拖滚动条期间：整面都是占位，扫光在快速位移里根本看不清，
    // 但几十个占位块的渐变仍会每帧重画一遍。这时退回静态底色（底下那层
    // 明度渐变本身就是占位），松手 180ms 后自动恢复扫光。
    return ValueListenableBuilder<bool>(
      valueListenable: _ShimmerClock.quiet,
      builder: (context, quiet, _) {
        if (quiet) return const SizedBox.shrink();
        return IgnorePointer(
          child: RepaintBoundary(
            child: ValueListenableBuilder<double>(
              valueListenable: _ShimmerClock.phase,
              builder: (context, phase, _) {
                final t = phase * 2.8 - 1.4; // -1.4 → 1.4，扫出画面外再回
                return DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment(t - 0.55, -1),
                      end: Alignment(t + 0.55, 1),
                      colors: [
                        Colors.transparent,
                        widget.highlight,
                        Colors.transparent,
                      ],
                      stops: const [0.34, 0.5, 0.66],
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// 当前活着的占位块数量（诊断用：0 表示扫光时钟应当已停）。
int get shimmerLive => _ShimmerClock.liveCount;

/// 滚动 / 拖动滚动条期间关掉扫光（静态占位），停手后恢复。
void setShimmerQuiet(bool quiet) => _ShimmerClock.quiet.value = quiet;

/// 全局扫光时钟：一条 Ticker 驱动所有占位块。
class _ShimmerClock {
  _ShimmerClock._();

  static const int _periodMs = 1600;
  /// 扫光的推进步长：约 30fps。
  ///
  /// 扫光是 1.6 秒走完一遍的低频装饰，按屏幕刷新率（这台是 165Hz）每帧
  /// 推进，等于为了看不见的平滑度多付 5 倍的重绘：一屏 20 多个占位块、
  /// 每块每帧各自建一次 `LinearGradient` 着色器，实测把空载帧时间从 1.3ms
  /// 顶到 5.7ms 且永不出帧（165fps 常驻）。锁到 30fps 后观感一致，占位期
  /// 的每帧成本降到 1ms 量级，留给真正要用的滚动/解码。
  static const int _stepMs = 32;
  static final ValueNotifier<double> phase = ValueNotifier<double>(0);

  /// 全局「动效静音」闸门：滚动/拖动期间置真。
  ///
  /// 由缩略图引擎在滚动起止时开合，这样 design 层不需要反过来依赖引擎。
  static final ValueNotifier<bool> quiet = ValueNotifier<bool>(false);
  static final Stopwatch _watch = Stopwatch();
  static Ticker? _ticker;
  static int _users = 0;
  /// 上一次推进相位时的毫秒数（-1 表示还没推进过）。
  static int _lastStep = -1;
  /// 是否已挂上静音闸门的监听（`quiet` 是常驻单例，只挂一次）。
  static bool _watchesQuiet = false;

  /// 存活占位块数量。用于确认「静止界面不该有活着的占位」。
  static int get liveCount => _users;

  static void acquire() {
    _users++;
    if (_ticker != null) return;
    _watch
      ..reset()
      ..start();
    _lastStep = -1;
    if (!_watchesQuiet) {
      _watchesQuiet = true;
      quiet.addListener(_applyQuiet);
    }
    _ticker = Ticker((_) {
      // 静音期间（滚动 / 拖滚动条）根本不推进相位：占位块已经退回静态
      // 底色，再算相位只是给几十个不可见的 widget 白送一次重建。
      if (quiet.value) return;
      final ms = _watch.elapsedMilliseconds % _periodMs;
      final last = _lastStep;
      // 回绕（ms 变小）时立刻推进；否则按 _stepMs 跳帧推进。
      if (last >= 0 && ms >= last && ms - last < _stepMs) return;
      _lastStep = ms;
      phase.value = ms / _periodMs;
    })..start();
    traceLog('SHIMMER on live=$_users');
  }

  /// 静音时把 Ticker 真正停掉，不是「每帧进来判一次再 return」。
  ///
  /// 只要 Ticker 还活着一帧不落地地跑，引擎就始终有转场回调，会按垂直同步
  /// 出帧（这是「静止界面也在 165fps 空转」的机制）。停掉之后滚动期间是
  /// 真 0 帧，GPU 全留给滚动本身。
  static void _applyQuiet() {
    final t = _ticker;
    if (t == null) return;
    if (quiet.value) {
      if (t.isActive) t.stop();
    } else if (!t.isActive && _users > 0) {
      // 恢复扫光：这一步不重置相位，让高光从当前进度继续走。
      _lastStep = -1;
      t.start();
    }
  }

  static void release() {
    if (_users > 0) _users--;
    if (_users > 0) return;
    _users = 0;
    _ticker?.dispose();
    _ticker = null;
    _watch.stop();
    // 归零：下次重新出现时从左侧扫入，不会突然跳相位。
    phase.value = 0;
    _lastStep = -1;
    traceLog('SHIMMER off live=0');
  }
}