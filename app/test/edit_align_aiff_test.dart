import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/classify.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/ui/common.dart';
import 'package:mediary/src/ui/date_time_menu.dart';

import 'test_fonts.dart';

// 0.3.6 爬坡（2027-01-01）：活动编辑提示字与日历钮同中线；
// AIFF 必须当音频（kind/mime/签名），不再落未知类型。
void main() {
  setUpAll(loadTestFonts);

  test('AIFF 音频身份全接', () {
    expect(extKindMap['aiff'], MediaKind.audio);
    expect(extKindMap['aif'], MediaKind.audio);
    expect(mimeFor('x.aiff'), 'audio/aiff');
    final head = 'FORM....AIFF'.codeUnits;
    expect(sniffSignature(Uint8List.fromList(head)), 'AIFF');
  });

  testWidgets('活动编辑对齐：提示字与日历钮同中线', (tester) async {
    final controller = TextEditingController();
    final boundary = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: RepaintBoundary(
          key: boundary,
          child: Center(
            child: Container(
              width: 320,
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: Pal.bg2,
                border: Border.all(color: Pal.accentLine),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: FieldInput(
                      controller: controller,
                      autofocus: true,
                      fontSize: 11.5,
                      inkShift: 0,
                      hint: '填写拍摄时间',
                    ),
                  ),
                  DateTimePickButton(controller: controller),
                ],
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    final hint = find.text('填写拍摄时间');
    expect(hint, findsOneWidget);
    final hintCenter = tester.getCenter(hint);
    final btnCenter = tester.getCenter(find.byIcon(Icons.calendar_month_outlined));
    // FieldInput 墨迹校正上移，行盒中心与按钮中心差在校正量内，
    // 不再是旧版提示矮一大截（>6px）。
    expect((hintCenter.dy - btnCenter.dy).abs(), lessThanOrEqualTo(1));
    final shot = await tester.runAsync(() async {
      final rb = boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final img = await rb.toImage(pixelRatio: 2);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      final f = File('${Directory.systemTemp.path}/edit-align-verify.png');
      await f.writeAsBytes(bytes!.buffer.asUint8List());
      return f.path;
    });
    expect(shot, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
