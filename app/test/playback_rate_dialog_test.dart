// 自由倍速面板 widget 测试（2027-01-02 功能坡补测）。
//
// 上一轮面板落地时是私有函数，零 widget 覆盖：吸附去重、预设一键到、
// 重置、窄窗溢出全靠手测。本文件钉住面板行为；纯数值口径在
// playback_rate_test.dart，真实解码器下发与滑杆观感仍归实机手测，
// 不在此冒充。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/core/playback_rate.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/ui/preview.dart';

Future<List<double>> _openDialog(
  WidgetTester tester, {
  required double initial,
}) async {
  final applied = <double>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showPlaybackRateDialog(
              context,
              initial: initial,
              onChanged: applied.add,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return applied;
}

void main() {
  testWidgets('初始值先吸附再呈现：1.31 显示 1.3×，滑杆落网格', (tester) async {
    final applied = await _openDialog(tester, initial: 1.31);
    expect(find.text('播放速率'), findsOneWidget);
    expect(find.text('1.3×'), findsOneWidget);
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, 1.3);
    expect(slider.min, kPlaybackRateMin);
    expect(slider.max, kPlaybackRateMax);
    expect(slider.divisions, kPlaybackRateDivisions);
    // 只是打开面板不下发：速率没变就不该惊动解码器。
    expect(applied, isEmpty);
  });

  testWidgets('滑杆吸附值不变不重复下发，变了只下发吸附值', (tester) async {
    final applied = await _openDialog(tester, initial: 1.3);
    final slider = tester.widget<Slider>(find.byType(Slider));
    // 1.32 吸附回 1.3，与当前值相同：去重，不回调。
    slider.onChanged!(1.32);
    await tester.pump();
    expect(applied, isEmpty);
    // 1.34 吸附到 1.35：下发一次；1.33 同样吸附 1.35：不再下发。
    slider.onChanged!(1.34);
    await tester.pump();
    slider.onChanged!(1.33);
    await tester.pump();
    expect(applied, [1.35]);
    expect(find.text('1.35×'), findsOneWidget);
  });

  testWidgets('预设一键到、重置回 1×、关闭收起面板', (tester) async {
    final applied = await _openDialog(tester, initial: 1.0);
    await tester.tap(find.text('1.5×'));
    await tester.pumpAndSettle();
    expect(applied, [1.5]);
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(applied, [1.5, 1.0]);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    // 关闭本身不改速率。
    expect(applied, [1.5, 1.0]);
  });

  testWidgets('窄窗 360 宽面板不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await _openDialog(tester, initial: 2.0);
    expect(find.byType(Slider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
