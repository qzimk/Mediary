// MED-IARY CONTRACT
// 职责：Cover selection: score candidate frames / crops so the thumbnail is the
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Cover selection: score candidate frames / crops so the thumbnail is the
/// most representative view of a file, not an arbitrary moment or a centered
/// slice.
///
/// Pure Dart over RGBA pixels, so the scoring rules are unit-testable without
/// a browser. `thumbs.dart` supplies the candidates (video frames at several
/// timestamps, image crop windows); this file only ranks them.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// One scored candidate. [score] is higher-is-better; [reasons] is a compact
/// explanation for debugging / acceptance notes, never shown in the UI.
class CoverScore {
  const CoverScore({
    required this.score,
    required this.sharpness,
    required this.exposure,
    required this.contrast,
    required this.colorfulness,
    required this.entropy,
    required this.subjectMass,
    required this.reasons,
  });

  final double score;
  final double sharpness;
  final double exposure;
  final double contrast;
  final double colorfulness;
  final double entropy;
  final double subjectMass;
  final String reasons;

  @override
  String toString() =>
      'score=${score.toStringAsFixed(3)} sharp=${sharpness.toStringAsFixed(2)} '
      'expo=${exposure.toStringAsFixed(2)} contrast=${contrast.toStringAsFixed(2)} '
      'color=${colorfulness.toStringAsFixed(2)} entropy=${entropy.toStringAsFixed(2)} '
      'subject=${subjectMass.toStringAsFixed(2)} ($reasons)';
}

/// Weights are deliberately readable: these are the product decisions about
/// what "a good cover" means for Mediary.
class CoverWeights {
  const CoverWeights({
    this.sharpness = 0.30,
    this.exposure = 0.18,
    this.contrast = 0.14,
    this.colorfulness = 0.12,
    this.entropy = 0.10,
    this.subject = 0.16,
  });

  final double sharpness;
  final double exposure;
  final double contrast;
  final double colorfulness;
  final double entropy;
  final double subject;
}

/// Downscale target for analysis. 64×64 keeps a 4K frame cheap to score while
/// preserving enough structure for sharpness and subject detection.
const int kAnalysisSize = 64;

/// Score an RGBA frame. Pixels must be straight (non-premultiplied) RGBA,
/// row-major, length = width * height * 4.
CoverScore scoreFrame(
  Uint8List rgba,
  int width,
  int height, {
  CoverWeights weights = const CoverWeights(),
}) {
  final gray = _luminance(rgba, width, height);
  // Multi-scale sharpness: sensor noise looks "sharp" per-pixel but collapses
  // when downsampled, whereas real edges survive. Combining both scales stops
  // noisy frames from outscoring genuinely crisp ones.
  final fine = _sharpness(gray, width, height);
  final coarse = _sharpness(_downsample(gray, width, height, 4), width ~/ 4, height ~/ 4);
  final sharpness = (fine * 0.4 + coarse * 0.6).clamp(0.0, 1.0);
  final exposure = _exposure(gray);
  final contrast = _contrast(gray);
  final colorfulness = _colorfulness(rgba);
  final entropy = _entropy(gray);
  final subject = _subjectMass(gray, width, height);

  // Gate the obviously-bad frames instead of letting them win on one axis:
  // a black frame with high sharpness noise is still a black frame.
  var score = sharpness * weights.sharpness +
      exposure * weights.exposure +
      contrast * weights.contrast +
      colorfulness * weights.colorfulness +
      entropy * weights.entropy +
      subject * weights.subject;

  final penalties = <String>[];
  if (exposure < 0.12) {
    score *= 0.25;
    penalties.add('black-frame');
  }
  if (contrast < 0.06) {
    score *= 0.45;
    penalties.add('flat');
  }
  if (sharpness < 0.05 && entropy < 0.25) {
    score *= 0.5;
    penalties.add('blank');
  }

  final reasons = <String>[
    if (sharpness > 0.55) 'sharp',
    if (exposure > 0.6) 'well-lit',
    if (colorfulness > 0.45) 'colorful',
    if (subject > 0.55) 'clear-subject',
    ...penalties,
  ];

  return CoverScore(
    score: score,
    sharpness: sharpness,
    exposure: exposure,
    contrast: contrast,
    colorfulness: colorfulness,
    entropy: entropy,
    subjectMass: subject,
    reasons: reasons.isEmpty ? 'average' : reasons.join(','),
  );
}

