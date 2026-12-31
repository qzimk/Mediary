import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/plat/dom.dart';
import 'package:mediary/src/theme.dart';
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

  testWidgets('0.5 前瞻三件：徽标/详情/提醒/可关闭（截图）', (tester) async {
    for (final spec in [aiLinkPreview, recommendPreview, aiSearchPreview]) {
      lsSet('mediary.preview.${spec.id}.dismissed', '0');
      lsSet('mediary.preview.${spec.id}.remind', '0');
    }
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                const Text('呈现  关联  推荐'),
                const SizedBox(width: 6),
                PreviewBadge(label: recommendPreview.badge),
              ]),
              const SizedBox(height: 12),
              const FeaturePreviewRow(
                spec: aiLinkPreview,
                icon: Icons.auto_awesome_outlined,
                label: 'AI 快捷输入：一句话整理这个文件',
              ),
              const FeaturePreviewRow(
                spec: recommendPreview,
                icon: Icons.thumb_up_outlined,
                label: '点赞/点踩学喜好、筛低质（上线后）',
              ),
              const FeaturePreviewRow(
                spec: aiSearchPreview,
                icon: Icons.search,
                label: 'AI 搜索：一句话搜你的库',
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('0.5 即将接入'), findsNWidgets(4));
    await expectLater(find.byType(Column).first,
        matchesGoldenFile('goldens/preview_ai.png'));

    // 推荐详情：首版源 + 署名纪律 + BYOK 后置讲清。
    await tester.tap(find.text('点赞/点踩学喜好、筛低质（上线后）'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Wikimedia Commons'), findsOneWidget);
    expect(find.textContaining('署名'), findsWidgets);
    expect(find.textContaining('现阶段只有本地服务'), findsOneWidget);
    expect(find.textContaining('中转免接'), findsOneWidget);
    expect(find.textContaining('阻挡层'), findsOneWidget);
    expect(find.textContaining('默认关'), findsOneWidget);
    expect(find.textContaining('自备 key'), findsOneWidget);
    expect(find.text('上线时提醒我'), findsOneWidget);
    expect(recommendPreview.clicks, greaterThan(0));
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();

    // AI 行可关闭记住。
    await tester.tap(find.byIcon(Icons.close).first);
    await tester.pump();
    expect(aiLinkPreview.dismissed, isTrue);
    expect(find.text('AI 快捷输入：一句话整理这个文件'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });
}
