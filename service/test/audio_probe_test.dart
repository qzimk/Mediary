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
    expect(kVideoAudioExts, containsAll(['mp4', 'mov', 'm4v', 'webm', 'mkv', 'avi', 'ogv', 'wmv', 'flv', 'asf', 'mpg', 'mpeg', 'm2ts', 'mts', '3gp', 'f4v', 'rmvb', 'vob']));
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

  aiffTests();
  videoContainerTests();
  avFormatsTests();
  ffprobeGateTests();
  test('MKV 音频 CodecID 头扫描', () async {
    final f = File('${dir.path}/c.mkv');
    await f.writeAsBytes([...'....A_OPUS....'.codeUnits]);
    final m = await probeAudio(f.path, size: 999 * 1024 * 1024);
    expect(m?.hasTrack, isTrue);
  });
}

// AIFF 解码回归（2027-01-01）：合成 FORM/AIFF 16bit 立体声，
// 索引探针须给时长/采样率/声道/波形/响度，高密波形不借 ffmpeg。
Future<File> fakeAiff(Directory dir, String name) async {
  final frames = 44100;
  final ssnd = BytesBuilder();
  final ssndHead = ByteData(8);
  ssnd.add(ssndHead.buffer.asUint8List());
  for (var i = 0; i < frames; i++) {
    final v = i < frames ~/ 2 ? 16384 : 0;
    for (var ch = 0; ch < 2; ch++) {
      ssnd.add([(v >> 8) & 0xff, v & 0xff]);
    }
  }
  final comm = ByteData(18);
  comm.setInt16(0, 2);
  comm.setUint32(2, frames);
  comm.setInt16(6, 16);
  // 44100 的 80 位扩展：指数 16398，尾数 44100 * 2^48
  comm.setUint16(8, 16398);
  var mantissa = 44100 << 48;
  for (var i = 7; i >= 0; i--) {
    comm.setUint8(10 + i, mantissa & 0xff);
    mantissa >>= 8;
  }
  BytesBuilder chunk(String id, List<int> body) => BytesBuilder()
    ..add(id.codeUnits)
    ..add((ByteData(4)..setUint32(0, body.length)).buffer.asUint8List())
    ..add(body);
  final body = BytesBuilder()
    ..add('AIFF'.codeUnits)
    ..add(chunk('COMM', comm.buffer.asUint8List()).toBytes())
    ..add(chunk('SSND', ssnd.toBytes()).toBytes());
  final out = BytesBuilder()
    ..add('FORM'.codeUnits)
    ..add((ByteData(4)..setUint32(0, body.length)).buffer.asUint8List())
    ..add(body.toBytes());
  final f = File('${dir.path}/$name');
  await f.writeAsBytes(out.toBytes());
  return f;
}

void aiffTests() {
  test('AIFF PCM 解码：时长采样率波形响度', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final f = await fakeAiff(dir, 'tone.aiff');
    final m = await probeAudio(f.path);
    expect(m, isNotNull);
    expect(m!.durationMs, 1000);
    expect(m.sampleRate, 44100);
    expect(m.channels, 2);
    expect(m.wave, isNotNull);
    expect(m.wave!.length, 32);
    expect(m.wave!.substring(0, 8), '88888888');
    expect(m.loudness, greaterThan(0));
    final peaks = await probeWavePeaks(f.path, segs: 64);
    expect(peaks, isNotNull);
    expect(peaks!.first, closeTo(0.5, 0.01));
    expect(peaks.last, 0);
  });
}


// WMV/FLV 解码回归（2027-01-01）：合成真文件，ffprobe 给时长+音轨。
// 本机无 ffmpeg 时跳过（解码链依赖本机 ffmpeg，与取帧同口径）。
void videoContainerTests() {
  test('WMV/FLV ffprobe 时长与音轨', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    Future<bool> make(String name, String vc, String ac) async {
      try {
        final r = await Process.run('ffmpeg', [
          '-v', 'error', '-y',
          '-f', 'lavfi', '-i', 'testsrc=size=320x180:rate=10:duration=2',
          '-f', 'lavfi', '-i', 'sine=frequency=440:duration=2',
          '-shortest', '-c:v', vc, '-c:a', ac, '${dir.path}/$name',
        ]);
        return r.exitCode == 0;
      } catch (_) {
        return false;
      }
    }

    if (!await make('a.wmv', 'wmv2', 'wmav2')) return;
    if (!await make('a.flv', 'flv', 'mp3')) return;
    for (final n in ['a.wmv', 'a.flv']) {
      final m = await probeAudio('${dir.path}/$n');
      expect(m, isNotNull, reason: n);
      expect(m!.durationMs, greaterThan(1500), reason: n);
      expect(m.hasTrack, isTrue, reason: n);
      expect(m.sampleRate, 44100, reason: n);
    }
  });
}