/// Pick the index of the best candidate. Ties prefer the earlier frame, which
/// biases videos toward the beginning of the action rather than the outro.
int pickBest(List<CoverScore> scores) {
  var best = 0;
  for (var i = 1; i < scores.length; i++) {
    if (scores[i].score > scores[best].score + 1e-9) best = i;
  }
  return best;
}

/// Candidate timestamps for a video of [durationSeconds].
///
/// Avoids the very start (often black / logo) and the very end (often fade to
/// black). For short clips fewer samples are needed; long clips get more so a
/// single establishing shot cannot dominate the choice.
List<double> videoCandidateTimes(double durationSeconds, {int maxSamples = 6}) {
  if (!durationSeconds.isFinite || durationSeconds <= 0) return const [0.5];
  final usable = durationSeconds;
  if (usable < 2) return [usable * 0.35];
  final count = usable < 8 ? 3 : (usable < 40 ? 4 : maxSamples);
  const start = 0.06; // skip leader / black opening
  const end = 0.86; // skip credits / fade out
  final out = <double>[];
  for (var i = 0; i < count; i++) {
    final t = count == 1 ? 0.4 : start + (end - start) * i / (count - 1);
    out.add((usable * t).clamp(0.05, math.max(0.05, usable - 0.05)));
  }
  return out;
}

/* ---------------- image crop selection ---------------- */

class CropRect {
  const CropRect(this.x, this.y, this.width, this.height, this.score);
  final double x; // 0..1, relative to source
  final double y;
  final double width;
  final double height;
  final double score;

  @override
  String toString() =>
      'crop(${x.toStringAsFixed(2)},${y.toStringAsFixed(2)},${width.toStringAsFixed(2)},${height.toStringAsFixed(2)}) '
      'score=${score.toStringAsFixed(3)}';
}

/// Choose the crop window with the most subject mass for a target aspect.
///
/// Used by "智能裁剪": instead of always cutting the middle square, slide a
/// window over the saliency map and keep the region where detail concentrates.
/// Falls back to a centered crop when the image has no clear structure.
CropRect bestCrop(
  Uint8List rgba,
  int width,
  int height, {
  double targetAspect = 1.0, // width / height
  int grid = 24,
}) {
  final gray = _luminance(rgba, width, height);
  final saliency = _saliency(gray, width, height, grid);

  // Largest rectangle of the requested aspect that fits the source.
  double cropW, cropH;
  final sourceAspect = width / height;
  if (sourceAspect > targetAspect) {
    cropH = 1.0;
    cropW = targetAspect / sourceAspect;
  } else {
    cropW = 1.0;
    cropH = sourceAspect / targetAspect;
  }

  final cols = math.max(1, (grid * (1 - cropW)).round());
  final rows = math.max(1, (grid * (1 - cropH)).round());
  final winW = math.max(1, (grid * cropW).round());
  final winH = math.max(1, (grid * cropH).round());

  var bestScore = -1.0;
  var bestX = 0, bestY = 0;
  for (var y = 0; y <= rows; y++) {
    for (var x = 0; x <= cols; x++) {
      var sum = 0.0;
      for (var j = 0; j < winH; j++) {
        final row = (y + j).clamp(0, grid - 1) * grid;
        for (var i = 0; i < winW; i++) {
          sum += saliency[row + (x + i).clamp(0, grid - 1)];
        }
      }
      // Slight center bias so equally-busy regions do not drift to a corner.
      final cx = (x + winW / 2) / grid - 0.5;
      final cy = (y + winH / 2) / grid - 0.5;
      final centerBias = 1 - 0.18 * (cx * cx + cy * cy) * 4;
      final score = sum * centerBias;
      if (score > bestScore) {
        bestScore = score;
        bestX = x;
        bestY = y;
      }
    }
  }

  return CropRect(
    (bestX / grid).clamp(0.0, 1 - cropW),
    (bestY / grid).clamp(0.0, 1 - cropH),
    cropW,
    cropH,
    bestScore,
  );
}

