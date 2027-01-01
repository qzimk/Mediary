import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/classify.dart';
import 'package:mediary/src/core/errors/mediary_error.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/content_thumb.dart';
import 'package:mediary/src/ui/meta_fields.dart';

import 'test_fonts.dart';

/// 真格式 + 音频解码失败状态（2027-01-01 业主定）：
/// 后缀撞名乱标显示解码真格式（.mp4 里是 M4V 显示 M4V），
/// 判不出才落后缀并明示；只读类型维持元数据结论；
/// 音频解码失败明示 decode_failed，不装无波形正常、不无限重试。
MediaItem _item(String name, MediaKind kind, {Uint8List? bytes}) => MediaItem(
      sourceId: 's',
      rel: name,
      name: name,
      dir: 'd',
      kind: kind,
      size: 4096,
      modified: DateTime(2026),
      demoBytes: bytes,
    );

Uint8List _ftyp(String brand) => Uint8List.fromList([
      0, 0, 0, 24, ...'ftyp'.codeUnits, ...brand.codeUnits,
      0, 0, 0, 0, ...'isom'.codeUnits, ...'iso2'.codeUnits,
    ]);

void main() {
  setUpAll(loadTestFonts);

  group('ftyp brand 真格式', () {
    test('.mp4 里是 M4V 显示 M4V，不报 MP4', () {
      final sig = sniffSignature(_ftyp('M4V '));
      expect(sig, 'M4V');
      final item = _item('自研.mp4', MediaKind.video)..signature = sig;
      expect(item.formatExt, 'm4v');
      expect(item.formatLabel, 'M4V');
      expect(item.trueFormatLabel, 'M4V');
      expect(item.typeLabel, contains('M4V'));
      expect(item.typeLabel, contains('后缀 .MP4'));
      expect(mismatchNote('mp4', sig), isNotNull);
    });

    test('brand 分工：mp4/mov/m4a/heic/avif/3gp 各归各', () {
      expect(sniffSignature(_ftyp('isom')), 'MP4');
      expect(sniffSignature(_ftyp('mp42')), 'MP4');
      expect(sniffSignature(_ftyp('qt  ')), 'MOV');
      expect(sniffSignature(_ftyp('M4A ')), 'M4A');
      expect(sniffSignature(_ftyp('heic')), 'HEIC');
      expect(sniffSignature(_ftyp('avif')), 'AVIF');
      expect(sniffSignature(_ftyp('3gp4')), '3GP');
    });

    test('brand 不认识只报容器，格式落后缀并明示按后缀', () {
      final sig = sniffSignature(_ftyp('zzzz'));
      expect(sig, 'ISO-BMFF');
      final item = _item('a.mp4', MediaKind.video)..signature = sig;
      expect(item.formatFromContent, isFalse);
      expect(item.formatLabel, 'MP4');
      expect(item.typeLabel, contains('按后缀'));
      expect(item.trueFormatLabel, isNull);
    });

    test('无签名落后缀明示；种类维持分类结论不改', () {
      final item = _item('a.mp4', MediaKind.video);
      expect(item.typeLabel, '视频 · MP4（按后缀）');
      item.signature = 'M4V';
      expect(item.kind, MediaKind.video);
      expect(item.typeLabel, startsWith('视频 · M4V'));
    });
  });

  group('其它容器真格式', () {
    test('.png 里是 GIF 保持显示 GIF', () {
      final sig = sniffSignature(
          Uint8List.fromList([...'GIF89a'.codeUnits, 1, 0, 1, 0]));
      final item = _item('表情.png', MediaKind.image)..signature = sig;
      expect(item.formatLabel, 'GIF');
      expect(item.typeLabel, contains('后缀 .PNG'));
    });

    test('EBML DocType 分 MKV / WebM，不再一律 WebM', () {
      Uint8List ebml(String doc) => Uint8List.fromList([
            0x1A, 0x45, 0xDF, 0xA3, 0x42, 0x82, doc.length, ...doc.codeUnits,
          ]);
      expect(sniffSignature(ebml('matroska')), 'MKV');
      expect(sniffSignature(ebml('webm')), 'WEBM');
      final item = _item('a.webm', MediaKind.video)
        ..signature = sniffSignature(ebml('matroska'));
      expect(item.formatLabel, 'MKV');
    });

    test('音频签名：FLAC/Opus/MP3 帧/AAC ADTS', () {
      expect(sniffSignature(Uint8List.fromList('fLaC....'.codeUnits)), 'FLAC');
      expect(
          sniffSignature(Uint8List.fromList(
              [...'OggS'.codeUnits, 0, 0, 0, 0, ...'OpusHead'.codeUnits])),
          'OPUS');
      // MP3 帧同步：FF FB 90 00
      expect(sniffSignature(Uint8List.fromList([0xFF, 0xFB, 0x90, 0])), 'MP3');
      // ADTS：FF F1 50 80
      expect(sniffSignature(Uint8List.fromList([0xFF, 0xF1, 0x50, 0x80])),
          'AAC');
      final item = _item('歌.mp3', MediaKind.audio)..signature = 'FLAC';
      expect(item.formatLabel, 'FLAC');
      expect(item.typeLabel, contains('后缀 .MP3'));
    });
  });

  group('信息栏只读类型与解码状态', () {
    test('类型读真格式，解码失败直出 decode_failed', () {
      final item = _item('坏歌.mp3', MediaKind.audio)..signature = 'FLAC';
      item.decodeError = const MediaryError(
        code: MediaryErrorCode.decodeFailed,
        message: '音频解码失败：探针解析不出这个文件',
      );
      final fields = [
        for (final g in metaGroupsOf(item)) ...g.fields,
      ];
      final type = fields.firstWhere((f) => f.label == '类型');
      expect(type.value, contains('FLAC'));
      final state = fields.firstWhere((f) => f.label == '解码状态');
      expect(state.value, contains('decode_failed'));
    });

    test('ensureWave 见解码失败即停，不无限重试', () async {
      final item = _item('坏歌.mp3', MediaKind.audio)
        ..decodeError = const MediaryError(
          code: MediaryErrorCode.decodeFailed,
          message: 'x',
        );
      // 无 absPath 本就返回；关键是 decodeFailed 短路不抛、不改状态。
      await ThumbEngine().ensureWave(item);
      expect(item.decodeFailed, isTrue);
    });

    test('ensureSignature 读 demoBytes 前缀判 brand', () async {
      final item = _item('自研.mp4', MediaKind.video, bytes: _ftyp('M4V '));
      await ThumbEngine().ensureSignature(item);
      expect(item.signature, 'M4V');
      expect(item.formatLabel, 'M4V');
      expect(item.mismatch, isNotNull);
    });
  });

  testWidgets('骨架显示真格式 M4V 不是后缀 MP4', (tester) async {
    final item = _item('自研.mp4', MediaKind.video)..signature = 'M4V';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
            width: 200, height: 200, child: MediaPlaceholder(item: item)),
      ),
    ));
    expect(find.text('M4V'), findsOneWidget);
    expect(find.text('MP4'), findsNothing);
  });

  testWidgets('坏音频卡明示解码失败，不画平线装正常', (tester) async {
    final item = _item('坏歌.mp3', MediaKind.audio)
      ..decodeError = const MediaryError(
        code: MediaryErrorCode.decodeFailed,
        message: '音频解码失败：探针解析不出这个文件',
      );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 320,
          height: 180,
          child: ContentThumb(item: item, thumbs: ThumbEngine()),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('解码失败'), findsWidgets);
  });

  testWidgets('真格式与解码失败场景截图', (tester) async {
    tester.view.physicalSize = const Size(760, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final m4v = _item('自研.mp4', MediaKind.video)..signature = 'M4V';
    final gif = _item('表情.png', MediaKind.image)..signature = 'GIF';
    final unknown = _item('未判.mp4', MediaKind.video);
    final bad = _item('坏歌.mp3', MediaKind.audio)
      ..decodeError = const MediaryError(
        code: MediaryErrorCode.decodeFailed,
        message: '音频解码失败：探针解析不出这个文件',
      );
    Widget cell(MediaItem item, String caption) => Expanded(
          child: Column(children: [
            SizedBox(
                width: 160,
                height: 160,
                child: MediaPlaceholder(item: item)),
            const SizedBox(height: 8),
            Text(caption,
                style: TextStyle(fontSize: 13, color: Pal.text)),
            Text(item.typeLabel,
                style: TextStyle(fontSize: 12, color: Pal.text3)),
          ]),
        );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        backgroundColor: Pal.bg,
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('真格式显示 · 音频解码失败状态',
                  style: TextStyle(fontSize: 20, color: Pal.text)),
              const SizedBox(height: 20),
              Row(children: [
                cell(m4v, '自研.mp4'),
                cell(gif, '表情.png'),
                cell(unknown, '未判.mp4'),
              ]),
              const SizedBox(height: 24),
              SizedBox(
                width: 420,
                height: 150,
                child: ContentThumb(item: bad, thumbs: ThumbEngine()),
              ),
              const SizedBox(height: 8),
              Text('坏歌.mp3 · ${bad.typeLabel}',
                  style: TextStyle(fontSize: 12, color: Pal.text3)),
            ],
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('M4V'), findsOneWidget);
    expect(find.text('GIF'), findsOneWidget);
    expect(find.text('解码失败'), findsWidgets);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/true-format-verify.png'),
    );
  });
}
