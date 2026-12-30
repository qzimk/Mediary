import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/plat/dom.dart';
import 'package:mediary/src/ui/feature_preview.dart';

void main() {
  setUp(() => lsSet('mediary.preview.cloud.dismissed', '0'));

  testWidgets('前瞻徽标带文字、设置行可关闭记住', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Column(children: [PreviewBadge(), CloudPreviewRow()])),
    ));
    expect(find.text('0.4 即将接入'), findsNWidgets(2));
    expect(find.text('网盘里的照片也能进同一个库'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('网盘里的照片也能进同一个库'), findsNothing);
    expect(cloudPreviewDismissed, isTrue);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('前瞻详情：收益/进度/本地优先/提醒开关', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showCloudPreviewDialog(context, kindLabel: '云盘'),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('同一个库'), findsOneWidget);
    expect(find.textContaining('0.4'), findsWidgets);
    expect(find.textContaining('本地优先'), findsOneWidget);
    expect(find.text('上线时提醒我'), findsOneWidget);
    expect(cloudPreviewClicks, greaterThan(0));
    await tester.pump(const Duration(seconds: 2));
    await expectLater(find.byType(AlertDialog),
        matchesGoldenFile('goldens/cloud_preview.png'));
  });
}