/* ---------------- focal point ---------------- */

/// Where the subject sits, expressed as Flutter `Alignment` coordinates
/// (-1..1 on both axes). Used to keep the subject inside cropped thumbnails
/// instead of cutting it in half with a centered crop.
(double, double) focalPoint(Uint8List rgba, int width, int height) {
  final gray = _luminance(rgba, width, height);
  final saliency = _saliency(gray, width, height, 16);
  double total = 0, sx = 0, sy = 0;
  for (var y = 0; y < 16; y++) {
    for (var x = 0; x < 16; x++) {
      final v = saliency[y * 16 + x];
      if (v <= 0) continue;
      total += v;
      sx += v * (x + 0.5) / 16;
      sy += v * (y + 0.5) / 16;
    }
  }
  if (total <= 0) return (0, 0);
  final fx = sx / total; // 0..1
  final fy = sy / total;
  // Clamp: extreme alignments push the crop so far that the subject ends up
  // at the very edge, which looks worse than a slightly off-center crop.
  final ax = ((fx - 0.5) * 2).clamp(-0.7, 0.7);
  final ay = ((fy - 0.5) * 2).clamp(-0.7, 0.7);
  return (ax, ay);
}

/* ---------------- primitives ---------------- */

Uint8List _luminance(Uint8List rgba, int width, int height) {
  final n = width * height;
  final gray = Uint8List(n);
  for (var i = 0, p = 0; i < n; i++, p += 4) {
    // Rec.601 luma; alpha below threshold treated as white background so
    // transparent logos do not read as black frames.
    if (rgba[p + 3] < 40) {
      gray[i] = 255;
    } else {
      gray[i] = ((rgba[p] * 299 + rgba[p + 1] * 587 + rgba[p + 2] * 114) ~/ 1000);
    }
  }
  return gray;
}

/// Normalized gradient energy. Cheap proxy for Laplacian variance: blurry or
/// out-of-focus frames have weak gradients even when they are bright.
double _sharpness(Uint8List gray, int w, int h) {
  if (w < 3 || h < 3) return 0;
  double sum = 0;
  var count = 0;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final gx = gray[i + 1] - gray[i - 1];
      final gy = gray[i + w] - gray[i - w];
      sum += math.sqrt(gx * gx + gy * gy);
      count++;
    }
  }
  if (count == 0) return 0;
  final mean = sum / count; // 0..~360
  return (mean / 46).clamp(0.0, 1.0);
}

/// Exposure quality peaks around mid-bright and collapses near black/white.
double _exposure(Uint8List gray) {
  double sum = 0;
  var dark = 0, blown = 0;
  for (final v in gray) {
    sum += v;
    if (v < 16) dark++;
    if (v > 246) blown++;
  }
  final mean = sum / gray.length / 255; // 0..1
  final darkRatio = dark / gray.length;
  final blownRatio = blown / gray.length;
  // Gaussian around 0.55 mean luminance.
  final bell = math.exp(-math.pow((mean - 0.55) / 0.30, 2));
  final clipPenalty = (darkRatio > 0.85 || blownRatio > 0.85) ? 0.15 : 1.0;
  return (bell * clipPenalty).clamp(0.0, 1.0);
}

double _contrast(Uint8List gray) {
  double sum = 0;
  for (final v in gray) {
    sum += v;
  }
  final mean = sum / gray.length;
  double variance = 0;
  for (final v in gray) {
    final d = v - mean;
    variance += d * d;
  }
  final std = math.sqrt(variance / gray.length); // 0..128
  return (std / 62).clamp(0.0, 1.0);
}

