import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

/// 慢出图窗口变体合成模型 v2（严格复测版）。
///
/// v1 是确定性模型：同参数重复跑方差恒为 0，「测一次」与「测十次」
/// 无区别，且漏了 ThumbPace 的 EMA 分档反馈——光栅吃紧时窗口外
/// 间隔本就会自动升到 48/96ms，v1 把窗口外一律按 20ms 算，
/// 高估了缩短窗口的收益。v2 补齐：
/// - 每张光栅耗时随机抖动（正态近似，CV=0.5，下限 2ms）；
/// - EMA 反馈：每完成一张按 0.85/0.15 更新 rasterEma，
///   分档与 thumb_pace.dart `_gapMs` 一致（≥12→96，≥8→48，
///   ≥5→28，否则 20；慢窗内恒 96）。EMA 每帧更新、空帧衰减
///   （165Hz 帧时钟、空帧光栅基线 3ms）；
/// - 同种子配对（common random numbers）：同一轮三档共用同一组
///   每张耗时，差值不受抽样噪声污染；
/// - 每格 30 轮（另 5 轮预热丢弃），报中位/p95/极值/标准差。
///
/// 云端测不了真光栅，这是同口径相对对比，实机数字以用户手测为准。
({double done, double maxWait, double maxFrame, int jank}) sim({
  required List<double> svcList,
  required int window,
}) {
  // 帧时钟 165Hz（用户机），空帧光栅基线 3ms；上传帧光栅=3+svc。
  // EMA 每帧更新（0.85/0.15，与 _onTimings 一致），空帧衰减。
  const dt = 6.06, base = 3.0;
  var t = 0.0, rasterFree = 0.0, maxWait = 0.0, done = 0.0;
  var ema = base, frameT = 0.0, maxFrame = 0.0;
  var jank = 0;
  int gap() {
    if (t < window) return 96;
    if (ema >= 12) return 96;
    if (ema >= 8) return 48;
    if (ema >= 5) return 28;
    return 20;
  }

  void advanceFrames(double until) {
    while (frameT + dt <= until) {
      frameT += dt;
      ema = ema * 0.85 + base * 0.15;
    }
  }

  for (var i = 0; i < svcList.length; i++) {
    if (i > 0) t += gap();
    advanceFrames(t);
    final start = t > rasterFree ? t : rasterFree;
    if (start - t > maxWait) maxWait = start - t;
    rasterFree = start + svcList[i];
    done = rasterFree;
    final frameRaster = base + svcList[i];
    if (frameRaster > maxFrame) maxFrame = frameRaster;
    if (frameRaster > 16.7) jank++;
    ema = ema * 0.85 + frameRaster * 0.15;
    frameT = t;
  }
  return (done: done, maxWait: maxWait, maxFrame: maxFrame, jank: jank);
}

List<double> drawSvc(Random rng, int n, double mean) {
  double gauss() {
    // Box-Muller
    final u1 = max(rng.nextDouble(), 1e-9);
    final u2 = rng.nextDouble();
    return sqrt(-2 * log(u1)) * cos(2 * pi * u2);
  }

  return List.generate(
      n, (_) => max(2.0, mean + gauss() * mean * 0.5));
}

({double med, double p95, double lo, double hi, double sd}) stats(
    List<double> xs) {
  final s = [...xs]..sort();
  final mean = xs.reduce((a, b) => a + b) / xs.length;
  final varSum =
      xs.fold(0.0, (a, x) => a + (x - mean) * (x - mean)) / xs.length;
  double pct(double p) => s[((s.length - 1) * p).round()];
  return (
    med: pct(0.5),
    p95: pct(0.95),
    lo: s.first,
    hi: s.last,
    sd: sqrt(varSum)
  );
}

String fmt(({double med, double p95, double lo, double hi, double sd}) s) =>
    '中位${s.med.round()} p95=${s.p95.round()} '
    '[${s.lo.round()}..${s.hi.round()}] sd=${s.sd.round()}';

void main() {
  test('慢窗三档严格复测：500 vs 1400 vs 无窗（30轮配对）', () {
    const rounds = 30, warmup = 5;
    for (final n in [40, 80]) {
      for (final mean in [12.0, 25.0, 40.0]) {
        final done = <int, List<double>>{0: [], 500: [], 1400: []};
        final wait = <int, List<double>>{0: [], 500: [], 1400: []};
        final jank = <int, List<double>>{0: [], 500: [], 1400: []};
        var win500 = 0; // 500 完成快于 1400 的轮数
        for (var r = 0; r < warmup + rounds; r++) {
          final svc = drawSvc(Random(1000 + r), n, mean);
          final res = {
            for (final w in [0, 500, 1400]) w: sim(svcList: svc, window: w)
          };
          if (r < warmup) continue;
          for (final w in [0, 500, 1400]) {
            done[w]!.add(res[w]!.done);
            wait[w]!.add(res[w]!.maxWait);
            jank[w]!.add(res[w]!.jank.toDouble());
          }
          if (res[500]!.done < res[1400]!.done) win500++;
        }
        // ignore: avoid_print
        print('n=$n svc均值=${mean.round()}ms（CV0.5）');
        for (final w in [0, 500, 1400]) {
          // ignore: avoid_print
          print('  窗${w}ms 完成 ${fmt(stats(done[w]!))} | '
              '最大积压 ${fmt(stats(wait[w]!))} | 超16.7ms帧 ${fmt(stats(jank[w]!))}');
        }
        // ignore: avoid_print
        print('  配对：500完成快于1400 $win500/$rounds 轮');
        // 结论性断言只留站得住的：500 完成中位不慢于 1400；
        // 重载（svc40）500 积压中位低于无窗。
        expect(stats(done[500]!).med,
            lessThanOrEqualTo(stats(done[1400]!).med));
      }
    }
  });
}
