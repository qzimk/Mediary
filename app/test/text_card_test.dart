import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/content_thumb.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/theme.dart';
import 'dart:typed_data';

MediaItem _item(String name, MediaKind kind, {String? peek}) {
  final it = MediaItem(
    sourceId: 's',
    rel: name,
    name: name,
    dir: 'd',
    kind: kind,
    size: 2048,
    modified: DateTime(2026),
    createdAt: DateTime(2026),
  );
  it.textPeek = peek;
  it.lineCount = 128;
  return it;
}

void main() {
  testWidgets('文本卡：内部框显示文本且四边对齐不偏下', (tester) async {
    final item = _item('记录.txt', MediaKind.text,
        peek: List.generate(30, (i) => '第 $i 行内容').join('\n'));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 200,
          height: 240,
          child: DescriptionCard(item: item, thumbs: ThumbEngine()),
        ),
      ),
    ));
    await tester.pump();

    // 框里是文本本身，不是字形/图标。
    expect(find.text('第 0 行内容'), findsOneWidget);
    expect(find.text('记录.txt'), findsOneWidget);

    final frame = tester.getRect(
        find.byKey(const ValueKey('text-preview-frame')));
    // 左/右/下边距同为 12；框顶紧跟头部（旧版写死 58 起、文字 84 才开始）。
    expect(frame.left, 12);
    expect(200 - frame.right, 12);
    // 2027-01-02：底边 12+8=20（2026-12-31 业主定底边留白收口，
    // 见 content_thumb effPad+8），旧断言 12 过期，左/右仍 12。
    expect(240 - frame.bottom, 20);
    expect(frame.top, lessThan(70));
    // 第一行文字在框内靠上，不被额外垫高。
    final firstLine = tester.getRect(find.text('第 0 行内容'));
    expect(firstLine.top - frame.top, lessThan(12));
    expect(tester.takeException(), isNull);
  });

  testWidgets('非文本其它文件不进文本框', (tester) async {
    final item = _item('工程.prproj', MediaKind.project);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 200,
          height: 240,
          child: DescriptionCard(item: item, thumbs: ThumbEngine()),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey('text-preview-frame')), findsNothing);
  });

  testWidgets('log 无 peek 停文本占位，不落回退图标', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 200,
          height: 240,
          child: DescriptionCard(
              item: _item('运行.log', MediaKind.text), thumbs: ThumbEngine()),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey('text-preview-frame')), findsOneWidget);
    expect(find.byType(BundledAppIcon), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('文本骨架：行数在图标上、扩展名在图标下，零重合', (tester) async {
    for (final (name, ext) in [
      ('记录.txt', 'TXT'),
      ('笔记.md', 'MD'),
      ('运行.log', 'LOG'),
    ]) {
      for (final (w, h) in [
        (58.0, 58.0),
        (58.0, 44.0),
        (90.0, 90.0),
        (200.0, 240.0)
      ]) {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: w,
                height: h,
                child: ContentThumb(
                    item: _item(name, MediaKind.text), thumbs: ThumbEngine()),
              ),
            ),
          ),
        ));
        await tester.pump();
        final lines = tester.getRect(find.text('128 行'));
        final icon = tester.getRect(find.byIcon(MediaKind.text.icon));
        final extRect = tester.getRect(find.text(ext));
        expect(lines.bottom, lessThanOrEqualTo(icon.top),
            reason: '$name ${w}x$h 行数压图标');
        expect(icon.bottom, lessThanOrEqualTo(extRect.top),
            reason: '$name ${w}x$h 图标压扩展名');
        expect(lines.overlaps(extRect), isFalse,
            reason: '$name ${w}x$h 行数与扩展名重合');
        for (final r in [lines, icon, extRect]) {
          expect(r.left, greaterThanOrEqualTo(0), reason: '$name 左溢出');
          expect(r.right, lessThanOrEqualTo(w), reason: '$name 右溢出');
          expect(r.top, greaterThanOrEqualTo(0), reason: '$name 上溢出');
          expect(r.bottom, lessThanOrEqualTo(h), reason: '$name 下溢出');
        }
        expect(tester.takeException(), isNull);
      }
    }
    Widget cell(double w, double h, String name) => SizedBox(
          width: w,
          height: h,
          child: ContentThumb(
              item: _item(name, MediaKind.text), thumbs: ThumbEngine()),
        );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cell(58, 58, '记录.txt'),
              const SizedBox(width: 12),
              cell(58, 44, '运行.log'),
              const SizedBox(width: 12),
              cell(90, 90, '笔记.md'),
              const SizedBox(width: 12),
              cell(160, 200, '长文.txt'),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    await expectLater(find.byType(Row).first,
        matchesGoldenFile('goldens/text-skeleton-lines.png'));
  });

  test('decodeTextHead 认 UTF-16 log', () {
    final text = '第一行\n第二行 log';
    final le = BytesBuilder()
      ..add([0xFF, 0xFE])
      ..add([for (final u in text.codeUnits) ...[u & 0xFF, u >> 8]]);
    expect(decodeTextHead(le.toBytes()), text);
    final noBom = BytesBuilder()
      ..add([for (final u in text.codeUnits) ...[u & 0xFF, u >> 8]]);
    expect(decodeTextHead(noBom.toBytes()), text);
  });

  test('isFramedText 覆盖 txt/md/log/ass，不含网页', () {
    for (final name in ['a.txt', 'a.md', 'a.log', 'a.ass', 'a.srt']) {
      expect(isFramedText(_item(name, MediaKind.text)), isTrue, reason: name);
    }
    expect(isFramedText(_item('a.html', MediaKind.html)), isFalse);
    expect(isFramedText(_item('a.psd', MediaKind.design)), isFalse);
  });
  testWidgets('文本大卡矩阵零溢出：多尺寸×三档字号×txt/csv/json', (tester) async {
    // 2027-01-01 实机底溢出 2.4px。根因三处：txt 行高估算小于实际
    // 字形行高、csv/json 写死行数、矮卡大字号头部超卡高。矩阵任一
    // RenderFlex 溢出即失败。
    final cases = <(String, MediaKind, String)>[
      ('记录.txt', MediaKind.text,
          List.generate(60, (i) => '第 $i 行内容 abcdefghij').join('\n')),
      ('数据.csv', MediaKind.csv,
          List.generate(20, (i) => 'a$i,b$i,c$i,d$i').join('\n')),
      ('配置.json', MediaKind.json, '{"a":1,"b":[1,2,3],"c":{"d":"e"}}'),
      ('很长很长的文件名记录文件名称测试溢出.txt', MediaKind.text,
          List.generate(60, (i) => 'line $i').join('\n')),
    ];
    for (final (w, h) in [
      (200.0, 240.0), (160.0, 200.0), (150.0, 117.0), (220.0, 171.6),
      (300.0, 234.0), (120.0, 93.6), (90.0, 90.0), (58.0, 58.0),
      (400.0, 300.0), (180.0, 140.0),
    ]) {
      for (final sc in [1.0, 1.4, 1.75]) {
        for (final dense in [false, true]) {
          for (final (name, kind, peek) in cases) {
            await tester.pumpWidget(MaterialApp(
              theme: mediaryTheme(),
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(sc)),
                child: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: w,
                      height: h,
                      child: DescriptionCard(
                          item: _item(name, kind, peek: peek),
                          thumbs: ThumbEngine(),
                          dense: dense),
                    ),
                  ),
                ),
              ),
            ));
            await tester.pump();
            expect(tester.takeException(), isNull,
                reason: '${w}x$h @$sc dense=$dense $name 溢出');
          }
        }
      }
    }
    // 截图验版式：大卡 txt/csv/json + 矮卡大字号并排。
    Widget cell(double w, double h, String name, MediaKind kind, String peek,
            {double sc = 1.0}) =>
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(sc)),
          child: SizedBox(
            width: w,
            height: h,
            child: DescriptionCard(
                item: _item(name, kind, peek: peek), thumbs: ThumbEngine()),
          ),
        );
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cell(200, 240, '记录.txt', MediaKind.text,
                  List.generate(30, (i) => '第 $i 行内容').join('\n')),
              const SizedBox(width: 12),
              cell(200, 240, '数据.csv', MediaKind.csv,
                  List.generate(10, (i) => 'a$i,b$i,c$i,d$i').join('\n')),
              const SizedBox(width: 12),
              cell(150, 117, '矮卡.txt', MediaKind.text,
                  List.generate(30, (i) => 'line $i').join('\n'),
                  sc: 1.75),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await expectLater(find.byType(Row).first,
        matchesGoldenFile('goldens/text-large-card-overflow.png'));
  });
}
