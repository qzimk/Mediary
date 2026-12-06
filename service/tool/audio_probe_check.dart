// 临时验证：给定若干音频路径，打印探针结果。
import 'dart:io';

import 'package:mediary_service/audio_probe.dart';

Future<void> main(List<String> args) async {
  for (final p in args) {
    final sw = Stopwatch()..start();
    final m = await probeAudio(p, size: File(p).lengthSync());
    sw.stop();
    if (m == null) {
      print('$p  -> null  (${sw.elapsedMilliseconds}ms)');
      continue;
    }
    print('$p\n  dur=${m.durationMs}ms sr=${m.sampleRate} br=${m.bitrateKbps} '
        'ch=${m.channels} lu=${m.loudness} wave=${m.wave}\n  '
        'title=${m.title} artist=${m.artist} album=${m.album} year=${m.year} (${sw.elapsedMilliseconds}ms)');
  }
}