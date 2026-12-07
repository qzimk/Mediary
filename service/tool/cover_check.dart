// 探针小工具：把路径当参数传进来，打印每首歌能不能取到内嵌封面。
//
//   dart run tool/cover_check.dart "C:\a.mp3" "C:\b.flac"
//
// 只用来手工核对「专辑封面」这条链路的原料是否真实存在，不进产品逻辑。
import 'dart:io';

import 'package:mediary_service/audio_probe.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('用法: dart run tool/cover_check.dart <文件...>');
    exitCode = 2;
    return;
  }
  var hit = 0;
  for (final p in args) {
    final f = File(p);
    if (!f.existsSync()) {
      stdout.writeln('—  $p  (不存在)');
      continue;
    }
    final sw = Stopwatch()..start();
    final cover = probeCoverSync(p, size: f.lengthSync());
    sw.stop();
    if (cover == null) {
      stdout.writeln('—  $p  (无封面, ${sw.elapsedMilliseconds}ms)');
    } else {
      hit++;
      stdout.writeln('✓  $p  ${cover.mime} ${cover.bytes.length}B (${sw.elapsedMilliseconds}ms)');
    }
  }
  stdout.writeln('\n$hit / ${args.length} 有封面');
}