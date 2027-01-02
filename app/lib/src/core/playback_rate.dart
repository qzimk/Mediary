// MED-IARY CONTRACT
// 职责：播放速率的范围、步进、吸附与文案口径（纯逻辑，无界面依赖）。
// 边界：只定数值口径；滑杆/菜单呈现归 ui/preview.dart，下发归播放引擎与视频播放器。
// 红线：范围与步进变更须同步测试；吸附结果不得越界、不得产生浮点毛边。
// 回归：flutter test --no-pub test/playback_rate_test.dart。
// END CONTRACT

/// 播放速率口径（2027-01-02 业主 backlog：视频自由调倍速、音频一并改进）。
///
/// 此前视频是点击循环四档（1 / 1.5 / 2 / 0.5），音频是六档预设菜单，
/// 想停在 1.3× 这类中间值无路可走。现在两边共用同一套口径：
/// - 范围 [kPlaybackRateMin]–[kPlaybackRateMax]：下限给逐帧细看/听写留
///   0.25×，上限 3× 覆盖讲座类加速；再快音画可懂度基本归零，不开放。
/// - 步进 [kPlaybackRateStep]（0.05）：滑杆拖动吸附到这张网格，
///   1.0 与全部预设档都恰好落在网格上，预设与自由调节不打架。
/// - 记忆口径本步不变：视频速率仍随影幕会话、音频速率仍随常驻引擎
///   会话，均不落盘（与改动前一致）；要不要跨会话记忆另行拍板。
library;

/// 自由倍速下限（含）。
const double kPlaybackRateMin = 0.25;

/// 自由倍速上限（含）。
const double kPlaybackRateMax = 3.0;

/// 自由倍速步进：滑杆吸附网格的格距。
const double kPlaybackRateStep = 0.05;

/// 滑杆 divisions：(上限 - 下限) / 步进，写死为常量供 Slider 直接用，
/// 与上面三值的等式由单测钉住，改任何一值忘了改这里测试会红。
const int kPlaybackRateDivisions = 55;

/// 常用预设档：音频菜单与自由调节面板共用，全部落在步进网格上。
const List<double> kPlaybackRatePresets = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// 把任意输入吸附到合法速率：先钳到 [kPlaybackRateMin]–[kPlaybackRateMax]，
/// 再就近落到步进网格；非有限值（NaN/无穷）回 1.0，不把坏值下发给解码器。
///
/// 结果按百分位取整回算，避免 1.3000000000000003 这类浮点毛边进文案
/// 与相等判定（预设档勾选靠 == 比较，毛边会让勾选悄悄失效）。
double snapPlaybackRate(double value) {
  if (!value.isFinite) return 1.0;
  final clamped = value.clamp(kPlaybackRateMin, kPlaybackRateMax).toDouble();
  final steps = ((clamped - kPlaybackRateMin) / kPlaybackRateStep).round();
  final snapped = kPlaybackRateMin + steps * kPlaybackRateStep;
  return (snapped * 100).round() / 100;
}

/// 速率文案：吸附后去掉尾零，1 显示「1×」、0.5 显示「0.5×」、
/// 1.25 显示「1.25×」。视频控制条与音频菜单共用，口径不再各写一份。
String formatPlaybackRate(double value) {
  var text = snapPlaybackRate(value).toStringAsFixed(2);
  if (text.contains('.')) {
    text = text.replaceFirst(RegExp(r'0+$'), '');
    text = text.replaceFirst(RegExp(r'\.$'), '');
  }
  return '$text×';
}
