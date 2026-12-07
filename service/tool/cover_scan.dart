// 找本机「真的带内嵌封面」的音乐文件，用来验证封面链路不是空转。
//
//   dart run tool/cover_scan.dart "C:\Users\me" "E:\"
//
// 只认 mp3/flac/m4a/ogg，跳过 node_modules/.git/AppData 等目录，
// 单个文件 200KB–40MB、每次最多看 1200 个——够判断这台机器有没有封面可显示。
import 'dart:io';

import 'package:mediary_service/audio_probe.dart';

const _skipDirs = {
  'node_modules', '.git', 'appdata', 'windows', 'program files', 'program files (x86)',
  r'$recycle.bin', 'system volume information', '.dart_tool', 'build', '.gradle', '.cache',
};

void main(List<String> args) {
  final roots = args.isEmpty ? [Platform.environment['USERPROFILE'] ?? '.'] : args;
  final files = <String>[];
  const exts = {'.mp3', '.flac', '.m4a', '.ogg'};
  for (final root in roots) {
    final dir = Directory(root);
    if (!dir.existsSync()) continue;
    try {
      for (final e in dir.listSync(recursive: true, followLinks: false)) {
        if (files.length >= 1200) break;
        if (e is! File) continue;
        final p = e.path;
        final lower = p.toLowerCase();
        if (!exts.any(lower.endsWith)) continue;
        final seg = lower.split(Platform.pathSeparator);
        if (seg.any(_skipDirs.contains)) continue;
        final len = e.lengthSync();
        if (len < 200 * 1024 || len > 40 * 1024 * 1024) continue;
        files.add(p);
      }
    } catch (_) {}
  }
  stdout.writeln('候选 ${files.length} 个，开始探测…');
  var hit = 0;
  for (final p in files) {
    final f = File(p);
    final c = probeCoverSync(p, size: f.lengthSync());
    if (c == null) continue;
    hit++;
    stdout.writeln('✓ ${c.mime} ${(c.bytes.length / 1024).round()}KB  $p');
    if (hit >= 8) break;
  }
  stdout.writeln('\n命中 $hit');
}