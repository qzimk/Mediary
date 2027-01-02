import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mediary/src/design/app_icon_assets.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/plat/thumbs.dart' show rasterizeImage;
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';

import 'test_fonts.dart';

// 位图/矢量全格式 + PDF 收入文档全系统矩阵（2027-01-01 业主定）：
// 不能呈现的格式设置里也要有——设置/分类/筛选/搜索/骨架/回退
// 逐项守，缺一处即红。解不了识别收纳+骨架+回退图标，不硬造呈现。
MediaItem _item(String ext, [MediaKind? kind]) => MediaItem(
      sourceId: 'test',
      rel: 'x.$ext',
      name: 'x.$ext',
      dir: r'D:\Media',
      kind: kind ?? extKindMap[ext] ?? MediaKind.other,
      size: 1024,
      modified: DateTime(2026, 1, 1),
    );

void main() {
  setUpAll(loadTestFonts);
  final imageExts = {
    for (final e in extKindMap.entries)
      if (e.value == MediaKind.image) e.key
  };
  final vectorExts = {
    for (final e in extKindMap.entries)
      if (e.value == MediaKind.svg) e.key
  };

  test('规模：位图/矢量清单在位，eps/ai/cdr/dxf/dwg 不搬家', () {
    expect(imageExts.length, greaterThanOrEqualTo(115));
    expect(vectorExts.length, greaterThanOrEqualTo(50));
    expect(
        imageExts,
        containsAll([
          'jfif', 'apng', 'cur', 'dib', 'heif', 'heics', 'jxl', 'jp2',
          'j2k', 'tga', 'pcx', 'pnm', 'pbm', 'pgm', 'ppm', 'pam', 'exr',
          'hdr', 'qoi', 'dds', 'ktx', 'ktx2', 'xbm', 'xpm', 'mpo', 'wbmp',
          'cr2', 'cr3', 'nef', 'arw', 'dng', 'orf', 'rw2', 'raf', 'srw',
          'pef',
        ]));
    expect(
        vectorExts,
        containsAll([
          'svg', 'svgz', 'emf', 'wmf', 'vsd', 'vsdx', 'vss', 'vst',
          'drawio', 'dio', 'mmd', 'mermaid', 'puml', 'plantuml', 'dot',
          'gv', 'xmind', 'mm', 'mindnode', 'excalidraw', 'tldraw', 'dia',
          'odg', 'graffle', 'cgm', 'hpgl', 'plt', 'ipe',
        ]));
    // 用户没说搬的不许搬。
    expect(extKindMap['eps'], MediaKind.design);
    expect(extKindMap['ai'], MediaKind.design);
    expect(extKindMap['cdr'], MediaKind.design);
    expect(extKindMap['dxf'], MediaKind.project);
    expect(extKindMap['dwg'], MediaKind.project);
  });

  test('设置+分类+筛选：每格式都在收纳组与视觉中心，PDF 只在文档', () {
    final groups = {for (final g in kCollectedKindGroups) g.kind: g.exts};
    expect(groups.containsKey(MediaKind.pdf), isFalse,
        reason: '设置不再有独立 PDF 类');
    expect(groups[MediaKind.office], contains('pdf'));
    for (final ext in imageExts) {
      expect(groups[MediaKind.image], contains(ext), reason: '设置缺图片 $ext');
      expect(centerOfKind(MediaKind.image, ext), MediaCenter.visual);
      expect(extRelevantToCenter(ext, MediaCenter.visual), isTrue);
      expect(groupOfKind(MediaKind.image, ext), MediaGroup.image);
    }
    for (final ext in vectorExts) {
      expect(groups[MediaKind.svg], contains(ext), reason: '设置缺矢量 $ext');
      expect(centerOfKind(MediaKind.svg, ext), MediaCenter.visual);
      expect(extRelevantToCenter(ext, MediaCenter.visual), isTrue);
      expect(groupOfKind(MediaKind.svg, ext), MediaGroup.image);
    }
    // PDF：文档计数含 pdf，分类相关性只视觉（展示文档）。
    expect(extKindMap['pdf'], MediaKind.office);
    expect(kShowcaseExts, contains('pdf'));
    expect(centerOfKind(MediaKind.office, 'pdf'), MediaCenter.visual);
    expect(extRelevantToCenter('pdf', MediaCenter.visual), isTrue);
    expect(extRelevantToCenter('pdf', MediaCenter.other), isFalse);
    expect(groupOfKind(MediaKind.office, 'pdf'), MediaGroup.showcase);
    expect(kindRelevantToCenter(MediaKind.office, MediaCenter.visual),
        isTrue);
    expect(kindRelevantToCenter(MediaKind.office, MediaCenter.other), isTrue);
  });

  test('身份/搜索/MIME/扫描：影幕与缩略图身份全覆盖，双表齐', () {
    final svc = File('../service/bin/mediary_service.dart').readAsStringSync();
    for (final ext in [...imageExts, ...vectorExts, 'pdf']) {
      final it = _item(ext);
      expect(it.previewable, isTrue, reason: '影幕 $ext');
      expect(it.hasFrameThumb, isTrue, reason: '缩略图身份 $ext');
      expect(it.capabilities, contains(Capability.thumbnail), reason: ext);
      expect(mimeFor('x.$ext'), isNot('application/octet-stream'),
          reason: 'app MIME $ext');
      expect(svc.contains("'$ext'"), isTrue, reason: '服务扫描/MIME $ext');
      // 搜索口径：扩展名与类型名都找得到（view_job 按 ext/kind.label）。
      expect(kindForName('x.$ext'), it.kind, reason: '搜索分类 $ext');
    }
    // 必出重试：位图/矢量/PDF 必出，代码文本矢量走文本透视不重试。
    expect(_item('jxl').mustThumb, isTrue);
    expect(_item('vsd').mustThumb, isTrue);
    expect(_item('pdf').mustThumb, isTrue);
    expect(_item('mmd').mustThumb, isFalse);
    expect(_item('pdf').isPdf, isTrue);
    expect(_item('pdf').kind.label, '文档');
  });

  test('旧索引 kind=pdf 重分类为 office，构造归一同口径', () {
    final it = _item('pdf', MediaKind.pdf);
    expect(it.kind, MediaKind.office, reason: '构造按分类表归一');
    it.kind = MediaKind.pdf; // 模拟旧会话冻结的旧结论
    expect(it.reclassify(), isTrue);
    expect(it.kind, MediaKind.office);
    expect(it.isPdf, isTrue);
  });

  testWidgets('筛选同步：视觉中心保留 pdf/新格式勾选，其它中心清 pdf',
      (tester) async {
    final lib = Library(ThumbEngine())..page = 'all';
    addTearDown(lib.dispose);
    lib.toggleFilterExt('pdf');
    lib.toggleFilterExt('jxl');
    lib.toggleFilterExt('xmind');
    lib.setPage('center:visual');
    expect(lib.filterExts, {'pdf', 'jxl', 'xmind'});
    lib.setPage('center:other');
    await tester.pump(const Duration(seconds: 1));
    expect(lib.filterExts, isEmpty,
        reason: 'pdf 只视觉展示文档，其它中心无关清勾选');
  });

  test('解码链：image 包解 tga/pnm，解不了回 null 不冒充', () {
    final src = img.Image(width: 8, height: 6);
    img.fill(src, color: img.ColorRgb8(200, 40, 40));
    final tga = img.encodeTga(src);
    final r = decodeImagePackageThumb((Uint8List.fromList(tga), 480));
    expect(r, isNotNull);
    expect((r!.$2, r.$3), (8, 6));
    final pnm = Uint8List.fromList(
        'P6\n2 1\n255\n'.codeUnits + [255, 0, 0, 0, 255, 0]);
    expect(decodeImagePackageThumb((pnm, 480)), isNotNull);
    expect(
        decodeImagePackageThumb(
            (Uint8List.fromList('not an image'.codeUnits), 480)),
        isNull);
  });

  testWidgets('svg/svgz 真栅格化', (tester) async {
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" '
        'viewBox="0 0 100 50"><rect width="100" height="50" '
        'fill="#c82828"/></svg>';
    final plain = await tester.runAsync(() => rasterizeImage(
        Uint8List.fromList(utf8.encode(svg)),
        mime: 'image/svg+xml',
        vector: true));
    expect(plain, isNotNull);
    expect((plain!.width, plain.height), (100, 50));
    final gz = await tester.runAsync(() => rasterizeImage(
        Uint8List.fromList(gzip.encode(utf8.encode(svg))),
        mime: 'image/svg+xml',
        vector: true));
    expect(gz, isNotNull, reason: 'svgz gunzip 后真渲染');
    expect(gz!.png.length, greaterThan(64));
  });

  testWidgets('骨架+回退：解不了落真应用图标或类型骨架，截图自看',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    final groups = {for (final g in kCollectedKindGroups) g.kind: g.exts};
    Widget cell(String ext) => SizedBox(
          width: 150,
          height: 150,
          child: Column(children: [
            Expanded(child: BundledAppIcon(item: _item(ext))),
            Text('.$ext', style: const TextStyle(fontSize: 12, color: Colors.white70)),
          ]),
        );
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: RepaintBoundary(
          key: boundary,
          child: ColoredBox(
            color: const Color(0xFF14171C),
            child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    '设置文件类型：图片 ${groups[MediaKind.image]!.length} 种 · '
                    '矢量图 ${groups[MediaKind.svg]!.length} 种 · '
                    '文档 ${groups[MediaKind.office]!.length} 种（含 .pdf，'
                    '无独立 PDF 类）',
                    style: const TextStyle(fontSize: 16, color: Colors.white)),
                const SizedBox(height: 8),
                Text(
                    '文档组：${(groups[MediaKind.office]!.take(18).map((e) => '.$e').join(' '))} …',
                    style: const TextStyle(fontSize: 12, color: Colors.white70)),
                const SizedBox(height: 16),
                Row(children: [
                  for (final e in [
                    'jxl', 'cr3', 'vsd', 'xmind', 'mmd', 'emf', 'pdf'
                  ])
                    cell(e),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  for (final e in ['tga', 'qoi', 'svgz', 'drawio', 'graffle'])
                    SizedBox(
                        width: 150,
                        height: 150,
                        child: MediaPlaceholder(item: _item(e))),
                ]),
              ],
            ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    // jxl/cr3/mmd/emf/pdf 有打包真图；vsd/xmind 无真图落骨架。
    expect(kExtStandardApp['jxl'], 'photos');
    expect(kExtStandardApp.containsKey('vsd'), isFalse);
    expect(find.text('VSD'), findsWidgets);
    expect(find.text('XMIND'), findsWidgets);
    expect(find.byType(AppIconFace), findsWidgets);
    final shot = await tester.runAsync(() async {
      final rb = boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final image = await rb.toImage(pixelRatio: 1.5);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final f = File('${Directory.systemTemp.path}/image-vector-pdf-matrix-verify.png');
      await f.writeAsBytes(bytes!.buffer.asUint8List());
      return f.path;
    });
    expect(shot, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
