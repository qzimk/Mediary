import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/video_guard.dart';

/// 造一段带 stsd 的容器字节：size(4) 'stsd' ver/flags(4) count(4)
/// entry size(4) format(4)。
Uint8List _stsd(String fourcc, {int count = 1}) {
  final b = BytesBuilder()
    ..add([0, 0, 0, 32])
    ..add('stsd'.codeUnits)
    ..add([0, 0, 0, 0])
    ..add([0, 0, 0, count])
    ..add([0, 0, 0, 16])
    ..add(fourcc.codeUnits)
    ..add(Uint8List(16));
  return b.toBytes();
}

void main() {
  group('videoFourccFromBytes', () {
    test('读出视频 fourcc', () {
      expect(videoFourccFromBytes(_stsd('avc1')), 'avc1');
      expect(videoFourccFromBytes(_stsd('hvc1')), 'hvc1');
      expect(videoFourccFromBytes(_stsd('apch')), 'apch');
    });

    test('跳过音轨 stsd 找视频轨', () {
      final both = BytesBuilder()
        ..add(_stsd('mp4a'))
        ..add(_stsd('hvc1'));
      expect(videoFourccFromBytes(both.toBytes()), 'hvc1');
    });

    test('无 stsd / 假 stsd 返回 null', () {
      expect(videoFourccFromBytes(Uint8List(64)), isNull);
      // entry_count 为 0 的假阳性不认。
      expect(videoFourccFromBytes(_stsd('avc1', count: 0)), isNull);
    });
  });

  group('isRiskyVideoFourcc', () {
    test('h264/mp4v 硬解，其余软解', () {
      expect(isRiskyVideoFourcc('avc1'), isFalse);
      expect(isRiskyVideoFourcc('mp4v'), isFalse);
      expect(isRiskyVideoFourcc('hvc1'), isTrue);
      expect(isRiskyVideoFourcc('apch'), isTrue); // ProRes
      expect(isRiskyVideoFourcc(null), isTrue);
    });
  });

  group('guardVideoOpen', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('vguard');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });

    Future<String> write(String name, List<int> bytes) async {
      final f = File('${dir.path}/$name');
      await f.writeAsBytes(bytes);
      return f.path;
    }

    test('mov + HEVC 软解', () async {
      final p = await write('a.mov', _stsd('hvc1'));
      final d = await guardVideoOpen(p, 'mov');
      expect(d.softwareDecode, isTrue);
      expect(d.fourcc, 'hvc1');
    });

    test('mov + H.264 硬解', () async {
      final p = await write('b.mov', _stsd('avc1'));
      final d = await guardVideoOpen(p, 'mov');
      expect(d.softwareDecode, isFalse);
    });

    test('mov 探不出编码软解，mp4 探不出维持硬解', () async {
      final p = await write('c.mov', Uint8List(128));
      expect((await guardVideoOpen(p, 'mov')).softwareDecode, isTrue);
      expect((await guardVideoOpen(p, 'mp4')).softwareDecode, isFalse);
    });

    test('mkv 不探、维持原行为', () async {
      final p = await write('d.mkv', _stsd('hvc1'));
      expect((await guardVideoOpen(p, 'mkv')).softwareDecode, isFalse);
    });
  });
}
