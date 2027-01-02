// MED-IARY CONTRACT
// 职责：维护 perf.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/scheduler.dart';

import 'plat/probe.dart';

/// 交互延迟探针：只在 `?perf=1` 时把「按下 → 单击被识别 → 该帧画完」的
/// 时间线写进 `window.__mediaryPerf`，供自动化脚本读取。默认关闭（零开销）。
///
/// 为什么需要它：卡片点选的延迟肉眼很难判断（120ms 和 400ms 只差一句
/// "有点慢"），而 CanvasKit 页面上没有任何 DOM 可以断言"边框出现了没有"。
/// 只有把三个时刻分开记，才能说清慢在识别、慢在构建、还是慢在光栅。
///
/// 桌面端没有那个 JS 接收函数，打点退化成空操作；`?perf=1` 在桌面也不会
/// 生效，因为 `Uri.base` 不是页面地址。计时本身仍然是同一个单调时钟实现。
bool get perfOn => Uri.base.queryParameters['perf'] == '1';

/// 统一用平台单调时钟，避免 Dart 墙钟与帧时序不是同一个时间源。
double _now() => monotonicMs();

/// 页面没装接收函数时静默放弃，别让探针把正常流程弄崩。
/// 桌面端没有接收端，这一句退化成空操作。
void _safePush(Map<String, Object?> record) => probePush(record);

double _downAt = 0;
double _tapAt = 0;

void perfInstall() {
  SchedulerBinding.instance.addTimingsCallback(_onTimings);
}

/// 指针按下（比手势识别更早，用来区分"识别慢"和"渲染慢"）。
void perfDown() {
  if (!perfOn) return;
  _downAt = _now();
}

/// 单击被识别的那一刻。
void perfTap() {
  if (!perfOn) return;
  _tapAt = _now();
  if (_downAt == 0) _downAt = _tapAt;
}

/// 把「选中」这段同步逻辑包起来计时：如果它自己就要几百毫秒，那么在它
/// 返回之前根本排不出下一帧，界面上看到的延迟就与重绘无关。
void perfSelect(void Function() action) {
  if (!perfOn) {
    action();
    return;
  }
  final t0 = _now();
  action();
  _selectMs = _now() - t0;
}

double _selectMs = 0;

/// 局部计时：把某段 build 的时间累加起来，和点击延迟一起报出去。
/// 用来定位「这一帧到底慢在哪一段」，`?perf=1` 之外不产生任何额外工作。
final Map<String, double> _spans = {};
final Map<String, int> _spanCounts = {};

T perfSpan<T>(String name, T Function() body) {
  if (!perfOn) return body();
  final t0 = _now();
  final r = body();
  _spans[name] = (_spans[name] ?? 0) + (_now() - t0);
  _spanCounts[name] = (_spanCounts[name] ?? 0) + 1;
  return r;
}

/// 记录「这一帧画完」，也就是用户真正看到反馈的时刻。
///
/// 用 post-frame 回调而不是 `addTimingsCallback`：后者在 web 上的投递时机
/// 会滞后到下一个帧，量出来的是「引擎什么时候报告」，不是「用户什么时候
/// 看到」。
void perfTapFrame() {
  if (!perfOn || _tapAt == 0) return;
  SchedulerBinding.instance.addPostFrameCallback((_) {
    if (_tapAt == 0) return;
    _safePush(<String, Object?>{
      'kind': 'tap',
      'recognize': (_tapAt - _downAt).round(), // 按下 → 单击成立
      'selectMs': _selectMs.round(),            // 选中逻辑本身的耗时
      'toFrame': (_now() - _tapAt).round(),    // 单击 → 这一帧画完
      'spans': {for (final e in _spans.entries) e.key: e.value.round()},
      'counts': {..._spanCounts},
    });
    _spans.clear();
    _spanCounts.clear();
    _tapAt = 0;
    _downAt = 0;
  });
}

/// 通用打点：把任意一次性事件（如「索引读取耗时」）写进同一条时间线。
/// 只用于 `?perf=1` 的诊断，默认不产生任何开销。
void perfMark(String name, {Map<String, Object?>? data}) {
  if (!perfOn) return;
  _safePush(<String, Object?>{'kind': 'mark', 'name': name, ...?data});
}

void _onTimings(List<FrameTiming> timings) {
  if (!perfOn) return;
  for (final t in timings) {
    final span = t.totalSpan.inMicroseconds / 1000.0;
    if (span > 60) {
      _safePush(<String, Object?>{
        'kind': 'slow',
        'span': span.round(),
        'build': (t.buildDuration.inMicroseconds / 1000).round(),
        'raster': (t.rasterDuration.inMicroseconds / 1000).round(),
      });
    }
  }
}