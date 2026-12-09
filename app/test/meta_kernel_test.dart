import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/meta/segments.dart';
import 'package:mediary/src/meta/snapshot.dart';
import 'package:mediary/src/meta/spec.dart';
import 'package:mediary/src/meta/writer.dart';

/// 构造一个最小 JPEG：SOI + APP0(JFIF) + 可选 APP1 + SOS + 一小段"图像数据"。
/// 扫描器只需要 marker 链，不需要能解码的像素。
Uint8List _jpeg({bool withExif = true}) {
  final b = BytesBuilder();
  b.add([0xFF, 0xD8]);
  b.add([
    0xFF, 0xE0, 0x00, 0x10, //
    ...'JFIF\u0000'.codeUnits, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  ]);
  if (withExif) {
    final tiff = <int>[0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00];
    final data = <int>[0x45, 0x78, 0x69, 0x66, 0x00, 0x00, ...tiff];
    final len = data.length + 2;
    b.add([0xFF, 0xE1, (len >> 8) & 0xFF, len & 0xFF, ...data]);
  }
  b.add([0xFF, 0xDA, 0x00, 0x02]);
  b.add(List.filled(64, 0x11));
  b.add([0xFF, 0xD9]);
  return b.toBytes();
}

List<int> _pngChunk(String type, List<int> data) {
  final len = data.length;
  return [
    (len >> 24) & 0xFF, (len >> 16) & 0xFF, (len >> 8) & 0xFF, len & 0xFF,
    ...type.codeUnits,
    ...data,
    0, 0, 0, 0, // CRC 不参与布局扫描，这里只占位
  ];
}

Uint8List _png({String text = 'hello', bool withText = true}) {
  final b = BytesBuilder();
  b.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  b.add(_pngChunk('IHDR', List.filled(13, 0)));
  if (withText) b.add(_pngChunk('tEXt', 'Comment\u0000$text'.codeUnits));
  b.add(_pngChunk('IDAT', [1, 2, 3, 4]));
  b.add(_pngChunk('IEND', []));
  return b.toBytes();
}

Uint8List _mp3({bool withId3 = true, int payload = 20}) {
  final b = BytesBuilder();
  if (withId3) {
    b.add([0x49, 0x44, 0x33, 0x04, 0x00, 0x00]);
    b.add([0x00, 0x00, 0x00, payload]);
    b.add(List.filled(payload, 0x00));
  }
  b.add([0xFF, 0xFB, 0x90, 0x00, ...List.filled(32, 0x22)]);
  return b.toBytes();
}

Uint8List _flac({int commentLen = 5}) {
  final b = BytesBuilder();
  b.add('fLaC'.codeUnits);
  b.add([0x00, 0x00, 0x00, 34, ...List.filled(34, 0x00)]); // STREAMINFO
  b.add([0x84, 0x00, 0x00, commentLen, ...List.filled(commentLen, 0x41)]);
  b.add(List.filled(16, 0x33)); // 音频帧
  return b.toBytes();
}

