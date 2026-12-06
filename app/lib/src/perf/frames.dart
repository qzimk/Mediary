import 'dart:async';
import 'dart:ui' show FramePhase;

import 'package:flutter/scheduler.dart';

import '../plat/trace.dart';

/// 帧时间采样器：只在 `MEDIARY_TRACE=1` 启动时开启，用来把「卡不卡」从
/// 体感变成可复算的数字。
///
/// 为什么需要它：滚动 / 开合预览这类交互的卡顿，肉眼只能分出「卡」和
/// 「不卡」，说不清是每帧都超预算（持续掉帧）还是偶发一帧 200ms（卡一下）。
/// 两者要改的地方完全不同，所以这里每 2 秒把 Buffer 里的帧压成一行
/// `FRAME ...` 写进 `_trace.log`：
///
/// * `p50 / p90 / p99 / max` —— 总帧耗时（build + raster），16.7ms 是 60Hz 预算；
/// * `build` / `raster` 的最大值 —— 分清是 Dart 侧重建贵还是 GPU 侧栅格贵；
/// * `jank` —— 超出 16.7ms 的帧数，直接看比例。
///
/// 采样本身不产生任何额外工作：`addTimingsCallback` 是引擎已有的回调，
/// 关闭时（正式版默认）连回调都不注册。
class FrameSampler {
  FrameSampler._();

  static bool _on = false;
  static final List<int> _total = <int>[];
  static final List<int> _build = <int>[];
  static final List<int> _raster = <int>[];

  /// 每次 flush 最多留这么多帧，防止某一秒真的雪崩时列表无限长。
  static const int _cap = 4096;

  static void start() {
    if (_on || !traceEnabled) return;
    _on = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    Timer.periodic(const Duration(seconds: 2), (_) => _flush());
  }

  static void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      if (_total.length >= _cap) break;
      _total.add(t.totalSpan.inMicroseconds);
      _build.add(t.buildDuration.inMicroseconds);
      _raster.add(t.rasterDuration.inMicroseconds);
      if (_segTotal.length < _cap) {
        _segTotal.add(t.totalSpan.inMicroseconds);
        _segBuild.add(t.buildDuration.inMicroseconds);
        _segRaster.add(t.rasterDuration.inMicroseconds);
      }
      final rasterMs = t.rasterDuration.inMicroseconds / 1000;
      // 光栅超过 30ms 就单独记一行：帧的 `wait` 变大，往往是**上一帧**的
      // 光栅还没交付（纹理上传 / 大图绘制），而不是这一帧 build 慢。没有
      // 这一行，`wait=110 build=0.8` 会被误读成「Dart 侧有同步阻塞」。
      if (rasterMs > 30) {
        traceLog('RASTER ms=${rasterMs.toStringAsFixed(1)}'
            ' build=${(t.buildDuration.inMicroseconds / 1000).toStringAsFixed(1)}');
      }
      // 单帧超过 100ms 时单独拆开：`wait` = 拿到 vsync 之后到真正开始 build
      // 之间的等待。这段大，说明 UI isolate 在帧外被别的同步活儿占着（不是
      // 组件建得慢）；`build` 大才是建树的锅。
      if (t.totalSpan.inMicroseconds > 100000) {
        final wait = t.timestampInMicroseconds(FramePhase.buildStart) -
            t.timestampInMicroseconds(FramePhase.vsyncStart);
        traceLog('SLOWFRAME wait=${(wait / 1000).toStringAsFixed(1)}'
            ' build=${(t.buildDuration.inMicroseconds / 1000).toStringAsFixed(1)}'
            ' raster=${rasterMs.toStringAsFixed(1)}'
            ' prevRaster=${_lastRasterMs.toStringAsFixed(1)}');
      }
      _lastRasterMs = rasterMs;
    }
  }

  static double _lastRasterMs = 0;

  /// 分段统计：定时 `_flush()` 每 2 秒把缓冲清空并写一行，跨场景归因就会串味
  /// （进页那一大坨重建会被算进"滚动"）。这里另存一份只由标记命令清空的累计，
  /// 让测试可以精确问"刚才这段交互到底掉没掉帧"。
  static final List<int> _segTotal = <int>[];
  static final List<int> _segBuild = <int>[];
  static final List<int> _segRaster = <int>[];

  /// 结束当前分段，写一行 `FRAMESEG tag=<tag> n= p50= p90= p99= max= buildMax= rasterMax=`。
  ///
  /// `buildMax` / `rasterMax` 是判责的关键：两个都小、`p99` 却大，说明这一帧
  /// 建树和光栅都不慢，是拿帧之后在**等**（合成器/驱动），不是产品逻辑。
  static void markSegment(String tag) {
    if (_segTotal.isEmpty) {
      traceLog('FRAMESEG tag=$tag n=0');
      return;
    }
    final total = List<int>.of(_segTotal)..sort();
    final buildMax = _segBuild.fold<int>(0, (a, b) => a > b ? a : b);
    final rasterMax = _segRaster.fold<int>(0, (a, b) => a > b ? a : b);
    traceLog(
      'FRAMESEG tag=$tag n=${total.length}'
      ' p50=${_ms(total, 0.50)} p90=${_ms(total, 0.90)} p99=${_ms(total, 0.99)}'
      ' max=${(total.last / 1000).toStringAsFixed(1)}'
      ' buildMax=${(buildMax / 1000).toStringAsFixed(1)}'
      ' rasterMax=${(rasterMax / 1000).toStringAsFixed(1)}',
    );
    _segTotal.clear();
    _segBuild.clear();
    _segRaster.clear();
  }

  static void _flush() {
    if (_total.isEmpty) return;
    final total = List<int>.of(_total)..sort();
    final buildMax = _build.fold<int>(0, (a, b) => a > b ? a : b);
    final rasterMax = _raster.fold<int>(0, (a, b) => a > b ? a : b);
    final jank = total.where((v) => v > 16700).length;
    // 最慢的 5 帧单独列出来：偶发尖峰比均值更能说明"卡那一下"。
    final worst = total.reversed.take(5).map((v) => (v / 1000).toStringAsFixed(1)).join(',');
    traceLog(
      'FRAME n=${total.length}'
      ' p50=${_ms(total, 0.50)} p90=${_ms(total, 0.90)} p99=${_ms(total, 0.99)}'
      ' max=${(total.last / 1000).toStringAsFixed(1)}'
      ' jank=$jank/${total.length}'
      ' buildMax=${(buildMax / 1000).toStringAsFixed(1)}'
      ' rasterMax=${(rasterMax / 1000).toStringAsFixed(1)}'
      ' worst=[$worst]',
    );
    _total.clear();
    _build.clear();
    _raster.clear();
  }

  static String _ms(List<int> sorted, double q) {
    final i = ((sorted.length - 1) * q).round();
    return (sorted[i] / 1000).toStringAsFixed(1);
  }
}

