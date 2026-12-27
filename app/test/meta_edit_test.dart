// 单文件元数据编辑的落地验证。
//
// 分两段：上半段是纯逻辑（不碰磁盘、不起进程），下半段要真跑 exiftool ——
// 因为「读回来的值能原样写回去」这件事只有真引擎能证。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/meta/edit.dart';
import 'package:mediary/src/meta/segments.dart';
import 'package:mediary/src/meta/snapshot.dart';
import 'package:mediary/src/meta/spec.dart';
import 'package:mediary/src/meta/writer.dart';
import 'package:mediary/src/models.dart';

MediaItem _item({
  String name = 'a.jpg',
  String? absPath = r'C:\tmp\a.jpg',
  int size = 100,
  DateTime? modified,
  DateTime? shotAt,
}) {
  return MediaItem(
    sourceId: 'machine',
    rel: 'a/$name',
    name: name,
    dir: 'a',
    kind: MediaKind.image,
    size: size,
    modified: modified ?? DateTime(2020, 1, 1),
    absPath: absPath,
    shotAt: shotAt,
  );
}

void main() {
  group('按文件名判格式', () {
    test('认识的扩展名', () {
      expect(formatOfName('a.JPG'), MetaFormat.jpeg);
      expect(formatOfName('a.jpeg'), MetaFormat.jpeg);
      expect(formatOfName('a.png'), MetaFormat.png);
      expect(formatOfName('a.HEIC'), MetaFormat.heic);
      expect(formatOfName('a.tif'), MetaFormat.tiff);
      expect(formatOfName('a.tiff'), MetaFormat.tiff);
      expect(formatOfName('a.mp3'), MetaFormat.mp3);
      expect(formatOfName('a.flac'), MetaFormat.flac);
      expect(formatOfName('a.m4a'), MetaFormat.m4a);
      // 视频容器：只读元数据，但格式要认得出来，表格里才有列可显示。
      expect(formatOfName('a.mp4'), MetaFormat.mp4);
      expect(formatOfName('a.MOV'), MetaFormat.mp4);
      expect(formatOfName('a.m4v'), MetaFormat.mp4);
    });

    test('不认识 / 没有扩展名', () {
      expect(formatOfName('a.avi'), MetaFormat.unknown);
      expect(formatOfName('README'), MetaFormat.unknown);
      expect(formatOfName('a.'), MetaFormat.unknown);
      expect(formatOfName('.jpg'), MetaFormat.unknown);
    });
  });

  group('写入后只改磁盘事实', () {
    test('体积与时间更新，身份与缩略图键不变', () {
      final it = _item(size: 100, modified: DateTime(2020, 1, 1));
      final key = it.cacheKey;
      final rev = it.revision;
      it.applyMetaPatch(MetaPatch(
        size: 180,
        modified: DateTime(2021, 2, 3, 4, 5),
        shotAt: DateTime(2019, 8, 15, 14, 22),
      ));
      expect(it.size, 180);
      expect(it.modified, DateTime(2021, 2, 3, 4, 5));
      expect(it.shotAt, DateTime(2019, 8, 15, 14, 22));
      expect(it.revision, rev, reason: '不该走 revision++，否则整墙缩略图重解');
      expect(it.cacheKey, key);
    });

    test('清空拍摄时间，与「没改」区分开', () {
      final it = _item(shotAt: DateTime(2019));
      it.applyMetaPatch(const MetaPatch());
      expect(it.shotAt, DateTime(2019));

      it.applyMetaPatch(const MetaPatch(clearShotAt: true));
      expect(it.shotAt, isNull);
    });

    test('部分字段为 null 时不覆盖已有值', () {
      final it = _item(size: 100, shotAt: DateTime(2019));
      it.applyMetaPatch(const MetaPatch(size: 200));
      expect(it.size, 200);
      expect(it.shotAt, DateTime(2019));
    });
  });

  group('值的解析与回显', () {
    test('时间：宽松写法都认', () {
      final spec = specOf(MetaField.shotAt);
      expect(MetaEditController.parseValue(spec, '2023-08-15 14:22:00'),
          DateTime(2023, 8, 15, 14, 22));
      expect(MetaEditController.parseValue(spec, '2023:08:15 14:22:33'),
          DateTime(2023, 8, 15, 14, 22, 33));
      expect(MetaEditController.parseValue(spec, '2023-08-15'), DateTime(2023, 8, 15));
      expect(MetaEditController.parseValue(spec, '2023-13-01'), isNull);
      expect(MetaEditController.parseValue(spec, '昨天'), isNull);
    });

    test('时间：显示与解析互逆', () {
      final spec = specOf(MetaField.shotAt);
      final d = DateTime(2019, 8, 15, 14, 22, 7);
      final text = MetaEditController.displayValue(spec, d);
      expect(text, '2019-08-15 14:22:07');
      expect(MetaEditController.parseValue(spec, text), d);
    });

    test('多值：逗号 / 顿号 / 分号都当分隔符', () {
      final spec = specOf(MetaField.keywords);
      final v = MetaEditController.parseValue(spec, '海, 山、云；雨;;');
      expect(v, ['海', '山', '云', '雨']);
      expect(MetaEditController.displayValue(spec, v), '海、山、云、雨');
      expect(MetaEditController.parseValue(spec, '   '), isNull);
    });

    test('整数与空值', () {
      final year = specOf(MetaField.audioYear);
      expect(MetaEditController.parseValue(year, '2021'), 2021);
      expect(MetaEditController.parseValue(year, '20x1'), isNull);
      expect(MetaEditController.parseValue(year, ''), isNull, reason: '空 = 清空');
      expect(MetaEditController.displayValue(year, null), '');
    });
  });

  group('不能改的情况要给原因', () {
    test('TIFF 有明确理由', () {
      final ctl = MetaEditController(writer: _NoopWriter(), refreshIndex: null);
      final reason = ctl.blockReason(_item(name: 'a.tif'));
      expect(reason, isNotNull);
      expect(reason, contains('TIFF'));
      expect(ctl.fieldsFor(_item(name: 'a.tif')), isEmpty);
    });

    test('不在本机索引里就不能改', () {
      final ctl = MetaEditController(writer: _NoopWriter());
      expect(ctl.blockReason(_item(absPath: null)), contains('本机索引'));
    });

    test('JPEG 有可写字段', () {
      final ctl = MetaEditController(writer: _NoopWriter());
      expect(ctl.blockReason(_item()), isNull);
      expect(ctl.fieldsFor(_item()), isNotEmpty);
    });
  });

  group('真引擎：读 → 写 → 读 → 还原', () {
    final exe = _findExifTool();

    test('JPEG 的字段能读回、能改、能撤销', () async {
      if (exe == null) {
        // 没有引擎时不能假装通过：这条用例的意义就是验证真引擎。
        markTestSkipped('这台机器没有 exiftool');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('mediary_edit_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}${Platform.pathSeparator}shot.jpg');
      await file.writeAsBytes(_tinyJpeg());
      // 写入**之前**的字节：撤销要回到的正是这一份。
      final orig = await file.readAsBytes();

      final writer = ExifToolWriter(exePath: exe);
      expect(await writer.available(), isTrue);

      final fmt = formatOfName(file.path);
      expect(fmt, MetaFormat.jpeg);

      // 空文件：读得出来，但内容为空（不是"读失败"）。
      final before = await writer.readValues(file.path, fmt);
      expect(before, isNotNull);
      expect(before![MetaField.shotAt], isNull);

      final ctl = MetaEditController(
        writer: writer,
        snapshotRoot: '${dir.path}${Platform.pathSeparator}snap',
        refreshIndex: (p) async => null,
      );

      final item = _item(name: 'shot.jpg', absPath: file.path, size: await file.length());
      final r = await ctl.apply(item, {
        MetaField.shotAt: DateTime(2019, 8, 15, 14, 22, 33),
        MetaField.title: '檐下采趣 001',
        MetaField.keywords: ['猫', '国风'],
      });
      expect(r.ok, isTrue, reason: r.error);
      expect(item.shotAt, DateTime(2019, 8, 15, 14, 22, 33), reason: '客户端要立刻生效');
      // 这条用例没有索引服务，回写必然失败——必须明说，不能画成一切正常。
      expect(r.note, isNotNull, reason: '索引没回写时要给提示');
      expect(ctl.canUndo(item.id), isTrue);

      final after = await writer.readValues(file.path, fmt);
      expect(after, isNotNull);
      expect(after![MetaField.shotAt], DateTime(2019, 8, 15, 14, 22, 33));
      expect(after[MetaField.title], '檐下采趣 001');
      expect(after[MetaField.keywords], containsAll(['猫', '国风']));

      // 撤销回字节级原样。
      final u = await ctl.undo(item);
      expect(u.ok, isTrue, reason: u.error);
      expect(await file.readAsBytes(), orig);
      expect(ctl.canUndo(item.id), isFalse);
    });

    test('写入过程中同一 id 再提交会被挡回', () async {
      if (exe == null) {
        markTestSkipped('这台机器没有 exiftool');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('mediary_lock_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}${Platform.pathSeparator}lock.jpg');
      await file.writeAsBytes(_tinyJpeg());

      final ctl = MetaEditController(
        writer: ExifToolWriter(exePath: exe),
        snapshotRoot: '${dir.path}${Platform.pathSeparator}snap',
        refreshIndex: (p) async => null,
      );
      final item = _item(name: 'lock.jpg', absPath: file.path);

      final first = ctl.apply(item, {MetaField.title: 'A'});
      final second = await ctl.apply(item, {MetaField.title: 'B'});
      expect(second.ok, isFalse);
      expect(second.error, contains('正在写入'));
      await first;
    });

    test('索引回写成功时不带提示，且以服务端读到的体积为准', () async {
      if (exe == null) {
        markTestSkipped('这台机器没有 exiftool');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('mediary_sync_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}${Platform.pathSeparator}sync.jpg');
      await file.writeAsBytes(_tinyJpeg());

      var patched = 0;
      final ctl = MetaEditController(
        writer: ExifToolWriter(exePath: exe),
        snapshotRoot: '${dir.path}${Platform.pathSeparator}snap',
        // 服务端口径：真的从磁盘读出来的体积与拍摄时间。
        refreshIndex: (p) async {
          patched++;
          return {
            'p': p,
            's': await File(p).length(),
            'm': 1_600_000_000_000,
            't': DateTime(2020, 1, 2, 3, 4).millisecondsSinceEpoch,
          };
        },
      );
      final item = _item(name: 'sync.jpg', absPath: file.path);
      final r = await ctl.apply(item, {MetaField.title: '回写成功'});
      expect(r.ok, isTrue, reason: r.error);
      expect(r.note, isNull, reason: '索引已经回写，不该出现「没回写」的提示');
      expect(patched, 1);
      expect(item.size, await file.length());
      expect(item.shotAt, DateTime(2020, 1, 2, 3, 4), reason: '服务端读到的拍摄时间优先');
    });
  });
}

class _NoopWriter implements MetaWriter {
  @override
  Future<bool> available() async => false;

  @override
  Future<String?> version() async => null;

  @override
  Future<WriteOutcome> write(MetaWrite w,
          {Duration timeout = const Duration(seconds: 45)}) async =>
      WriteOutcome(path: w.path, ok: false, ms: 0, error: 'noop');

  @override
  Future<Map<MetaField, Object?>?> readValues(String path, MetaFormat fmt,
          {Duration timeout = const Duration(seconds: 25)}) async =>
      null;

  @override
  Future<Map<String, Map<MetaField, Object?>?>> readValuesMany(
          List<MapEntry<String, MetaFormat>> jobs,
          {Duration timeout = const Duration(seconds: 40)}) async =>
      {for (final j in jobs) j.key: null};

  @override
  Future<void> warmUp() async {}

  @override
  bool get lastReadFellBack => false;
}

String? _findExifTool() {
  final env = Platform.environment['MEDIARY_EXIFTOOL'];
  if (env != null && File(env).existsSync()) return env;
  for (final p in ExifToolWriter.candidatePaths()) {
    if (File(p).existsSync()) return p;
  }
  return null;
}

/// 一张 16×16 的干净 JPEG，没有 EXIF —— 写入方要给这张图新建一个 APP1。
List<int> _tinyJpeg() => const [
      0xFF, 0xD8, 0xFF, 0xDB, 0x00, 0x43, 0x00,
      0x08, 0x06, 0x06, 0x07, 0x06, 0x05, 0x08, 0x07, 0x07, 0x07, 0x09, 0x09,
      0x08, 0x0A, 0x0C, 0x14, 0x0D, 0x0C, 0x0B, 0x0B, 0x0C, 0x19, 0x12, 0x13,
      0x0F, 0x14, 0x1D, 0x1A, 0x1F, 0x1E, 0x1D, 0x1A, 0x1C, 0x1C, 0x20, 0x24,
      0x2E, 0x27, 0x20, 0x22, 0x2C, 0x23, 0x1C, 0x1C, 0x28, 0x37, 0x29, 0x2C,
      0x30, 0x31, 0x34, 0x34, 0x34, 0x1F, 0x27, 0x39, 0x3D, 0x38, 0x32, 0x3C,
      0x2E, 0x33, 0x34, 0x32,
      0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x10, 0x00, 0x10, 0x01, 0x01, 0x11,
      0x00,
      0xFF, 0xC4, 0x00, 0x1F, 0x00, 0x00, 0x01, 0x05, 0x01, 0x01, 0x01, 0x01,
      0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02,
      0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B,
      0xFF, 0xC4, 0x00, 0xB5, 0x10, 0x00, 0x02, 0x01, 0x03, 0x03, 0x02, 0x04,
      0x03, 0x05, 0x05, 0x04, 0x04, 0x00, 0x00, 0x01, 0x7D, 0x01, 0x02, 0x03,
      0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61,
      0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1,
      0xC1, 0x15, 0x52, 0xD1, 0xF0, 0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A,
      0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x34,
      0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
      0x49, 0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64,
      0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78,
      0x79, 0x7A, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x92, 0x93,
      0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6,
      0xA7, 0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9,
      0xBA, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3,
      0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1, 0xE2, 0xE3, 0xE4, 0xE5,
      0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7,
      0xF8, 0xF9, 0xFA,
      0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00,
      0xFB, 0xD5, 0xFF, 0xD9,
    ];