void main() {
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mediary_meta_');
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<File> write(String name, Uint8List bytes) async {
    final f = File('${tmp.path}${Platform.pathSeparator}$name');
    await f.writeAsBytes(bytes, flush: true);
    return f;
  }

  group('格式判定', () {
    test('各类魔数都认得出来', () {
      expect(sniffFormat(_jpeg()), MetaFormat.jpeg);
      expect(sniffFormat(_png()), MetaFormat.png);
      expect(sniffFormat(_mp3()), MetaFormat.mp3);
      expect(sniffFormat(_flac()), MetaFormat.flac);
      expect(
        sniffFormat(Uint8List.fromList(
            [0, 0, 0, 0x18, ...'ftypM4A '.codeUnits, ...List.filled(8, 0)])),
        MetaFormat.m4a,
      );
      expect(
        sniffFormat(Uint8List.fromList(
            [0, 0, 0, 0x18, ...'ftypheic'.codeUnits, ...List.filled(8, 0)])),
        MetaFormat.heic,
      );
      expect(
        sniffFormat(Uint8List.fromList([0x49, 0x49, 0x2A, 0x00, 1, 2, 3, 4])),
        MetaFormat.tiff,
      );
      expect(sniffFormat(Uint8List.fromList([1, 2, 3, 4])), MetaFormat.unknown);
    });

    test('扩展名说谎也按内容判断', () {
      expect(sniffFormat(_png(), 'photo.jpg'), MetaFormat.png);
    });
  });

  group('段扫描', () {
    test('JPEG：元数据区就是 [2, SOS)，内容区从 SOS 开始', () async {
      final f = await write('a.jpg', _jpeg());
      final l = await scanLayout(f.path);
      expect(l.format, MetaFormat.jpeg);
      expect(l.kind, SnapshotKind.contiguous);
      expect(l.metaStart, 2);
      expect(l.contentStart, l.metaEnd);
      final head = await readRange(f.path, l.contentStart, l.contentStart + 2);
      expect(head, [0xFF, 0xDA], reason: '内容区必须正好落在 SOS 上');
    });

    test('JPEG：没有 APP 段时 absent=true', () async {
      final f = await write('bare.jpg', _jpeg(withExif: false));
      // 只有 APP0 也算有段，所以再构造一个连 APP0 都没有的
      final raw = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x02, 1, 2, 0xFF, 0xD9]);
      final bare = await write('bare2.jpg', raw);
      final l = await scanLayout(bare.path);
      expect(l.absent, isTrue);
      expect(l.metaLength, 0);
      expect(l.contentStart, 2);
      expect(await f.exists(), isTrue);
    });

    test('PNG：只把文本/EXIF 类 chunk 当元数据', () async {
      final f = await write('a.png', _png());
      final l = await scanLayout(f.path);
      expect(l.kind, SnapshotKind.chunks);
      expect(l.blocks.map((b) => b.label), ['chunk:tEXt']);
      expect(l.absent, isFalse);
    });

    test('MP3：ID3v2 是连续块，无 ID3 时 absent', () async {
      final withTag = await write('a.mp3', _mp3());
      final l1 = await scanLayout(withTag.path);
      expect(l1.metaStart, 0);
      expect(l1.metaEnd, 30);
      expect(l1.contentStart, 30);

      final noTag = await write('b.mp3', _mp3(withId3: false));
      final l2 = await scanLayout(noTag.path);
      expect(l2.absent, isTrue);
      expect(l2.contentStart, 0);
    });

    test('FLAC：VORBIS_COMMENT 被认出来，STREAMINFO 不算元数据', () async {
      final f = await write('a.flac', _flac());
      final l = await scanLayout(f.path);
      expect(l.kind, SnapshotKind.chunks);
      expect(l.blocks.map((b) => b.label), ['block:4']);
    });
  });

  group('快照 → 改写 → 还原', () {
    test('JPEG 加了一段之后能还原到逐字节一致', () async {
      final orig = _jpeg();
      final f = await write('a.jpg', orig);
      final snap = await MetaSnapshotter.capture(
        f.path,
        root: Directory('${tmp.path}${Platform.pathSeparator}bk'),
        id: 'a',
      );
      expect(snap.kind, SnapshotKind.contiguous);
      expect(snap.absent, isFalse);

      // 模拟写入：在 SOI 后插入一段 40 字节的 APP13，段区整体变长。
      final now = await f.readAsBytes();
      final fake = <int>[0xFF, 0xED, 0x00, 40, ...List.filled(38, 0x7A)];
      await f.writeAsBytes([now[0], now[1], ...fake, ...now.sublist(2)], flush: true);

      final rep = await MetaSnapshotter.restore(snap);
      expect(rep.ok, isTrue, reason: rep.message);
      expect(rep.sizeRestored, isTrue);
      expect(await f.readAsBytes(), orig);
    });

    test('JPEG 原本没有 APP 段：还原要把后加的删掉', () async {
      final orig = Uint8List.fromList(
          [0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x02, 1, 2, 3, 0xFF, 0xD9]);
      final f = await write('bare.jpg', orig);
      final snap = await MetaSnapshotter.capture(
        f.path,
        root: Directory('${tmp.path}${Platform.pathSeparator}bk'),
        id: 'bare',
      );
      expect(snap.absent, isTrue);

      final now = await f.readAsBytes();
      final fake = <int>[0xFF, 0xE1, 0x00, 0x08, 1, 2, 3, 4, 5, 6];
      await f.writeAsBytes([now[0], now[1], ...fake, ...now.sublist(2)], flush: true);

      final rep = await MetaSnapshotter.restore(snap);
      expect(rep.ok, isTrue, reason: rep.message);
      expect(await f.readAsBytes(), orig);
    });

    test('PNG 文本块被改之后能还原', () async {
      final orig = _png();
      final f = await write('a.png', orig);
      final snap = await MetaSnapshotter.capture(
        f.path,
        root: Directory('${tmp.path}${Platform.pathSeparator}bk'),
        id: 'p',
      );
      expect(snap.parts.length, 1);

      // 换成另一段更长的 tEXt，模拟 exiftool 写入
      final replaced = _png(text: 'a much longer comment than before');
      await f.writeAsBytes(replaced);

      final rep = await MetaSnapshotter.restore(snap);
      expect(rep.ok, isTrue, reason: rep.message);
      expect(await f.readAsBytes(), orig);
    });

    test('MP3 改了 ID3 内容之后能还原', () async {
      final orig = _mp3();
      final f = await write('a.mp3', orig);
      final snap = await MetaSnapshotter.capture(
        f.path,
        root: Directory('${tmp.path}${Platform.pathSeparator}bk'),
        id: 'm',
      );
      final now = await f.readAsBytes();
      for (var i = 10; i < 30; i++) {
        now[i] = 0x55;
      }
      await f.writeAsBytes(now);

      final rep = await MetaSnapshotter.restore(snap);
      expect(rep.ok, isTrue, reason: rep.message);
      expect(await f.readAsBytes(), orig);
    });

    test('MP3 原本没有 ID3：写入后还原要把它拿掉', () async {
      final orig = _mp3(withId3: false);
      final f = await write('bare.mp3', orig);
      final snap = await MetaSnapshotter.capture(
        f.path,
        root: Directory('${tmp.path}${Platform.pathSeparator}bk'),
        id: 'm2',
      );
      expect(snap.absent, isTrue);

      final withTag = _mp3();
      await f.writeAsBytes(withTag);

      final rep = await MetaSnapshotter.restore(snap);
      expect(rep.ok, isTrue, reason: rep.message);
      expect(await f.readAsBytes(), orig);
    });

    test('FLAC 改了 VORBIS_COMMENT 之后能还原（含 last 位）', () async {
      final orig = _flac(commentLen: 5);
      final f = await write('a.flac', orig);
      final snap = await MetaSnapshotter.capture(
        f.path,
        root: Directory('${tmp.path}${Platform.pathSeparator}bk'),
        id: 'f',
      );
      await f.writeAsBytes(_flac(commentLen: 9));

      final rep = await MetaSnapshotter.restore(snap);
      expect(rep.ok, isTrue, reason: rep.message);
      expect(await f.readAsBytes(), orig);
    });

    test('还原之后 mtime 回到原值', () async {
      final f = await write('t.jpg', _jpeg());
      final want = DateTime(2020, 1, 2, 3, 4, 5);
      await f.setLastModified(want);
      final snap = await MetaSnapshotter.capture(
        f.path,
        root: Directory('${tmp.path}${Platform.pathSeparator}bk'),
        id: 't',
      );
      await f.setLastModified(DateTime(2026, 12, 9));
      await f.writeAsBytes(_jpeg(withExif: false));

      final rep = await MetaSnapshotter.restore(snap);
      expect(rep.ok, isTrue, reason: rep.message);
      final st = await f.stat();
      expect(st.modified.millisecondsSinceEpoch, want.millisecondsSinceEpoch);
    });
  });

  group('字段规格表', () {
    test('图片与音频的字段不交叉用同一个 tag', () {
      expect(specOf(MetaField.shotAt).tagFor(MetaFormat.jpeg), 'EXIF:DateTimeOriginal');
      expect(specOf(MetaField.audioTitle).tagFor(MetaFormat.mp3), 'ID3:Title');
      expect(specOf(MetaField.audioTitle).tagFor(MetaFormat.jpeg), isNull);
      expect(specOf(MetaField.keywords).supports(MetaFormat.mp3), isFalse);
    });

    test('coverage 反映「这批里有多少个能吃这个字段」', () {
      final fmts = [MetaFormat.jpeg, MetaFormat.jpeg, MetaFormat.mp3];
      expect(coverage(MetaField.shotAt, fmts), 2);
      expect(coverage(MetaField.audioArtist, fmts), 1);
    });

    test('TIFF 说明为什么不给写', () {
      expect(MetaFormat.tiff.writable, isFalse);
      expect(unsupportedReason(MetaFormat.tiff), contains('偏移'));
    });
  });

  group('写入引擎', () {
    test('exiftool 不在时给出明确原因，不假装成功', () async {
      final w = ExifToolWriter(
          exePath: '${tmp.path}${Platform.pathSeparator}nope.exe');
      expect(await w.available(), isFalse);
      final f = await write('a.jpg', _jpeg());
      final r = await w.write(MetaWrite(path: f.path, values: {
        MetaField.shotAt: DateTime(2023, 8, 15, 14, 22, 33),
      }));
      expect(r.ok, isFalse);
      expect(r.error, contains('找不到 exiftool'));
    });

    test('TIFF 被挡在写入之前', () async {
      final w = ExifToolWriter(
          exePath: '${tmp.path}${Platform.pathSeparator}nope.exe');
      final f = await write('a.tif',
          Uint8List.fromList([0x49, 0x49, 0x2A, 0x00, 8, 0, 0, 0, 0, 0]));
      final r = await w.write(MetaWrite(path: f.path, values: {
        MetaField.shotAt: DateTime(2023),
      }));
      expect(r.ok, isFalse);
      expect(r.error, contains('TIFF'));
    });

    test('不给路径时也能自动找到随包引擎并写成一次（产品实际走的路）', () async {
      if (!Platform.isWindows) {
        markTestSkipped('随包引擎只装 Windows');
        return;
      }
      final w = ExifToolWriter();
      if (!await w.available()) {
        markTestSkipped('这份工作区没有随包 exiftool');
        return;
      }
      final f = await write('auto.jpg', _jpeg(withExif: false));
      final r = await w.write(MetaWrite(path: f.path, values: {
        MetaField.make: 'Mediary',
      }));
      expect(r.ok, isTrue, reason: r.error);
      final exe = ExifToolWriter.candidatePaths()
          .firstWhere((p) => File(p).existsSync(), orElse: () => '');
      expect(exe, isNotEmpty, reason: '自动探测应当命中一条真实路径');
      expect(await _readTag(exe, f.path, 'Make'), 'Mediary');
    });

    test('EXIF 日期格式与解析互为逆', () {
      final d = DateTime(2023, 8, 15, 14, 22, 33);
      expect(formatExifDateTime(d), '2023:08:15 14:22:33');
      expect(parseExifDateTime('2023:08:15 14:22:33')!.isAtSameMomentAs(d), isTrue);
      expect(parseExifDateTime('2023:13:15 14:22:33'), isNull);
      expect(parseExifDateTime('乱码'), isNull);
    });

    test('真的写一张 JPEG：写完能读回，撤销后字节一致', () async {
      final exe = _findExifTool();
      if (exe == null) {
        markTestSkipped('本机没有 exiftool，跳过集成用例');
        return;
      }
      final orig = _jpeg(withExif: false);
      final f = await write('real.jpg', orig);
      final snap = await MetaSnapshotter.capture(
        f.path,
        root: Directory('${tmp.path}${Platform.pathSeparator}bk'),
        id: 'real',
      );
      final w = ExifToolWriter(exePath: exe);
      expect(await w.available(), isTrue);

      final want = DateTime(2019, 5, 4, 3, 2, 1);
      final r = await w.write(MetaWrite(path: f.path, values: {
        MetaField.shotAt: want,
        MetaField.make: 'Mediary',
        MetaField.keywords: ['测试', '并集'],
      }));
      expect(r.ok, isTrue, reason: r.error);

      final read = await _readTag(exe, f.path, 'DateTimeOriginal');
      expect(read, '2019:05:04 03:02:01');
      expect(await _readTag(exe, f.path, 'Make'), 'Mediary');

      final rep = await MetaSnapshotter.restore(snap);
      expect(rep.ok, isTrue, reason: rep.message);
      expect(await f.readAsBytes(), orig, reason: '撤销必须是字节级还原');
    });
  });
}

