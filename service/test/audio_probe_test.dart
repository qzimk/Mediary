// 视频音轨探针回归（2026-12-27 反复问题：听觉中心视频恒为空）。
// 根源是 probeAudio 内部按音频扩展名拦截视频；这里守住：
// 视频扩展名必须放行、无音轨不误报、大文件走容器头扫描。
import 'dart:io';
import 'dart:typed_data';

import 'package:mediary_service/audio_probe.dart';
import 'package:test/test.dart';

/// 造一个最小 MP4：ftyp + moov(mvhd + 可选 soun/mp4a)。
Future<File> fakeMp4(Directory dir, String name, {required bool audio}) async {
  final moovBody = BytesBuilder();
  // mvhd v0: version/flags + 创建/修改 + timescale=1000 + duration=2000
  final mvhd = ByteData(32);
  mvhd.setUint32(0, 32);
  mvhd.buffer.asUint8List().setRange(4, 8, 'mvhd'.codeUnits);
  mvhd.setUint32(20, 1000);
  mvhd.setUint32(24, 2000);
  moovBody.add(mvhd.buffer.asUint8List());
  if (audio) {
    final entry = ByteData(40);
    entry.setUint32(0, 40);
    entry.buffer.asUint8List().setRange(4, 8, 'mp4a'.codeUnits);
    entry.setUint32(32, 44100 << 16); // 采样率在 mp4a 标识后 28 字节
    moovBody.add('soun'.codeUnits);
    moovBody.add(entry.buffer.asUint8List());
  }
  final moov = BytesBuilder()
    ..add((ByteData(8)
          ..setUint32(0, 8 + moovBody.length)
          ..buffer.asUint8List().setRange(4, 8, 'moov'.codeUnits))
        .buffer
        .asUint8List())
    ..add(moovBody.toBytes());
  final f = File('${dir.path}/$name');
  await f.writeAsBytes(moov.toBytes());
  return f;
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp());
  tearDown(() async => dir.delete(recursive: true));

  test('视频扩展名集已定义且含主流容器', () {
    expect(kVideoAudioExts, containsAll(['mp4', 'mov', 'm4v', 'webm', 'mkv']));
  });

  test('大文件容器头扫描：有音轨报 hasTrack+采样率，无音轨报 null', () async {
    final withAudio = await fakeMp4(dir, 'a.mp4', audio: true);
    final m = await probeAudio(withAudio.path, size: 999 * 1024 * 1024);
    expect(m, isNotNull);
    expect(m!.hasTrack, isTrue);
    expect(m.sampleRate, 44100);
    expect(m.durationMs, 2000);

    final noAudio = await fakeMp4(dir, 'b.mp4', audio: false);
    expect(await probeAudio(noAudio.path, size: 999 * 1024 * 1024), isNull);
  });

  test('MKV 音频 CodecID 头扫描', () async {
    final f = File('${dir.path}/c.mkv');
    await f.writeAsBytes([...'....A_OPUS....'.codeUnits]);
    final m = await probeAudio(f.path, size: 999 * 1024 * 1024);
    expect(m?.hasTrack, isTrue);
  });
}
