// 现场诊断：某一目录里的图片解码要多久、像素多大、被谁拖慢。
// 用法：dart run tool/probe_scan_diag.dart <dir> [n]
import 'dart:io';

import 'package:mediary_service/image_probe.dart';

void main(List<String> args) {
  final dir = args.isNotEmpty ? args[0] : '.';
  final limit = args.length > 1 ? int.tryParse(args[1]) ?? 10 : 10;
  final files = Directory(dir)
      .listSync(recursive: false)
      .whereType<File>()
      .where((f) => kProbeExts.contains(f.path.split('.').last.toLowerCase()))
      .take(limit)
      .toList();
  print('dir=$dir images=${files.length}');
  for (final f in files) {
    final size = f.lengthSync();
    final sw = Stopwatch()..start();
    final meta = probeImage(f.path, size: size);
    sw.stop();
    print('${sw.elapsedMilliseconds.toString().padLeft(6)}ms  '
        '${(size / 1024).round().toString().padLeft(7)}KB  '
        '${meta == null ? 'null' : '${meta.width}x${meta.height}'}  '
        '${f.path.split(RegExp(r'[\\/]')).last}');
  }
}