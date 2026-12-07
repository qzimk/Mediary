// 造「带内嵌封面」的 mp3 样本，用来验证封面解析与卡片形态。
//
//   dart run tool/make_cover_sample.dart                      # 1×1 最小 PNG，自检用
//   dart run tool/make_cover_sample.dart --img a.jpg --out b.mp3 --title 曲名
//
// 本机没有真实带封面的音乐（都是合成语音/音效），没法拿现成文件验证，
// 所以手工拼一个 ID3v2.3 头 + APIC 帧：解析器读的是标签，不是音频数据，
// 这就足以证明「读得到封面字节、认得出 mime」。
import 'dart:io';
import 'dart:typed_data';

import 'package:mediary_service/audio_probe.dart';

/// 1×1 的透明 PNG——最小的合法 PNG，够解析器认 mime。
const _png = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

List<int> _synchsafe(int n) => [(n >> 21) & 0x7F, (n >> 14) & 0x7F, (n >> 7) & 0x7F, n & 0x7F];

List<int> _frame(String id, List<int> body) {
  final size = body.length;
  return [
    ...id.codeUnits,
    (size >> 24) & 0xFF, (size >> 16) & 0xFF, (size >> 8) & 0xFF, size & 0xFF,
    0, 0,
    ...body,
  ];
}

void main(List<String> args) {
  String? imgPath;
  String? outPath;
  var title = '测试曲目';
  for (var i = 0; i < args.length - 1; i++) {
    switch (args[i]) {
      case '--img':
        imgPath = args[++i];
      case '--out':
        outPath = args[++i];
      case '--title':
        title = args[++i];
    }
  }

  var bytes = _png;
  var mime = 'image/png';
  if (imgPath != null) {
    final f = File(imgPath);
    if (!f.existsSync()) {
      stdout.writeln('✗ 找不到图片: $imgPath');
      exitCode = 1;
      return;
    }
    bytes = f.readAsBytesSync();
    final ext = imgPath.split('.').last.toLowerCase();
    mime = switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      _ => 'image/png',
    };
  }

  // 标题按 UTF-16 + BOM 写。原来用 encoding=0x00(ISO-8859-1) 配 `codeUnits`，
  // 而 `codeUnits` 是 16 位的：写字节时高位被截掉，「晨雾」只剩 0x68、0xFE 两个
  // 残字节，界面上读出来就是一串乱码。中文标题必须走 UTF-16。
  final tit = <int>[0x01, 0xFF, 0xFE];
  for (final u in title.codeUnits) {
    tit
      ..add(u & 0xFF)
      ..add((u >> 8) & 0xFF);
  }
  final tit2 = _frame('TIT2', tit);
  final apic = _frame('APIC', [
    0x00,
    ...mime.codeUnits, 0x00,
    0x03, // front cover
    0x00, // 空描述
    ...bytes,
  ]);
  final body = <int>[...tit2, ...apic];
  final head = <int>[0x49, 0x44, 0x33, 3, 0, 0, ..._synchsafe(body.length)];
  final out = File(outPath ??
      '${Directory.systemTemp.path}${Platform.pathSeparator}mediary_cover_sample.mp3');
  out.parent.createSync(recursive: true);
  out.writeAsBytesSync([...head, ...body, 0xFF, 0xFB, 0x90, 0x00]);
  stdout.writeln('样本: ${out.path}  ${out.lengthSync()}B  $mime  ${bytes.length}B');

  final cover = probeCoverSync(out.path, size: out.lengthSync());
  if (cover == null) {
    stdout.writeln('✗ 解析不到封面');
    exitCode = 1;
    return;
  }
  stdout.writeln('✓ ${cover.mime} ${cover.bytes.length}B  '
      'magic=${cover.bytes.take(4).map((b) => b.toRadixString(16)).join(' ')}');
  final ok = cover.bytes.length > 8 && cover.bytes[0] == bytes[0] && cover.bytes[1] == bytes[1];
  if (!ok) {
    stdout.writeln('✗ 字节与源图不一致');
    exitCode = 1;
  }
}