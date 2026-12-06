import 'dart:io';

import 'package:mediary_service/image_probe.dart';

/// 解码耗时基准：随便挑索引里若干张真图，各跑一遍 probeImage。
void main(List<String> args) {
  final paths = args.where((a) => File(a).existsSync()).toList();
  if (paths.isEmpty) {
    stdout.writeln('no files');
    return;
  }
  final sw = Stopwatch()..start();
  var ok = 0;
  for (final p in paths) {
    final t = Stopwatch()..start();
    final m = probeImage(p, size: File(p).lengthSync());
    sw.stop();
    if (m != null) {
      ok++;
      stdout.writeln(
          '${t.elapsedMilliseconds}ms  ${m.width}x${m.height}  luma=${m.luma.toStringAsFixed(2)}  '
          'rgb=${m.r},${m.g},${m.b}  hash=${m.dHash.toUnsigned(64).toRadixString(16)}  ${p.split('/').last}');
    } else {
      stdout.writeln('${t.elapsedMilliseconds}ms  NULL  ${p.split('/').last}');
    }
    sw.start();
  }
  sw.stop();
  stdout.writeln('--- $ok / ${paths.length}  total=${sw.elapsedMilliseconds}ms');
}