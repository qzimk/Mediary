import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/classify.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';

import 'test_fonts.dart';

// WMV/FLV 解码回归（2027-01-01）：服务扫描收、分类表漏，落「其它」
// 且不走视频链。现归视频：帧缩略图 ffmpeg、时长 ffprobe、播放 mpv。
void main() {
  setUpAll(loadTestFonts);

  test('WMV/FLV 与同类旧容器归视频，mime/签名全接', () {
    for (final e in [
      'wmv', 'flv', 'asf', 'mpg', 'mpeg', 'mpe', 'm2ts', 'mts',
      '3gp', '3g2', 'f4v', 'rm', 'rmvb', 'vob', 'qt', 'avi', 'ogv',
    ]) {
      expect(extKindMap[e], MediaKind.video, reason: e);
      expect(kindForName('片段.$e'), MediaKind.video, reason: e);
      expect(mimeFor('片段.$e'), isNot('application/octet-stream'), reason: e);
    }
    expect(mimeFor('a.wmv'), 'video/x-ms-wmv');
    expect(mimeFor('a.flv'), 'video/x-flv');
    expect(
        sniffSignature(Uint8List.fromList(
            [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0, 0, 0, 0])),
        'ASF/WMV');
    expect(sniffSignature(Uint8List.fromList('FLV\x01'.codeUnits)), 'FLV');
    expect(mismatchNote('wmv', 'ASF/WMV'), isNull);
    expect(mismatchNote('flv', 'FLV'), isNull);
    // .ts 与 TypeScript 撞名，不收视频。
    expect(extKindMap['ts'], isNot(MediaKind.video));
  });

  testWidgets('WMV/FLV 卡面走视频骨架', (tester) async {
    final boundary = GlobalKey();
    MediaItem item(String name) => MediaItem(
        sourceId: 's',
        rel: name,
        name: name,
        dir: 'd',
        kind: kindForName(name),
        size: 2048,
        modified: DateTime(2026));
    tester.view.physicalSize = const Size(640, 360);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: RepaintBoundary(
          key: boundary,
          child: Row(children: [
            for (final n in ['旧录像.wmv', '旧录像.flv'])
              SizedBox(
                  width: 160,
                  height: 180,
                  child: MediaPlaceholder(item: item(n))),
          ]),
        ),
      ),
    ));
    expect(find.text('WMV'), findsOneWidget);
    expect(find.text('FLV'), findsOneWidget);
    expect(find.byIcon(MediaKind.video.icon), findsNWidgets(2));
    await tester.runAsync(() async {
      final rb = boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final img = await rb.toImage(pixelRatio: 2);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('${Directory.systemTemp.path}/wmv-flv-verify.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    expect(tester.takeException(), isNull);
  });
}
