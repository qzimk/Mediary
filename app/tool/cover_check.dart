import 'dart:math' as math;
import 'dart:typed_data';

import '../lib/src/imps/cover.dart';

void main() {
  var passed = 0;
  void check(String label, bool ok) {
    if (!ok) throw StateError('FAILED: $label');
    passed++;
  }

  const size = 64;

  Uint8List solid(int r, int g, int b) {
    final px = Uint8List(size * size * 4);
    for (var i = 0; i < px.length; i += 4) {
      px[i] = r;
      px[i + 1] = g;
      px[i + 2] = b;
      px[i + 3] = 255;
    }
    return px;
  }

  /// Random noise = high frequency detail but no subject.
  Uint8List noise({int base = 110, int spread = 90, int seed = 7}) {
    final rnd = math.Random(seed);
    final px = Uint8List(size * size * 4);
    for (var i = 0; i < px.length; i += 4) {
      final v = (base + rnd.nextInt(spread)).clamp(0, 255);
      px[i] = v;
      px[i + 1] = (v * 0.8).round();
      px[i + 2] = (v * 0.6).round();
      px[i + 3] = 255;
    }
    return px;
  }

  /// A sharp, bright subject (circle) on a calm background.
  Uint8List subjectFrame({double cx = 0.5, double cy = 0.5, double radius = 0.28}) {
    final px = solid(52, 78, 96);
    final cX = cx * size, cY = cy * size, r = radius * size;
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final d = math.sqrt(math.pow(x - cX, 2) + math.pow(y - cY, 2));
        if (d < r) {
          final i = (y * size + x) * 4;
          px[i] = 232;
          px[i + 1] = 168;
          px[i + 2] = 92;
        }
      }
    }
    return px;
  }

  final black = scoreFrame(solid(0, 0, 0), size, size);
  final white = scoreFrame(solid(255, 255, 255), size, size);
  final flat = scoreFrame(solid(120, 120, 120), size, size);
  final noisy = scoreFrame(noise(), size, size);
  final subject = scoreFrame(subjectFrame(), size, size);

  check('black frame is penalised', black.score < subject.score * 0.4);
  check('black frame flagged', black.reasons.contains('black-frame'));
  check('blown-out white scores below subject', white.score < subject.score);
  check('flat grey is weak', flat.score < noisy.score);
  check('subject beats noise', subject.score > noisy.score);
  check('subject has clear-subject or sharp reason',
      subject.reasons.contains('clear-subject') || subject.reasons.contains('sharp'));

  check('pickBest chooses the subject',
      pickBest([black, flat, noisy, subject, white]) == 3);
  check('pickBest tie prefers earliest',
      pickBest([flat, scoreFrame(solid(120, 120, 120), size, size)]) == 0);

  final leftSubject = subjectFrame(cx: 0.18, cy: 0.5);
  final (fx, fy) = focalPoint(leftSubject, size, size);
  check('focal point follows a left-hand subject (x < 0)', fx < -0.2);
  check('focal point stays vertically centred', fy.abs() < 0.25);

  final centred = focalPoint(subjectFrame(), size, size);
  check('centred subject gives centred focal point', centred.$1.abs() < 0.2);

  final crop = bestCrop(leftSubject, size, size, targetAspect: 1.0);
  // Source is square, so crop covers everything; use a wide source instead.
  final wide = Uint8List(128 * 64 * 4);
  for (var y = 0; y < 64; y++) {
    for (var x = 0; x < 128; x++) {
      final src = ((y * 64 + (x ~/ 2)) * 4);
      final dst = ((y * 128 + x) * 4);
      wide[dst] = leftSubject[src];
      wide[dst + 1] = leftSubject[src + 1];
      wide[dst + 2] = leftSubject[src + 2];
      wide[dst + 3] = 255;
    }
  }
  final wideCrop = bestCrop(wide, 128, 64, targetAspect: 1.0);
  check('wide crop is square-ish', (wideCrop.width - 0.5).abs() < 0.02);
  check('crop window sits on the left subject', wideCrop.x < 0.15);
  check('crop stays inside the image', wideCrop.x + wideCrop.width <= 1.0001);

  final times = videoCandidateTimes(120);
  check('long video gets 6 candidates', times.length == 6);
  check('candidates avoid the very start', times.first > 1);
  check('candidates avoid the outro', times.last < 110);
  check('candidates are ordered', List.generate(times.length - 1, (i) => times[i] < times[i + 1]).every((e) => e));
  check('short clip gets fewer candidates', videoCandidateTimes(3).length == 3);
  check('tiny clip yields one mid frame', videoCandidateTimes(1).length == 1);
  check('unknown duration still safe', videoCandidateTimes(0).isNotEmpty);

  print('cover checks: OK ($passed assertions)');
  print('  black   ${black.toString()}');
  print('  noise   ${noisy.toString()}');
  print('  subject ${subject.toString()}');
}
