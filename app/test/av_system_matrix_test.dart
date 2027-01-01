import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/core/filter_rules.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/meta/segments.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';


// 0.3.7 全系统一席之地矩阵（2027-01-01 业主定）：加一个格式牵一
// 动全身——设置/分类/骨架/回退图标/图加载/类型筛选/搜索/影幕
// 逐项固化，新格式再进表时缺一处即红。
// 桌面版：无 test_fonts.dart，去字体装载与截图段、保留断言。
MediaItem _item(String ext, MediaKind kind) => MediaItem(
      sourceId: 'test',
      rel: 'x.$ext',
      name: 'x.$ext',
      dir: r'D:\Media',
      kind: kind,
      size: 1024,
      modified: DateTime(2026, 1, 1),
    );

void main() {
  final videoExts = {
    for (final e in extKindMap.entries)
      if (e.value == MediaKind.video) e.key
  };
  final audioExts = {
    for (final e in extKindMap.entries)
      if (e.value == MediaKind.audio) e.key
  };

  test('规模：VLC 差集与工程格式在位', () {
    expect(videoExts.length, greaterThanOrEqualTo(120));
    expect(audioExts.length, greaterThanOrEqualTo(125));
    expect(
        videoExts,
        containsAll([
          'crf', 'nsv', 'ogm', 'ps', 'thp', 'r3d', 'braw', 'ari', 'crm',
          'nev', 'h266', 'vvc', 'jxs',
        ]));
    expect(
        audioExts,
        containsAll(
            ['3ga', 'a52', 'adts', 'qcp', 'vqf', 'iamf', 'mha1', 'alac']));
  });

  test('设置+分类+类型筛选：每格式都在收纳组与对应中心', () {
    final settingsVideo =
        kCollectedKindGroups.firstWhere((g) => g.kind == MediaKind.video);
    final settingsAudio =
        kCollectedKindGroups.firstWhere((g) => g.kind == MediaKind.audio);
    for (final ext in videoExts) {
      expect(settingsVideo.exts, contains(ext), reason: '设置缺视频 $ext');
      expect(centerOfKind(MediaKind.video, ext), MediaCenter.visual,
          reason: ext);
      expect(extRelevantToCenter(ext, MediaCenter.visual), isTrue,
          reason: ext);
      expect(extRelevantToCenter(ext, MediaCenter.audio), isTrue,
          reason: '视频双归属听觉 $ext');
    }
    for (final ext in audioExts) {
      expect(settingsAudio.exts, contains(ext), reason: '设置缺音频 $ext');
      expect(centerOfKind(MediaKind.audio, ext), MediaCenter.audio,
          reason: ext);
      expect(extRelevantToCenter(ext, MediaCenter.audio), isTrue,
          reason: ext);
    }
  });

  test('图加载身份：帧/波形/影幕/队列按 kind 全覆盖，MIME 双表齐', () {
    final svc = File('../service/bin/mediary_service.dart').readAsStringSync();
    for (final ext in videoExts) {
      final it = _item(ext, MediaKind.video);
      expect(it.hasFrameThumb, isTrue, reason: '帧缩略图 $ext');
      expect(it.mustThumb, isTrue, reason: ext);
      expect(it.previewable, isTrue, reason: '影幕 $ext');
      expect(mimeFor('x.$ext'), isNot('application/octet-stream'),
          reason: 'app MIME $ext');
      expect(svc.contains("'$ext': '"), isTrue, reason: '服务 MIME $ext');
    }
    for (final ext in audioExts) {
      final it = _item(ext, MediaKind.audio);
      expect(it.previewable, isTrue, reason: '影幕 $ext');
      expect(it.capabilities, contains(Capability.thumbnail),
          reason: '波形 $ext');
      expect(mimeFor('x.$ext'), isNot('application/octet-stream'),
          reason: 'app MIME $ext');
      expect(svc.contains("'$ext': '"), isTrue, reason: '服务 MIME $ext');
    }
  });

  test('无损快捷筛选与元数据容器家族', () {
    for (final ext in [
      'flac', 'shn', 'tta', 'wv', 'tak', 'dsf', 'dff', 'alac', 'ape', 'ofr'
    ]) {
      expect(matchQuick(_item(ext, MediaKind.audio), 'lossless',
          ownTags: const []), isTrue, reason: ext);
    }
    expect(formatOfName('x.m4b'), MetaFormat.m4a);
    expect(formatOfName('x.alac'), MetaFormat.m4a);
    expect(formatOfName('x.insv'), MetaFormat.mp4);
  });

  testWidgets('骨架图与应用回退图标：新格式有骨架、定论无图落 VLC 真图',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Row(
          children: [
              for (final (ext, kind) in [
                ('mxf', MediaKind.video),
                ('r3d', MediaKind.video),
                ('iamf', MediaKind.audio),
              ]) ...[
                SizedBox(
                    width: 160,
                    height: 160,
                    child: MediaPlaceholder(item: _item(ext, kind))),
                SizedBox(
                    width: 160,
                    height: 160,
                    child: BundledAppIcon(item: _item(ext, kind))),
              ],
          ],
        ),
      ),
    ));
    await tester.pump();
    // 内置真图标资产异步加载，等它到位再断言（不然空白面冒充）。
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    // 骨架：类型图标+扩展名俱全。
    expect(find.text('MXF'), findsWidgets);
    expect(find.text('R3D'), findsWidgets);
    expect(find.text('IAMF'), findsWidgets);
    // 回退：三张都是 AppIconFace 真图面，不是骨架占位。
    expect(find.byType(AppIconFace), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });
}
