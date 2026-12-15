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

  /// 最快节奏：帧还很轻的时候每帧放行 3 张。
  static const int maxPerFrame = 3;

  /// 最慢节奏：帧已经在预算边缘时也要放 1 张，否则一屏图永远出不来。
  static const int minPerFrame = 1;

  /// 总帧耗时 EMA 超过这个值就降档（16.7ms 是 60Hz 预算，本机 165Hz 约 6ms，
  /// 取 8ms 作「开始吃紧」的界线）。
  static const double _tightMs = 8.0;

  /// 超过这个值说明已经在掉帧了，直接降到最慢档。
  static const double _badMs = 14.0;

  static int _budget = maxPerFrame;
  static int _quota = maxPerFrame;
  static final List<void Function()> _queue = <void Function()>[];
  static bool _armed = false;

  /// 手还在动时的等待定时器：先压住队列，交互窗口过去再放行。
  static Timer? _holdTimer;

  static double _emaMs = 0;
  static bool _watching = false;

  /// 「慢出图」窗口：深位置恢复、拖滚动条大跨度跳位之后，视口里那一屏卡片
  /// 会同时要图。正常配额是每帧 1–3 张，在这台机器上仍然会在 300ms 内往
  /// 驱动里塞进几十张纹理——事件日志里那条 `nvwgf2umx.dll 0xC0000005` 就是
  /// 这条路径攒出来的。窗口期内改成「每 34ms 一张」（约 29 张/秒），出图慢
  /// 一点，但不再有纹理尖峰。
  static DateTime _slowUntil = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _slowArmed = false;
  static const int slowGapMs = 34;

  static bool get _slow => DateTime.now().isBefore(_slowUntil);

  /// 进入「慢出图」窗口。
  static void slow([Duration d = const Duration(milliseconds: 700)]) {
    final until = DateTime.now().add(d);
    if (until.isAfter(_slowUntil)) _slowUntil = until;
  }

  /// 每一次「放行」都会让下一次绘制多一张新纹理；配额按当前帧表现动态给。
  static int get quota => _slow ? minPerFrame : _quota;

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
      // EMA：只关心「最近这一阵子是不是开始吃紧了」，偶发一帧尖峰不降档。
      _emaMs = _emaMs == 0 ? ms : _emaMs * 0.85 + ms * 0.15;
    }
    if (_emaMs >= _badMs) {
      _quota = minPerFrame;
    } else if (_emaMs >= _tightMs) {
      _quota = 2;
    } else {
      _quota = maxPerFrame;
    }
  }

  /// 手是否还在滚动/拖动。
  ///
  /// 不只看交互宽限：滚动条拖动的「降级态」（`scrubbing`）从按下一直持续到
  /// 冷却结束，比逐次指针事件更可靠。宽限调短后哪怕两次移动之间隔得久一点，
  /// 只要还在拖，入场就一张都不放。
  static bool get _handBusy =>
      TaskScheduler.instance.interacting || ThumbEngine.scrubbing;

  /// 排队执行 [f]；本帧还有额度就立刻执行。
  static void schedule(void Function() f) {
    _watch();
    if (_slow) {
      _queue.add(f);
      _armSlow();
      return;
    }
    if (_budget > 0) {
      _budget--;
      f();
      _arm();
      return;
    }
    _queue.add(f);
    _arm();
  }

  /// 慢速档：按固定间隔一张一张放进下一帧，不再按帧配额放。
  static void _armSlow() {
    if (_slowArmed) return;
    _slowArmed = true;
    Timer(const Duration(milliseconds: slowGapMs), () {
      _slowArmed = false;
      if (_queue.isEmpty) return;
      // 手在动：慢速档也不放行，等交互窗口过去再说。
      if (_handBusy) {
        _holdUntilQuiet();
        return;
      }
      final f = _queue.removeAt(0);
      try {
        f();
      } catch (_) {
        // 单张失败不影响队列。
      }
      if (_queue.isNotEmpty) _armSlow();
    });
  }

  /// 交互期把队列按住，交互结束后再按帧配额放行。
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

  static void _arm() {
    if (_armed) return;
    _armed = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _armed = false;
      // 用户正拖着滚动条 / 滚轮还在滚：这一帧一张都不放。
      if (_handBusy) {
        _holdUntilQuiet();
        return;
      }
      // 每帧重新按最新 EMA 取配额：上一帧贵了，这一帧就少放几张。
      _budget = _quota;
      while (_budget > 0 && _queue.isNotEmpty) {
        _budget--;
        final f = _queue.removeAt(0);
        try {
          f();
        } catch (_) {
          // 单个卡片刷新失败不该影响队列里其它卡片。
        }
      }
      // 队列还有剩就继续排下一帧。
      if (_queue.isNotEmpty) _arm();
    });
  }

  /// 视口整体换掉（切视图、换目录）时清空，避免旧卡片的回调拖住新卡片。
  static void reset() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _queue.clear();
    _budget = _quota;
  }
}