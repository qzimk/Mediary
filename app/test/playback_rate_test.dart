// 播放速率口径单测（2027-01-02 功能坡：视频自由倍速 + 音频一并改进）。
// 只钉纯逻辑：范围/步进/吸附/文案/预设落网格；滑杆呈现与真实解码器
// 下发不在此冒充，Windows 实机手测另行记录。
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/core/playback_rate.dart';
import 'package:mediary/src/playback_engine.dart';

void main() {
  // 引擎 setRate 走 SafeNotify（SchedulerBinding），无 binding 会抛。
  TestWidgetsFlutterBinding.ensureInitialized();
  group('snapPlaybackRate', () {
    test('网格上的值原样保留，含 1.0 与全部预设', () {
      expect(snapPlaybackRate(1.0), 1.0);
      for (final preset in kPlaybackRatePresets) {
        expect(snapPlaybackRate(preset), preset, reason: '预设 $preset 须落网格');
      }
    });

    test('网格间的值就近吸附，无浮点毛边', () {
      expect(snapPlaybackRate(1.31), 1.3);
      expect(snapPlaybackRate(1.33), 1.35);
      expect(snapPlaybackRate(0.99), 1.0);
      // 相等判定靠 ==：吸附结果必须是干净的百分位值。
      expect(snapPlaybackRate(2.68), 2.7);
    });

    test('越界钳到上下限，非有限值回 1.0', () {
      expect(snapPlaybackRate(0.01), kPlaybackRateMin);
      expect(snapPlaybackRate(-2), kPlaybackRateMin);
      expect(snapPlaybackRate(99), kPlaybackRateMax);
      expect(snapPlaybackRate(double.nan), 1.0);
      expect(snapPlaybackRate(double.infinity), 1.0);
    });

    test('divisions 常量与范围/步进等式成立', () {
      expect(
        kPlaybackRateDivisions,
        ((kPlaybackRateMax - kPlaybackRateMin) / kPlaybackRateStep).round(),
      );
    });
  });

  group('formatPlaybackRate', () {
    test('去尾零：整数不带小数，百分位不丢', () {
      expect(formatPlaybackRate(1.0), '1×');
      expect(formatPlaybackRate(2.0), '2×');
      expect(formatPlaybackRate(0.5), '0.5×');
      expect(formatPlaybackRate(1.25), '1.25×');
      expect(formatPlaybackRate(1.3), '1.3×');
      expect(formatPlaybackRate(0.25), '0.25×');
    });

    test('文案先吸附再格式化', () {
      expect(formatPlaybackRate(1.31), '1.3×');
      expect(formatPlaybackRate(99), '3×');
    });
  });

  test('音频引擎 setRate 兜底吸附：越界与网格间值不原样下发', () {
    final engine = PlaybackEngine.i;
    addTearDown(() => engine.setRate(1.0));
    engine.setRate(99);
    expect(engine.rate, kPlaybackRateMax);
    engine.setRate(1.31);
    expect(engine.rate, 1.3);
    engine.setRate(0.75);
    expect(engine.rate, 0.75);
  });
}
