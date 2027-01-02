// MED-IARY CONTRACT
// 职责：滚动条上的时间刻度
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 滚动条上的时间刻度
///
/// 灵感来自 Windows「照片」与文件管理器的图库：那条竖滚动条不是纯比例尺，
/// 它同时是一条时间轴——滚到哪个位置，就是哪一段时间。这里只承载"画什么"，
/// 数据由 `VirtualGrid` 按窗口账本算好后写入 [galleryTimeTicks]，`SlimScrollbar`
/// 读它来画。放在独立库里，是为了让 `scroll_memory.dart`（独立库）能引用，
/// 而不必把整个 gallery part 拖进来。
library;

import 'package:flutter/foundation.dart';

/// 一条刻度：位置（0..1）+ 标签。
class ScrollTimeTick {
  const ScrollTimeTick(this.frac, this.label, {this.major = false});

  /// 在内容总高度里的比例位置，0 = 顶部，1 = 底部。
  final double frac;

  /// 时间标签，例如「2024年5月」。
  final String label;

  /// 是否同时作为轨道旁的年份锚点绘制。
  final bool major;
}

/// 与 [galleryTimeTicks] 同一份计划的内容总高度。
///
/// 滚动条把像素偏移换算成内容比例后，从完整月份刻度里查标签；不是按
/// 滑块位置猜一个日期，也不是另算一套时间轴。
double galleryTimeContentExtent = 0;

/// 查找某个内容偏移对应的月份。刻度按 frac 升序，采用二分查找。
String galleryTimeLabelAt(double offset) {
  final ticks = galleryTimeTicks.value;
  if (ticks.isEmpty) return '';
  final fraction = galleryTimeContentExtent <= 0
      ? 0.0
      : (offset / galleryTimeContentExtent).clamp(0.0, 1.0);
  var low = 0;
  var high = ticks.length;
  while (low < high) {
    final mid = low + ((high - low) >> 1);
    if (ticks[mid].frac <= fraction) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return ticks[(low - 1).clamp(0, ticks.length - 1)].label;
}

/// 当前画廊的时间刻度。
///
/// 只有网格 / 瀑布流会写它（按日期排序时）；列表、文件夹、时间轴视图不写，
/// 于是滚动条退化成一条纯比例尺。同一时刻只有一个画廊在屏上，所以用全局
/// 单值足够，不做实例级管线。
final ValueNotifier<List<ScrollTimeTick>> galleryTimeTicks =
    ValueNotifier<List<ScrollTimeTick>>(const []);