/// Hasler–Süsstrunk style colorfulness on opponent channels.
double _colorfulness(Uint8List rgba) {
  double sumRg = 0, sumYb = 0;
  double sumRg2 = 0, sumYb2 = 0;
  var n = 0;
  for (var p = 0; p + 3 < rgba.length; p += 4) {
    if (rgba[p + 3] < 40) continue;
    final r = rgba[p].toDouble(), g = rgba[p + 1].toDouble(), b = rgba[p + 2].toDouble();
    final rg = r - g;
    final yb = 0.5 * (r + g) - b;
    sumRg += rg;
    sumYb += yb;
    sumRg2 += rg * rg;
    sumYb2 += yb * yb;
    n++;
  }
  if (n == 0) return 0;
  final meanRg = sumRg / n, meanYb = sumYb / n;
  final stdRg = math.sqrt(math.max(0, sumRg2 / n - meanRg * meanRg));
  final stdYb = math.sqrt(math.max(0, sumYb2 / n - meanYb * meanYb));
  final stdRoot = math.sqrt(stdRg * stdRg + stdYb * stdYb);
  final meanRoot = math.sqrt(meanRg * meanRg + meanYb * meanYb);
  final metric = stdRoot + 0.3 * meanRoot; // typical photos 20..90
  return (metric / 78).clamp(0.0, 1.0);
}

/// Shannon entropy of the luminance histogram, normalized to 0..1.
/// Distinguishes "a frame with content" from "a flat color with noise".
double _entropy(Uint8List gray) {
  final hist = List<int>.filled(32, 0);
  for (final v in gray) {
    hist[v >> 3]++;
  }
  var entropy = 0.0;
  for (final c in hist) {
    if (c == 0) continue;
    final p = c / gray.length;
    entropy -= p * (math.log(p) / math.ln2);
  }
  return (entropy / 5).clamp(0.0, 1.0); // 5 bits max
}

Uint8List _downsample(Uint8List gray, int w, int h, int factor) {
  final nw = math.max(1, w ~/ factor), nh = math.max(1, h ~/ factor);
  final out = Uint8List(nw * nh);
  for (var y = 0; y < nh; y++) {
    for (var x = 0; x < nw; x++) {
      var sum = 0, n = 0;
      for (var j = 0; j < factor; j++) {
        final sy = y * factor + j;
        if (sy >= h) break;
        for (var i = 0; i < factor; i++) {
          final sx = x * factor + i;
          if (sx >= w) break;
          sum += gray[sy * w + sx];
          n++;
        }
      }
      out[y * nw + x] = n == 0 ? 0 : sum ~/ n;
    }
  }
  return out;
}

/// Center-weighted subject mass: how much of the frame's detail sits in the
/// central 60% instead of the borders. Talking heads and products score high,
/// edge-only texture (grass, noise) scores low.
double _subjectMass(Uint8List gray, int w, int h) {
  final saliency = _saliency(gray, w, h, 16);
  double center = 0, total = 0;
  for (var y = 0; y < 16; y++) {
    for (var x = 0; x < 16; x++) {
      final v = saliency[y * 16 + x];
      total += v;
      final inCenter = x >= 3 && x <= 12 && y >= 3 && y <= 12;
      if (inCenter) center += v;
    }
  }
  if (total <= 0) return 0;
  final ratio = center / total; // uniform detail ≈ 0.39
  return ((ratio - 0.30) / 0.45).clamp(0.0, 1.0);
}

/// Detail map: local gradient magnitude averaged into a [grid]×[grid] field.
List<double> _saliency(Uint8List gray, int w, int h, int grid) {
  final field = List<double>.filled(grid * grid, 0);
  final counts = List<int>.filled(grid * grid, 0);
  if (w < 3 || h < 3) return field;
  for (var y = 1; y < h - 1; y++) {
    final gy = (y * grid ~/ h).clamp(0, grid - 1);
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final dx = gray[i + 1] - gray[i - 1];
      final dy = gray[i + w] - gray[i - w];
      final mag = math.sqrt(dx * dx + dy * dy);
      final gx = (x * grid ~/ w).clamp(0, grid - 1);
      final cell = gy * grid + gx;
      field[cell] += mag;
      counts[cell]++;
    }
  }
  for (var i = 0; i < field.length; i++) {
    if (counts[i] > 0) field[i] /= counts[i];
  }
  return field;
}