/// FFmpeg 全格式包揽（2027-01-01 业主定）：新补格式真文件探针。
/// 标签库不认的走 ffprobe 兜底补时长/采样率；本机无 ffmpeg 跳过。
void avFormatsTests() {
  test('新格式探针：caf/au/wv/tta/ac3/mka 音频 + mxf/nut/wtv 视频音轨', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    Future<bool> make(List<String> args, String name) async {
      try {
        final r = await Process.run('ffmpeg', [
          '-v', 'error', '-y', ...args, '${dir.path}/$name',
        ]);
        return r.exitCode == 0 && File('${dir.path}/$name').lengthSync() > 0;
      } catch (_) {
        return false;
      }
    }

    const tone = ['-f', 'lavfi', '-i', 'sine=frequency=440:duration=1'];
    const clip = [
      '-f', 'lavfi', '-i', 'testsrc=size=352x288:rate=25:duration=1',
      '-f', 'lavfi', '-i', 'sine=frequency=440:duration=1', '-shortest',
    ];
    final cases = <(String, List<String>)>[
      ('a.caf', tone), ('a.au', tone), ('a.wv', tone), ('a.tta', tone),
      ('a.ac3', tone), ('a.mka', tone), ('a.amr', [...tone, '-ar', '8000']),
      ('v.mxf', [...clip, '-c:v', 'mpeg2video', '-strict', 'unofficial']),
      ('v.nut', clip), ('v.wtv', clip), ('v.vro', [...clip, '-c:v', 'mpeg2video']),
    ];
    var made = 0;
    for (final (name, args) in cases) {
      if (!await make(args, name)) continue;
      made++;
      final m = await probeAudio('${dir.path}/$name');
      expect(m, isNotNull, reason: name);
      expect(m!.durationMs, greaterThan(500), reason: '$name 时长');
      expect(m.sampleRate, isNotNull, reason: '$name 采样率');
    }
    // 本机有 ffmpeg 时至少大半真生成并探到；无 ffmpeg 全跳过不假绿。
    if (made > 0) expect(made, greaterThanOrEqualTo(8));
  });
}

// ffprobe 兜底闸门回归（2027-01-01 索引坡）：时长可由码率估算且
// 采样率已有时不起进程；其余缺失情况照旧走 ffprobe，不丢字段。
void ffprobeGateTests() {
  test('ffprobe 闸门：可估算关闸，缺字段/PCM 格式/无标签开闸', () {
    const estimable = AudioMeta(sampleRate: 44100, bitrateKbps: 128);
    expect(audioFfprobeFallbackNeeded('mp3', estimable), isFalse);
    expect(audioFfprobeFallbackNeeded('flac', estimable), isFalse);
    // 时长已有：本来就不走 ffprobe。
    expect(
      audioFfprobeFallbackNeeded(
        'mp3',
        const AudioMeta(durationMs: 3000, sampleRate: 44100, bitrateKbps: 128),
      ),
      isFalse,
    );
    // 缺码率或缺采样率：估算不了/字段不全，照旧开闸。
    expect(
      audioFfprobeFallbackNeeded('mp3', const AudioMeta(sampleRate: 44100)),
      isTrue,
    );
    expect(
      audioFfprobeFallbackNeeded('mp3', const AudioMeta(bitrateKbps: 128)),
      isTrue,
    );
    // WAV/AIFF 不走码率估算，PCM 探针没给时长时照旧开闸。
    expect(audioFfprobeFallbackNeeded('wav', estimable), isTrue);
    expect(audioFfprobeFallbackNeeded('aiff', estimable), isTrue);
    // 标签库不认的格式 meta 为空：照旧开闸补数。
    expect(audioFfprobeFallbackNeeded('dsf', null), isTrue);
    expect(audioFfprobeFallbackNeeded('ape', null), isTrue);
  });
}
