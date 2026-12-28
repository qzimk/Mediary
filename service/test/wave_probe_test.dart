// 影幕高密波形（2026-12-28）：1024 段解析，WAV 直解 PCM。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mediary_service/audio_probe.dart';
import 'package:test/test.dart';

Future<File> makeWav(Directory dir) async {
  // 2 秒 44.1k 单声道 16bit：前半静音、后半满幅正弦。
  const sr = 44100;
  const frames = sr * 2;
  final data = ByteData(frames * 2);
  for (var i = sr; i < frames; i++) {
    data.setInt16((i) * 2, (math.sin(i / 10) * 30000).round(), Endian.little);
  }
  final head = BytesBuilder();
  void tag(String s) => head.add(s.codeUnits);
  void u32(int v) => head.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
  void u16(int v) => head.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
  tag('RIFF'); u32(36 + frames * 2); tag('WAVE');
  tag('fmt '); u32(16); u16(1); u16(1); u32(sr); u32(sr * 2); u16(2); u16(16);
  tag('data'); u32(frames * 2);
  final f = File('${dir.path}/t.wav');
  await f.writeAsBytes([...head.takeBytes(), ...data.buffer.asUint8List()]);
  return f;
}

void main() {
  test('WAV 高密 1024 段：前半静、后半响', () async {
    final dir = await Directory.systemTemp.createTemp('wave');
    addTearDown(() => dir.delete(recursive: true));
    final f = await makeWav(dir);
    final peaks = await probeWavePeaks(f.path, segs: 1024);
    expect(peaks, isNotNull);
    expect(peaks!.length, 1024);
    expect(peaks[100], lessThan(0.05));
    expect(peaks[900], greaterThan(0.8));
  });

  test('未知扩展名降级 null', () async {
    expect(await probeWavePeaks('/tmp/x.xyz'), isNull);
  });
}
