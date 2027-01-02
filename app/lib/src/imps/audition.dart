// MED-IARY CONTRACT
// 职责：Audition selection: the audio equivalent of the cover algorithm.
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Audition selection: the audio equivalent of the cover algorithm.
///
/// A waveform is not a cover. What identifies a sound file is *a segment you
/// can recognise in two seconds*, so we pick the most representative window
/// from the real amplitude envelope instead of always starting at 0:00.
///
/// Pure Dart over a peak envelope → unit-testable without Web Audio.
library;

import 'dart:math' as math;

class Audition {
  const Audition({
    required this.startSeconds,
    required this.endSeconds,
    required this.score,
    required this.reason,
  });

  final double startSeconds;
  final double endSeconds;
  final double score;
  final String reason;

  double get lengthSeconds => endSeconds - startSeconds;

  @override
  String toString() =>
      '${startSeconds.toStringAsFixed(1)}–${endSeconds.toStringAsFixed(1)}s '
      'score=${score.toStringAsFixed(3)} ($reason)';
}

/// How long an audition should be. Long enough to recognise a melody or a
/// voice, short enough to be a glance.
const double kAuditionSeconds = 8.0;

/// Pick the most representative window from a normalized peak envelope.
///
/// [peaks] are 0..1 amplitudes sampled evenly across the whole file.
/// Scoring favours a window that is loud but *dynamic* (music, speech) over a
/// steady wall of sound (noise, hum) or a near-silent intro.
Audition pickAudition(
  List<double> peaks,
  double durationSeconds, {
  double windowSeconds = kAuditionSeconds,
}) {
  if (peaks.isEmpty || !durationSeconds.isFinite || durationSeconds <= 0) {
    return const Audition(
      startSeconds: 0,
      endSeconds: 0,
      score: 0,
      reason: 'no-envelope',
    );
  }

  final window = math.min(windowSeconds, durationSeconds);
  // Very short files: the whole thing is the audition.
  if (durationSeconds <= window + 0.5) {
    return Audition(
      startSeconds: 0,
      endSeconds: durationSeconds,
      score: 1,
      reason: 'whole-file',
    );
  }

  final n = peaks.length;
  final perSecond = n / durationSeconds;
  final winSamples = math.max(3, (window * perSecond).round());
  // Skip the very beginning (fade-in / silence) unless nothing better exists.
  final firstStart = math.min(n - winSamples, (0.04 * n).round());
  final lastStart = n - winSamples;
  final step = math.max(1, (winSamples / 3).round());

  var bestScore = -1.0;
  var bestStart = firstStart;
  var bestEnergy = 0.0;
  var bestDynamic = 0.0;
  var bestSteady = 0.0;

  for (var s = firstStart; s <= lastStart; s += step) {
    var sum = 0.0, sumSq = 0.0;
    var active = 0;
    for (var i = s; i < s + winSamples; i++) {
      final v = peaks[i];
      sum += v;
      sumSq += v * v;
      if (v > 0.08) active++;
    }
    final mean = sum / winSamples;
    final variance = math.max(0.0, sumSq / winSamples - mean * mean);
    final std = math.sqrt(variance);
    final activeRatio = active / winSamples;

    // Loud enough to hear, but not a clipped constant wall.
    final energy = (mean / 0.55).clamp(0.0, 1.0);
    // Dynamics: music and speech breathe; a hum does not.
    final dynamic = (std / 0.22).clamp(0.0, 1.0);
    // Penalise a window that never moves at all.
    final steadyPenalty = std < 0.012 ? 0.35 : 1.0;
    // Penalise mostly-silent windows.
    final silencePenalty = activeRatio < 0.35 ? 0.4 : 1.0;
    // Slight preference for earlier material: intros identify a track faster
    // than an outro, all else equal.
    final positionBias = 1 - 0.12 * (s / math.max(1, lastStart));

    final score = (energy * 0.45 + dynamic * 0.35 + activeRatio * 0.20) *
        steadyPenalty *
        silencePenalty *
        positionBias;

    if (score > bestScore) {
      bestScore = score;
      bestStart = s;
      bestEnergy = energy;
      bestDynamic = dynamic;
      bestSteady = steadyPenalty;
    }
  }

  final start = bestStart / perSecond;
  final end = math.min(durationSeconds, start + window);
  final reasons = <String>[
    if (bestEnergy > 0.6) 'loud',
    if (bestDynamic > 0.5) 'dynamic',
    if (bestSteady < 1) 'steady-penalty',
    if (bestScore < 0.2) 'quiet-file',
  ];

  return Audition(
    startSeconds: start,
    endSeconds: end,
    score: bestScore,
    reason: reasons.isEmpty ? 'average' : reasons.join(','),
  );
}

/// Reduce raw PCM samples to a normalized peak envelope of [buckets] bars.
/// Used by the Web Audio path; kept here so the reduction is testable too.
List<double> envelopeFromSamples(
  List<double> samples,
  int buckets,
) {
  if (samples.isEmpty || buckets <= 0) return const [];
  final out = List<double>.filled(buckets, 0);
  final per = samples.length / buckets;
  var maxPeak = 1e-9;
  for (var b = 0; b < buckets; b++) {
    final from = (b * per).floor();
    final to = math.min(samples.length, ((b + 1) * per).ceil());
    var peak = 0.0;
    // RMS-ish: peak alone makes every bar look full on loud masters.
    var sumSq = 0.0;
    var count = 0;
    for (var i = from; i < to; i++) {
      final v = samples[i].abs();
      if (v > peak) peak = v;
      sumSq += v * v;
      count++;
    }
    final rms = count == 0 ? 0.0 : math.sqrt(sumSq / count);
    final value = peak * 0.55 + rms * 0.45;
    out[b] = value;
    if (value > maxPeak) maxPeak = value;
  }
  for (var b = 0; b < buckets; b++) {
    out[b] = (out[b] / maxPeak).clamp(0.0, 1.0);
  }
  return out;
}