/// 一段同步代码的耗时取证：只在 trace 开启时计时，超过阈值写一行
/// `SPAN <名字> ms=`。
///
/// 用途：`FRAME build=1022ms` 这种数字只能说明「UI isolate 有一秒没动弹」，
/// 说不出是哪一段同步活儿。把可疑的几步分别包起来，日志里谁慢一眼就能看出来。
T traceSpan<T>(String name, T Function() body, {int thresholdMs = 20}) {
  if (!traceEnabled) return body();
  final sw = Stopwatch()..start();
  final r = body();
  sw.stop();
  final ms = sw.elapsedMilliseconds;
  if (ms >= thresholdMs) traceLog('SPAN $name ms=$ms');
  return r;
}

/// 异步版：把「等一份数据回来」的整段时间量出来（含 isolate 解析）。
Future<T> traceAwait<T>(String name, Future<T> future, {int thresholdMs = 50}) async {
  if (!traceEnabled) return future;
  final sw = Stopwatch()..start();
  final r = await future;
  sw.stop();
  final ms = sw.elapsedMilliseconds;
  if (ms >= thresholdMs) traceLog('SPAN $name ms=$ms');
  return r;
}

/// 卡片 / 网格 build 探针：只在 trace 开启时统计「这一帧里卡片 build 一共
/// 花了多少毫秒、建了几张」。
///
/// 为什么要单独量这一段：滚动进没缓存的区域时，实测出现过 build 单帧
/// 768ms 的硬停（`FRAME ... buildMax=768.6`），而同一窗口的光栅只有 6ms。
/// 也就是说卡顿 100% 在 Dart 侧的构建里，跟 GPU、解码都没关系。这里把
/// 「多少张卡 × 每张多贵」量出来，才能判断是该减少重建次数还是该让单张
/// 卡更便宜。
class BuildProbe {
  BuildProbe._();

  /// trace 关着时连 `Stopwatch` 都不建（正式版零开销）。
  static final bool on = traceEnabled;

  static final Map<String, int> _ms = <String, int>{};
  static int _n = 0;
  static bool _pending = false;

  /// 一段 build 结束（微秒）。`tag` 用来分清是卡片、网格还是整棵 shell。
  static void add(int micros, {String tag = 'card'}) {
    if (!traceEnabled) return;
    _ms[tag] = (_ms[tag] ?? 0) + micros ~/ 1000;
    _n++;
    if (_pending) return;
    _pending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final parts = _ms.entries.map((e) => '${e.key}=${e.value}').join(' ');
      final n = _n;
      _ms.clear();
      _n = 0;
      _pending = false;
      if (parts.isEmpty) return;
      final total = parts
          .split(' ')
          .map((p) => int.tryParse(p.split('=').last) ?? 0)
          .fold<int>(0, (a, b) => a + b);
      if (total >= 24) traceLog('BUILD n=$n $parts');
    });
  }
}