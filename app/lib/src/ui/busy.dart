// MED-IARY CONTRACT
// 职责：维护 busy.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../perf/tasks.dart';
import '../theme.dart';

/// 忙时的三个积木。
///
/// 这一层的存在，是为了让「用户手很快、界面跟不上」这件事有一个统一的说法，
/// 而不是每个页面各自决定「点了没反应算不算正常」。
///
/// 三条硬规则（按 NOCC 定的原则）：
///
/// 1. **能不显示就不显示** —— 不可用的可操作元素直接不渲染，不做灰按钮。
///    灰按钮等于「告诉你有个东西但你用不了」，比没有更烦。
/// 2. **结构位置必须卡住** —— 任何临时缺失的内容用同尺寸 [Slot] 顶上，
///    绝不让布局塌陷、滚动条跳变。
/// 3. **全局只走底栏一行字** —— 不弹窗、不遮罩、不出 toast 抢注意力。
///    toast 只留给「操作已完成 / 失败」这类结果。

/// 读一眼「用户正在看的那一张还在不在载入」。
///
/// 挂的是 [TaskScheduler.focusTick]，不是计时器猜的。焦点队列进一件、出一件
/// 都会重算，所以这句「载入中」和真实状态是同一个东西。
class BusyWatch extends StatelessWidget {
  const BusyWatch({super.key, required this.builder, this.child});

  /// `busy` = 焦点队列里有活（正在取字节 / 正在解码 / 在排队）。
  final Widget Function(BuildContext context, bool busy) builder;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: TaskScheduler.instance.focusTick,
      builder: (BuildContext c, int _, Widget? kid) =>
          builder(c, TaskScheduler.instance.focusBusy > 0),
      child: child,
    );
  }
}

/// 固定尺寸的占位块。
///
/// `width` / `height` 没有默认值，是故意的：卡位必须由调用方明确给出尺寸，
/// 否则「占位」和「塌陷」就是同一件事。宁可编译不过，也不要线上塌。
class Slot extends StatelessWidget {
  const Slot({
    super.key,
    required this.width,
    required this.height,
    this.radius = Radii.card,
    this.label,
  });

  final double width;
  final double height;
  final double radius;

  /// 需要说明「这里在等什么」时给一句话，画在块中央；不需要就留空。
  final String? label;

  @override
  Widget build(BuildContext context) {
    final text = label;
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Pal.veil,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: Pal.veilHover, width: 1),
        ),
        child: text == null
            ? null
            : Center(
                child: Text(
                  text,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.faint.copyWith(fontSize: 10, color: Pal.text4),
                ),
              ),
      ),
    );
  }
}

/// 条件为真时整个不参与布局。
///
/// 与 `Opacity(0)` 的区别是本质的：`Opacity(0)` 仍然占位、仍然参与命中测试、
/// 仍然每帧合成一层；这里是真的从树上拿走，父级的布局跟着变。
class Hidden extends StatelessWidget {
  const Hidden({super.key, required this.hidden, required this.child});

  final bool hidden;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      hidden ? const SizedBox.shrink() : child;
}
