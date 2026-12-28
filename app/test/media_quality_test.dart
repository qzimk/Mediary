import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/plat/types.dart';
import 'package:mediary/src/ui/preview.dart';

void main() {
  group('音频均衡器', () {
    test('原声与空调用完全旁路滤镜', () {
      expect(buildAudioEqualizerFilter(const <double>[]), isEmpty);
      expect(buildAudioEqualizerFilter(List<double>.filled(10, 0)), isEmpty);
    });

    test('十个频段按同一顺序进入滤镜，增益限制在 ±12 dB', () {
      final filter = buildAudioEqualizerFilter(List<double>.filled(10, 20));
      expect(filter, startsWith('lavfi=['));
      expect(filter, endsWith(']'));
      for (final frequency in audioEqualizerFrequencies) {
        expect(filter,
            contains('equalizer=f=$frequency:width_type=o:w=1:g=12.00'));
      }
      expect('equalizer='.allMatches(filter).length,
          audioEqualizerFrequencies.length);
    });

    test('预设与自定义状态可以准确区分', () {
      for (final entry in audioEqualizerPresets.entries) {
        expect(entry.value.length, audioEqualizerFrequencies.length);
        expect(audioEqualizerPresetFor(entry.value), entry.key);
      }
      final custom = List<double>.from(audioEqualizerPresets['原声']!)..[4] = 1.5;
      expect(audioEqualizerPresetFor(custom), '自定义');
    });

    testWidgets('弹层能应用预设、重置并手动调节频段', (tester) async {
      List<double>? changed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AudioEqualizerDialog(
              initial: List<double>.filled(audioEqualizerFrequencies.length, 0),
              onChanged: (gains) => changed = gains,
            ),
          ),
        ),
      );
      expect(find.byType(Slider), findsNWidgets(audioEqualizerFrequencies.length));
      expect(tester.takeException(), isNull);

      await tester.tap(find.byIcon(Icons.expand_more_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('人声').last);
      await tester.pumpAndSettle();
      expect(changed, audioEqualizerPresets['人声']);

      await tester.tap(find.text('重置'));
      await tester.pumpAndSettle();
      expect(changed, audioEqualizerPresets['原声']);

      await tester.drag(find.byType(Slider).first, const Offset(0, -24));
      await tester.pumpAndSettle();
      expect(changed, isNotNull);
      expect(audioEqualizerPresetFor(changed!), '自定义');
      expect(changed![0], greaterThan(0));
      expect(tester.takeException(), isNull);
    });
  });

  group('图片预览解码尺寸', () {
    test('全景图按可用宽度解码，不再错误使用短边', () {
      final size = previewDecodeSize(10000, 1000, 1600, 900);
      expect(size.width, 1600);
      expect(size.height, 160);
    });

    test('竖图同时受高度限制，并且保持宽高比', () {
      final size = previewDecodeSize(3000, 5000, 1600, 900);
      expect(size.width, 540);
      expect(size.height, 900);
    });

    test('小图保持原始像素，不在解码阶段放大', () {
      final size = previewDecodeSize(300, 200, 1600, 900);
      expect(size.width, 300);
      expect(size.height, 200);
    });

    test('EXIF 转置照片按摆正后的尺寸适配屏幕', () {
      final size = previewDecodeSize(4000, 3000, 1600, 900, orientation: 6);
      // 返回的是归档像素坐标；解码并摆正后为 675×900。
      expect(size.width, 900);
      expect(size.height, 675);
    });

    test('极端窄长图的目标尺寸仍为有效正数', () {
      final size = previewDecodeSize(100000, 1, 1600, 900);
      expect(size.width, 1600);
      expect(size.height, 1);
    });
  });
}