String? _findExifTool() {
  final env = Platform.environment['MEDIARY_EXIFTOOL'];
  if (env != null && File(env).existsSync()) return env;
  for (final p in ExifToolWriter.candidatePaths()) {
    if (File(p).existsSync()) return p;
  }
  const known = [
    r'C:\Softwares\ExifToolGUI\exiftool.exe',
  ];
  for (final p in known) {
    if (File(p).existsSync()) return p;
  }
  return null;
}

Future<String?> _readTag(String exe, String path, String tag) async {
  // 和 writer 一样绕开 launcher：exiftool.exe 动态加载 perl532.dll 有约 14%
  // 的瞬时失败率，读到空值会被误当成"没写进去"。
  var dir = File(exe).parent.path;
  if (dir.toLowerCase().endsWith('exiftool_files')) {
    dir = Directory(dir).parent.path;
  }
  final sep = Platform.pathSeparator;
  final files = '$dir${sep}exiftool_files';
  final perl = '$files${sep}perl.exe';
  final pl = '$files${sep}exiftool.pl';
  final usePerl = File(perl).existsSync() && File(pl).existsSync();
  final r = await Process.run(
    usePerl ? perl : exe,
    [
      if (usePerl) pl,
      '-charset', 'filename=utf8', '-s3', '-$tag', path,
    ],
    workingDirectory: usePerl ? files : dir,
  );
  if (r.exitCode != 0) {
    throw StateError('读 $tag 失败（退出码 ${r.exitCode}）：${r.stderr}');
  }
  final s = (r.stdout as String).trim();
  return s.isEmpty ? null : s;
}