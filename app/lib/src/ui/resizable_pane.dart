/// 右侧面板的可拖宽外壳：左缘一条 8px 的把手，面板本体在它右边。
///
/// 拖动期间**只报候选宽度**（[ResizablePane.onGhost]），一个字节的布局都不改；
/// 松手才由 [ResizablePane.onCommit] 落位。理由是重排的代价：面板每宽一像素，
/// 里面所有元素都要重新折行、缩略图要重新量尺寸，图库还要跟着重排一次列数。
/// 把这份代价从「拖动的每一帧」挪到「松手那一刻」，拖动就跟手了。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class ResizablePane extends StatefulWidget {
  const ResizablePane({
    super.key,
    required this.width,
    required this.minW,
    required this.maxW,
    required this.onGhost,
    required this.onCommit,
    required this.onRestore,
    required this.child,
  });

  /// 把手命中区宽度。宿主画虚拟边时要用它换算落点。
  static const double kHandleW = 8;

  final double width;
  final double minW;
  final double maxW;

  /// 拖动中的候选宽度；null 表示拖动结束（松手或取消）。
  final ValueChanged<double?> onGhost;

  /// 松手落位。
  final ValueChanged<double> onCommit;
  final VoidCallback onRestore;
  final Widget child;

  @override
  State<ResizablePane> createState() => _ResizablePaneState();
}

class _ResizablePaneState extends State<ResizablePane> {
  bool _hot = false;
  bool _dragging = false;

  double _startW = 0;
  double _startX = 0;
  double _pending = 0;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          onEnter: (_) => setState(() => _hot = true),
          onExit: (_) => setState(() => _hot = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // 往左拖 = 变宽。宽度取自「指针离开始位置多远」，不累加 delta：
            // 累加会跟着丢帧漂移，拖久了线和手就分家了。
            //
            // 起点必须取**按下的那一点**，不能取 `onHorizontalDragStart` 报的位置：
            // 后者要等指针越过 slop 才触发，slop 那段位移就被吞掉了，虚拟边会
            // 比指针落后十来个像素——线在手右边，正是「不跟手」。按下的位置
            // 在 `onHorizontalDragDown` 里就给了，用它当零点，线才一直在手下。
            onHorizontalDragDown: (d) => _startX = d.globalPosition.dx,
            onHorizontalDragStart: (d) {
              _startW = widget.width;
              _pending = widget.width;
              setState(() => _dragging = true);
              widget.onGhost(_pending);
            },
            onHorizontalDragUpdate: (d) {
              final next = (_startW - (d.globalPosition.dx - _startX))
                  .clamp(widget.minW, widget.maxW);
              if (next == _pending) return;
              _pending = next;
              widget.onGhost(next);
            },
            onHorizontalDragEnd: (_) {
              setState(() => _dragging = false);
              widget.onGhost(null);
              widget.onCommit(_pending);
            },
            onHorizontalDragCancel: () {
              setState(() => _dragging = false);
              widget.onGhost(null);
            },
            onDoubleTap: widget.onRestore,
            child: SizedBox(
              width: ResizablePane.kHandleW,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 90),
                  // 拖动时把手自己退成普通分隔线：此刻「现在在哪」由虚拟边说，
                  // 「原本在哪」不该再抢眼。
                  width: (_hot || _dragging) ? 2 : 1,
                  color: (_hot && !_dragging)
                      ? accent.withValues(alpha: 0.55)
                      : Theme.of(context).dividerColor,
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: widget.width, child: widget.child),
      ],
    );
  }
}

/// 拖动面板时的虚拟边：一根贯穿全高的强调色条，带一点外发光。
class PaneGhostBar extends StatelessWidget {
  const PaneGhostBar({super.key});

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      width: 3,
      height: double.infinity,
      decoration: BoxDecoration(
        color: accent,
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.35),
            blurRadius: 8,
            spreadRadius: 1,
          ),
        ],
      ),
    );
  }
}

/// 虚拟边浮层：盖在整个视口上只画线，不拦指针、不改任何布局。
///
/// 落点算在把手那条线的中心上，所以松手后面板左缘正好接上这根条。
class PaneGhostOverlay extends StatelessWidget {
  const PaneGhostOverlay({super.key, required this.ghost});

  final ValueListenable<double?> ghost;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ValueListenableBuilder<double?>(
        valueListenable: ghost,
        builder: (context, w, _) {
          if (w == null) return const SizedBox.shrink();
          return Align(
            alignment: Alignment.centerRight,
            child: Padding(
              // 条子的**右缘**就是面板将来落位的左缘，所以右偏正好取面板宽度：
              // 面板左缘在 `窗口宽 − w`，条子从那里往左画 3px。
              //
              // 以前是按「把手那条线的中心」算的（`w + kHandleW/2 − 1.5`）：
              // 把手 8px 居中，中心在面板左缘往左 4px，再减去半条宽 1.5，
              // 于是条子右缘比面板左缘差 4 − 1.5 = 2.5px。松手后面板落位、
              // 条子消失，这 2.5px 就是「面板和条之间那条小缝」。
              padding: EdgeInsets.only(right: w),
              child: const PaneGhostBar(),
            ),
          );
        },
      ),
    );
  }
}
